part of 'mirror_engine.dart';

Future<SyncReport> _runSync(
  MirrorEngine engine,
  FolderSource? source, {
  bool retryPending = true,
  void Function(SyncProgress progress)? onProgress,
}) async {
  void report(SyncProgress progress) => onProgress?.call(progress);

  if (source == null) {
    final state = await engine._store.load();
    report(const SyncProgress(phase: SyncPhase.done));
    return SyncReport(
      sourceAvailable: false,
      manifestStateCorrupt: state.manifestCorrupt,
      pendingStateCorrupt: state.pendingCorrupt,
    );
  }
  try {
    await _ensureRoot(engine);
  } on Object catch (error) {
    report(const SyncProgress(phase: SyncPhase.done));
    return SyncReport(
      sourceAvailable: false,
      errors: <String>['mirror_root_unavailable: $error'],
    );
  }
  final state = await _loadState(engine);
  final hadPending = !state.pending.isEmpty;

  // 1. Give queued edits a chance to reach the source first. Writing them
  //    back changes the source snapshot so the scan below sees them as
  //    already up to date.
  var retry = const RetryReport();
  if (hadPending && retryPending) {
    retry = await _retryPendingLocked(
      engine,
      source,
      state,
      onProgress: onProgress,
    );
  }

  // 2. List the source. If the whole folder is unavailable, keep the old
  //    mirror intact rather than pruning everything.
  report(const SyncProgress(phase: SyncPhase.listing));
  List<SourceFile> files;
  try {
    files = await source.list();
  } on SourceUnavailableException catch (error) {
    if (hadPending) await _saveState(engine, state);
    report(const SyncProgress(phase: SyncPhase.done));
    return SyncReport(
      sourceAvailable: false,
      retried: retry.succeeded,
      retryFailed: retry.failed,
      conflicts: state.pending.conflictCount,
      manifestStateCorrupt: state.manifestCorrupt,
      pendingStateCorrupt: state.pendingCorrupt,
      errors: <String>[...retry.errors, 'source_unavailable: ${error.message}'],
    );
  } on Object catch (error) {
    if (hadPending) await _saveState(engine, state);
    report(const SyncProgress(phase: SyncPhase.done));
    return SyncReport(
      sourceAvailable: false,
      retried: retry.succeeded,
      retryFailed: retry.failed,
      conflicts: state.pending.conflictCount,
      manifestStateCorrupt: state.manifestCorrupt,
      pendingStateCorrupt: state.pendingCorrupt,
      errors: <String>[...retry.errors, 'source_list_failed: $error'],
    );
  }

  final safeMode = state.pendingCorrupt;
  final errors = <String>[...retry.errors];
  final seen = <String>{};
  var copied = 0;
  var unchanged = 0;
  var skippedBySize = 0;
  var pruned = 0;

  final sorted = List<SourceFile>.of(files)
    ..sort((a, b) => a.relativePath.compareTo(b.relativePath));

  report(
    SyncProgress(
      phase: SyncPhase.listing,
      completed: 0,
      total: sorted.length,
    ),
  );

  report(
    SyncProgress(
      phase: SyncPhase.copying,
      completed: 0,
      total: sorted.length,
    ),
  );

  var copiedProgress = 0;
  for (final file in sorted) {
    final rel = SafePath.tryNormalizeRelative(file.relativePath);
    if (rel == null || rel != file.relativePath) {
      errors.add('invalid_source_path: ${file.relativePath}');
      continue;
    }
    if (engine._config.isReservedPath(rel)) continue;
    if (!engine._config.includeHidden && SafePath.isHidden(rel)) continue;
    final filter = engine._config.pathFilter;
    if (filter != null && !filter(rel)) continue;
    if (file.size < 0 || file.size > engine._config.maxFileSizeBytes) {
      skippedBySize++;
      continue;
    }
    // Pending edits must never be overwritten by stale source content.
    if (state.pending.contains(rel)) {
      seen.add(rel);
      continue;
    }
    // A queued move will remove this old source path; do not resurrect it.
    if (state.pending.hasMoveFrom(rel)) continue;

    seen.add(rel);

    String mirrorPath;
    var mirrorExists = false;
    try {
      mirrorPath = SafePath.resolveWithin(engine._root.path, rel);
      mirrorExists =
          FileSystemEntity.typeSync(mirrorPath, followLinks: false) ==
              FileSystemEntityType.file;
    } on Object catch (error) {
      errors.add('unsafe_mirror_path $rel: $error');
      continue;
    }

    // While the pending queue was corrupt we cannot know which mirror files
    // contain un-written edits, so existing mirror files win.
    if (safeMode && mirrorExists) {
      unchanged++;
      continue;
    }

    final contentMode =
        engine._config.changeDetection == ChangeDetectionMode.content;
    final existingStamp = state.manifest.stampOf(rel);
    final metadataMatches = mirrorExists &&
        existingStamp != null &&
        existingStamp.matches(file.size, file.mtimeMs);

    if (metadataMatches) {
      if (!contentMode) {
        unchanged++;
        continue;
      }
      // Content mode: metadata matches, so read the source and verify the
      // fingerprint before deciding the file is unchanged.
      Uint8List bytes;
      try {
        bytes = await source.readBytes(rel);
      } on Object catch (error) {
        errors.add('source_read_failed $rel: $error');
        continue;
      }
      if (bytes.length > engine._config.maxFileSizeBytes) {
        skippedBySize++;
        continue;
      }
      final fingerprint = sha256Hex(bytes);
      if (existingStamp.contentHash != null) {
        if (existingStamp.contentHash == fingerprint) {
          unchanged++;
          continue;
        }
      } else {
        // Manifest written before fingerprints were recorded (or entry
        // created through metadata-only paths). Compare the mirror copy so
        // an unchanged legacy file is not rewritten on the first content
        // sync, while a stale same-metadata mirror is still repaired.
        final mirrorSame = await _mirrorBytesEqual(engine, rel, bytes);
        if (mirrorSame == true) {
          state.manifest.record(
            rel,
            bytes.length,
            file.mtimeMs,
            contentHash: fingerprint,
          );
          unchanged++;
          continue;
        }
      }
      try {
        await _writeMirrorBytes(engine, rel, bytes);
      } on Object catch (error) {
        errors.add('mirror_write_failed $rel: $error');
        continue;
      }
      state.manifest.record(
        rel,
        bytes.length,
        file.mtimeMs,
        contentHash: fingerprint,
      );
      copied++;
      copiedProgress++;
      report(
        SyncProgress(
          phase: SyncPhase.copying,
          completed: copiedProgress,
          total: sorted.length,
          relativePath: rel,
        ),
      );
      continue;
    }

    Uint8List bytes;
    try {
      bytes = await source.readBytes(rel);
    } on Object catch (error) {
      errors.add('source_read_failed $rel: $error');
      continue;
    }
    if (bytes.length > engine._config.maxFileSizeBytes) {
      skippedBySize++;
      continue;
    }
    try {
      await _writeMirrorBytes(engine, rel, bytes);
    } on Object catch (error) {
      errors.add('mirror_write_failed $rel: $error');
      continue;
    }
    state.manifest.record(
      rel,
      bytes.length,
      file.mtimeMs,
      contentHash: contentMode ? sha256Hex(bytes) : null,
    );
    copied++;
    copiedProgress++;
    report(
      SyncProgress(
        phase: SyncPhase.copying,
        completed: copiedProgress,
        total: sorted.length,
        relativePath: rel,
      ),
    );
  }

  // 3. Remove mirror files whose source disappeared, except pending files.
  if (!safeMode) {
    pruned = await _pruneLocked(engine, state, seen, errors, onProgress);
  } else {
    errors.add('pending_state_corrupt: existing mirror files preserved');
  }

  // 4. Drop pending entries whose mirror content no longer exists.
  for (final edit in state.pending.items.toList()) {
    if (!_mirrorFileExists(engine, edit.relativePath)) {
      state.pending.remove(edit.relativePath);
      state.manifest.remove(edit.relativePath);
    }
  }

  await _saveState(engine, state);

  report(
    SyncProgress(
      phase: SyncPhase.done,
      completed: copied + pruned,
      total: sorted.length,
    ),
  );

  return SyncReport(
    sourceAvailable: true,
    copied: copied,
    unchanged: unchanged,
    skippedBySize: skippedBySize,
    pruned: pruned,
    retried: retry.succeeded,
    retryFailed: retry.failed,
    conflicts: state.pending.conflictCount,
    errors: errors,
    manifestStateCorrupt: state.manifestCorrupt,
    pendingStateCorrupt: state.pendingCorrupt,
  );
}

Future<int> _pruneLocked(
  MirrorEngine engine,
  _EngineState state,
  Set<String> seen,
  List<String> errors, [
  void Function(SyncProgress progress)? onProgress,
]) async {
  var pruned = 0;
  final stale = state.manifest.stalePaths(seen);
  final toPrune = <String>[];
  for (final rel in stale) {
    if (state.pending.contains(rel) || state.pending.hasMoveFrom(rel)) {
      continue;
    }
    toPrune.add(rel);
  }
  if (toPrune.isNotEmpty) {
    onProgress?.call(
      SyncProgress(
        phase: SyncPhase.pruning,
        completed: 0,
        total: toPrune.length,
      ),
    );
  }
  for (final rel in toPrune) {
    try {
      final path = SafePath.resolveWithin(engine._root.path, rel);
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.file) {
        await File(path).delete();
        pruned++;
        onProgress?.call(
          SyncProgress(
            phase: SyncPhase.pruning,
            completed: pruned,
            total: toPrune.length,
            relativePath: rel,
          ),
        );
      }
    } on Object catch (error) {
      errors.add('prune_failed $rel: $error');
    }
    state.manifest.remove(rel);
  }
  if (pruned > 0) await _pruneEmptyDirs(engine);
  return pruned;
}

Future<void> _pruneEmptyDirs(MirrorEngine engine) async {
  try {
    final dirs = engine._root
        .listSync(recursive: true, followLinks: false)
        .whereType<Directory>()
        .toList()
      ..sort((a, b) => _depth(b.path).compareTo(_depth(a.path)));
    for (final dir in dirs) {
      try {
        if (dir.listSync(followLinks: false).isEmpty) {
          await dir.delete();
        }
      } on Object {
        // Best-effort cleanup; a non-empty or locked dir stays.
      }
    }
  } on Object {
    // Best-effort cleanup.
  }
}

int _depth(String path) => path.split(Platform.pathSeparator).length;
