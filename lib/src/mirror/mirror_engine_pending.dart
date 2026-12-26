part of 'mirror_engine.dart';

Future<SaveResult> _runSaveEdit(
  MirrorEngine engine,
  FolderSource? source,
  String relativePath,
  List<int> bytes,
) async {
  final rel = SafePath.tryNormalizeRelative(relativePath);
  if (rel == null || engine._config.isReservedPath(rel)) {
    return const SaveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'invalid_path',
    );
  }
  try {
    await _ensureRoot(engine);
  } on Object catch (error) {
    return SaveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'mirror_unavailable: $error',
    );
  }
  final state = await _loadState(engine);
  final existing = state.pending[rel];
  final base = existing != null ? existing.base : state.manifest.stampOf(rel);
  final moveFrom = existing?.moveFrom;
  final conflict = existing?.conflict ?? false;

  try {
    await _writeMirrorBytes(engine, rel, bytes);
  } on Object catch (error) {
    return SaveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'mirror_write_failed: $error',
    );
  }

  state.pending.put(
    PendingEdit(
      relativePath: rel,
      base: base,
      conflict: conflict,
      moveFrom: moveFrom,
    ),
  );
  // Persist the pending entry before touching the source so a crash can
  // never leave an edited mirror file that the next sync treats as stale.
  await engine._store.savePending(state.pending);

  if (source == null) {
    await engine._store.saveManifest(state.manifest);
    return const SaveResult(
      mirrorOk: true,
      sourceOk: false,
      pending: true,
      error: 'source_unavailable',
    );
  }

  await _retryPendingLocked(engine, source, state, onlyPath: rel);
  await _saveState(engine, state);

  if (!state.pending.contains(rel)) {
    return const SaveResult(mirrorOk: true, sourceOk: true, pending: false);
  }
  final current = state.pending[rel];
  return SaveResult(
    mirrorOk: true,
    sourceOk: false,
    pending: true,
    error: (current?.conflict ?? false) ? 'conflict' : 'write_failed',
  );
}

Future<RetryReport> _runRetryPending(
  MirrorEngine engine,
  FolderSource? source, {
  required bool force,
}) async {
  if (source == null) {
    return const RetryReport(sourceAvailable: false, failed: 0);
  }
  try {
    await _ensureRoot(engine);
  } on Object catch (error) {
    return RetryReport(
      sourceAvailable: false,
      failed: 0,
      errors: <String>['mirror_root_unavailable: $error'],
    );
  }
  final state = await _loadState(engine);
  if (state.pending.isEmpty) {
    return const RetryReport();
  }
  final report = await _retryPendingLocked(engine, source, state, force: force);
  await _saveState(engine, state);
  return report;
}

Future<RetryReport> _retryPendingLocked(
  MirrorEngine engine,
  FolderSource source,
  _EngineState state, {
  String? onlyPath,
  bool force = false,
  void Function(SyncProgress progress)? onProgress,
}) async {
  var succeeded = 0;
  var failed = 0;
  var conflicts = 0;
  final errors = <String>[];

  final items = state.pending.items
      .where((edit) => onlyPath == null || edit.relativePath == onlyPath)
      .toList();
  final total = items.length;
  var completed = 0;
  onProgress?.call(
    SyncProgress(
      phase: SyncPhase.retryingPending,
      completed: completed,
      total: total,
    ),
  );

  for (final edit in items) {
    final rel = edit.relativePath;
    try {
      if (edit.conflict && !force) {
        conflicts++;
        failed++;
        continue;
      }
      String mirrorPath;
      try {
        mirrorPath = SafePath.resolveWithin(engine._root.path, rel);
      } on Object catch (error) {
        errors.add('unsafe_pending_path $rel: $error');
        failed++;
        continue;
      }
      if (FileSystemEntity.typeSync(mirrorPath, followLinks: false) !=
          FileSystemEntityType.file) {
        // No mirror content left to write back; drop the stale queue entry.
        state.pending.remove(rel);
        state.manifest.remove(rel);
        continue;
      }
      Uint8List bytes;
      try {
        bytes = await File(mirrorPath).readAsBytes();
      } on Object catch (error) {
        errors.add('mirror_read_failed $rel: $error');
        failed++;
        continue;
      }

      final outcome = edit.moveFrom != null
          ? await _retryMoveLocked(engine, source, state, edit, bytes,
              force: force)
          : await _retryWriteLocked(engine, source, state, edit, bytes,
              force: force);
      switch (outcome.kind) {
        case _OutcomeKind.succeeded:
          succeeded++;
        case _OutcomeKind.conflict:
          conflicts++;
          failed++;
        case _OutcomeKind.failed:
          failed++;
          if (outcome.error != null) errors.add(outcome.error!);
      }
    } finally {
      completed++;
      onProgress?.call(
        SyncProgress(
          phase: SyncPhase.retryingPending,
          completed: completed,
          total: total,
          relativePath: rel,
        ),
      );
    }
  }
  return RetryReport(
    succeeded: succeeded,
    failed: failed,
    conflicts: conflicts,
    errors: errors,
  );
}

Future<_RetryOutcome> _retryWriteLocked(
  MirrorEngine engine,
  FolderSource source,
  _EngineState state,
  PendingEdit edit,
  Uint8List bytes, {
  required bool force,
}) async {
  final rel = edit.relativePath;
  MirrorStamp? srcStamp;
  try {
    srcStamp = await source.stamp(rel);
  } on Object catch (error) {
    return _RetryOutcome.failed('source_stamp_failed $rel: $error');
  }

  if (!force) {
    final base = edit.base;
    if (base == null) {
      // The edit created a new file. If a source file now exists there it
      // changed since the empty snapshot: identical bytes are idempotent,
      // anything else is a conflict.
      if (srcStamp != null) {
        final same = await _bytesEqual(source, rel, bytes);
        if (same == true) {
          _clearPendingAfterSuccess(engine, state, rel, srcStamp, bytes);
          return const _RetryOutcome.succeeded();
        }
        if (same == false) {
          state.pending.markConflict(rel);
          return const _RetryOutcome.conflict();
        }
        return _RetryOutcome.failed('source_read_failed $rel');
      }
    } else if (srcStamp != null) {
      var changed = !srcStamp.matches(base.size, base.mtimeMs);
      Uint8List? sourceBytes;
      if (!changed &&
          engine._config.changeDetection == ChangeDetectionMode.content &&
          base.contentHash != null) {
        // Metadata still matches the saved base; verify the bytes so an
        // external same-size/same-mtime edit is not silently overwritten.
        try {
          sourceBytes = await source.readBytes(rel);
        } on Object catch (error) {
          return _RetryOutcome.failed('source_read_failed $rel: $error');
        }
        changed = sha256Hex(sourceBytes) != base.contentHash;
      }
      if (changed) {
        final same = sourceBytes != null
            ? _sameBytes(sourceBytes, bytes)
            : await _bytesEqual(source, rel, bytes);
        if (same == true) {
          _clearPendingAfterSuccess(engine, state, rel, srcStamp, bytes);
          return const _RetryOutcome.succeeded();
        }
        if (same == false) {
          state.pending.markConflict(rel);
          return const _RetryOutcome.conflict();
        }
        return _RetryOutcome.failed('source_read_failed $rel');
      }
    }
    // srcStamp == null with a non-null base means the file was deleted
    // outside the app. Writing the mirror content back restores it instead
    // of discarding the user's edit.
  }

  final written = await _safeWriteBytes(source, rel, bytes, overwrite: true);
  if (!written) return _RetryOutcome.failed('write_back_failed $rel');
  final newStamp = await _safeStamp(source, rel);
  _clearPendingAfterSuccess(engine, state, rel, newStamp, bytes);
  return const _RetryOutcome.succeeded();
}

void _clearPendingAfterSuccess(
  MirrorEngine engine,
  _EngineState state,
  String rel,
  MirrorStamp? stamp,
  List<int> bytes,
) {
  state.pending.remove(rel);
  state.manifest.remove(rel);
  final withHash = _stampWithFingerprint(stamp, _fingerprintFor(engine, bytes));
  if (withHash != null) state.manifest.recordStamp(rel, withHash);
}

Future<_RetryOutcome> _retryMoveLocked(
  MirrorEngine engine,
  FolderSource source,
  _EngineState state,
  PendingEdit edit,
  Uint8List bytes, {
  required bool force,
}) async {
  final rel = edit.relativePath;
  final from = edit.moveFrom!;
  MirrorStamp? srcFrom;
  MirrorStamp? destStamp;
  try {
    srcFrom = await source.stamp(from);
    destStamp = await source.stamp(rel);
  } on Object catch (error) {
    return _RetryOutcome.failed('source_stamp_failed $rel: $error');
  }

  if (!force) {
    // Check whether the old source file changed since the queued move's
    // base snapshot.
    if (srcFrom != null) {
      final base = edit.base;
      if (base == null) {
        final same = await _bytesEqual(source, from, bytes);
        if (same != true) {
          state.pending.markConflict(rel);
          return const _RetryOutcome.conflict();
        }
      } else {
        var changed = !srcFrom.matches(base.size, base.mtimeMs);
        Uint8List? fromBytes;
        if (!changed &&
            engine._config.changeDetection == ChangeDetectionMode.content &&
            base.contentHash != null) {
          try {
            fromBytes = await source.readBytes(from);
          } on Object catch (error) {
            return _RetryOutcome.failed('source_read_failed $from: $error');
          }
          changed = sha256Hex(fromBytes) != base.contentHash;
        }
        if (changed) {
          final same = fromBytes != null
              ? _sameBytes(fromBytes, bytes)
              : await _bytesEqual(source, from, bytes);
          if (same == true) {
            // Source already holds the mirrored bytes; still finish cleanup.
          } else if (same == false) {
            state.pending.markConflict(rel);
            return const _RetryOutcome.conflict();
          } else {
            return _RetryOutcome.failed('source_read_failed $from');
          }
        }
      }
    }
    // Check destination collisions.
    if (destStamp != null) {
      final same = await _bytesEqual(source, rel, bytes);
      if (same == false) {
        state.pending.markConflict(rel);
        return const _RetryOutcome.conflict();
      }
      if (same == null) {
        return _RetryOutcome.failed('source_read_failed $rel');
      }
    }
  }

  // Write the destination content first so the old copy is only deleted
  // once the new copy exists (copy-then-delete mirrors SAF's moveTo).
  final needsWrite = force || destStamp == null;
  if (needsWrite) {
    final wrote = await _safeWriteBytes(source, rel, bytes, overwrite: true);
    if (!wrote) return _RetryOutcome.failed('move_write_failed $rel');
  }
  if (srcFrom != null) {
    final deleted = await _safeDelete(source, from);
    if (!deleted) return _RetryOutcome.failed('move_delete_failed $from');
  }
  state.pending.remove(rel);
  state.manifest.remove(from);
  state.manifest.remove(rel);
  final fingerprint = _fingerprintFor(engine, bytes);
  final newStamp = await _safeStamp(source, rel);
  if (newStamp != null) {
    state.manifest.recordStamp(
      rel,
      _stampWithFingerprint(newStamp, fingerprint)!,
    );
  } else if (destStamp != null) {
    state.manifest.recordStamp(
      rel,
      _stampWithFingerprint(destStamp, fingerprint)!,
    );
  }
  return const _RetryOutcome.succeeded();
}

Future<ResolveResult> _runResolveConflict(
  MirrorEngine engine,
  FolderSource? source,
  String relativePath,
  ConflictResolution resolution,
) async {
  final rel = SafePath.tryNormalizeRelative(relativePath);
  if (rel == null) {
    return const ResolveResult(ok: false, error: 'invalid_path');
  }
  if (source == null) {
    return const ResolveResult(ok: false, error: 'source_unavailable');
  }
  await _ensureRoot(engine);
  final state = await _loadState(engine);
  final edit = state.pending[rel];
  if (edit == null) {
    return const ResolveResult(ok: false, error: 'no_pending_edit');
  }

  switch (resolution) {
    case ConflictResolution.keepMirror:
      final report = await _retryPendingLocked(
        engine,
        source,
        state,
        onlyPath: rel,
        force: true,
      );
      await _saveState(engine, state);
      if (!state.pending.contains(rel)) {
        return const ResolveResult(ok: true, sourceOk: true);
      }
      return ResolveResult(
        ok: false,
        error: report.errors.isNotEmpty ? report.errors.first : 'write_failed',
      );

    case ConflictResolution.keepSource:
      if (edit.moveFrom != null) {
        final from = edit.moveFrom!;
        MirrorStamp? fromStamp;
        try {
          fromStamp = await source.stamp(from);
        } on Object catch (error) {
          return ResolveResult(
            ok: false,
            error: 'source_stamp_failed: $error',
          );
        }
        try {
          await _deleteMirrorFile(engine, rel);
        } on Object {
          // Best-effort; manifest removal below forgets it.
        }
        state.manifest.remove(rel);
        state.pending.remove(rel);
        if (fromStamp != null) {
          try {
            final bytes = await source.readBytes(from);
            await _writeMirrorBytes(engine, from, bytes);
            state.manifest.recordStamp(
              from,
              _stampWithFingerprint(
                fromStamp,
                _fingerprintFor(engine, bytes),
              )!,
            );
          } on Object {
            // Next sync refreshes from the source.
          }
        }
        await _saveState(engine, state);
        return const ResolveResult(ok: true, sourceOk: true);
      }

      MirrorStamp? stamp;
      try {
        stamp = await source.stamp(rel);
      } on Object catch (error) {
        return ResolveResult(ok: false, error: 'source_stamp_failed: $error');
      }
      if (stamp != null) {
        Uint8List bytes;
        try {
          bytes = await source.readBytes(rel);
        } on Object catch (error) {
          return ResolveResult(ok: false, error: 'source_read_failed: $error');
        }
        try {
          await _writeMirrorBytes(engine, rel, bytes);
        } on Object catch (error) {
          return ResolveResult(ok: false, error: 'mirror_write_failed: $error');
        }
        state.manifest.recordStamp(
          rel,
          _stampWithFingerprint(stamp, _fingerprintFor(engine, bytes))!,
        );
      } else {
        try {
          await _deleteMirrorFile(engine, rel);
        } on Object {
          // Best-effort; manifest removal below forgets it.
        }
        state.manifest.remove(rel);
      }
      state.pending.remove(rel);
      await _saveState(engine, state);
      return const ResolveResult(ok: true, sourceOk: true);
  }
}
