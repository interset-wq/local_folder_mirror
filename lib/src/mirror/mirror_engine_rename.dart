part of 'mirror_engine.dart';

Future<MoveResult> _runRename(
  MirrorEngine engine,
  FolderSource? source,
  String fromRelativePath,
  String toRelativePath,
) async {
  final from = SafePath.tryNormalizeRelative(fromRelativePath);
  final to = SafePath.tryNormalizeRelative(toRelativePath);
  if (from == null ||
      to == null ||
      engine._config.isReservedPath(from) ||
      engine._config.isReservedPath(to)) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'invalid_path',
    );
  }
  if (from == to) {
    return const MoveResult(mirrorOk: true, sourceOk: true, pending: false);
  }
  try {
    await _ensureRoot(engine);
  } on Object catch (error) {
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'mirror_unavailable: $error',
    );
  }
  final state = await _loadState(engine);
  String fromPath;
  String toPath;
  try {
    fromPath = SafePath.resolveWithin(engine._root.path, from);
    toPath = SafePath.resolveWithin(engine._root.path, to);
  } on Object catch (error) {
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'unsafe_path: $error',
    );
  }
  if (FileSystemEntity.typeSync(fromPath, followLinks: false) !=
      FileSystemEntityType.file) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'not_found',
    );
  }
  if (FileSystemEntity.typeSync(toPath, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'target_exists',
    );
  }
  if (state.pending.contains(to)) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'target_pending',
    );
  }
  final oldPending = state.pending[from];
  final oldStamp = state.manifest.stampOf(from);

  try {
    SafePath.ensureParentWithin(engine._root.path, to);
    await File(fromPath).rename(toPath);
  } on Object catch (error) {
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'mirror_rename_failed: $error',
    );
  }

  state.pending.remove(from);
  state.manifest.remove(from);

  MirrorStamp? sourceFromStamp;
  if (source != null) {
    sourceFromStamp = await _safeStamp(source, from);
  }
  final sourceHasFrom = sourceFromStamp != null;

  if (oldPending != null) {
    // Never bypass a pending edit by renaming source content alone. Queue
    // a move that carries the edit base and conflict state to the new
    // path; retry writes mirror bytes to the destination and removes the
    // old source path.
    final String? moveFrom;
    if (oldPending.moveFrom != null) {
      moveFrom = oldPending.moveFrom;
    } else if (oldPending.base == null && !sourceHasFrom) {
      moveFrom = null;
    } else {
      moveFrom = from;
    }
    state.pending.put(
      PendingEdit(
        relativePath: to,
        base: oldPending.base,
        conflict: oldPending.conflict,
        moveFrom: moveFrom,
      ),
    );
    await _saveState(engine, state);
    return MoveResult(
      mirrorOk: true,
      sourceOk: false,
      pending: true,
      error: oldPending.conflict ? 'conflict' : null,
    );
  }

  // No pending edit: try to rename directly in the source.
  if (source != null && sourceHasFrom) {
    final sourceToStamp = await _safeStamp(source, to);
    var renamed = false;
    if (sourceToStamp == null) {
      renamed = await _safeRename(source, from, to);
    }
    if (renamed) {
      final fetchedStamp = await _safeStamp(source, to);
      final stamp = fetchedStamp ?? sourceFromStamp;
      String? fingerprint = oldStamp?.contentHash;
      if (fingerprint == null &&
          engine._config.changeDetection == ChangeDetectionMode.content) {
        fingerprint = await _mirrorFingerprint(engine, to);
      }
      state.manifest.remove(to);
      state.manifest.recordStamp(
        to,
        _stampWithFingerprint(stamp, fingerprint)!,
      );
      await _saveState(engine, state);
      return const MoveResult(mirrorOk: true, sourceOk: true, pending: false);
    }
    state.pending.put(
      PendingEdit(relativePath: to, base: oldStamp, moveFrom: from),
    );
    await _saveState(engine, state);
    return const MoveResult(
      mirrorOk: true,
      sourceOk: false,
      pending: true,
      error: 'source_rename_failed',
    );
  }

  if (source == null) {
    state.pending.put(
      PendingEdit(relativePath: to, base: oldStamp, moveFrom: from),
    );
    await _saveState(engine, state);
    return const MoveResult(
      mirrorOk: true,
      sourceOk: false,
      pending: true,
      error: 'source_unavailable',
    );
  }

  // Source is available but the old file is missing (for example it was
  // deleted externally). Queue a move so retry can restore the content at
  // the new path.
  state.pending.put(
    PendingEdit(relativePath: to, base: oldStamp, moveFrom: from),
  );
  await _saveState(engine, state);
  return const MoveResult(
    mirrorOk: true,
    sourceOk: false,
    pending: true,
    error: 'source_missing',
  );
}

/// Strict rename used by hosts whose rename UI expects both copy and source
/// to stay at the original path when the source operation cannot complete.
///
/// Preconditions are checked before the mirror is touched. Pending edits are
/// written to the destination immediately (renaming the source first when the
/// old source path exists), and any source failure rolls the mirror rename
/// back without leaving a pending move entry.
Future<MoveResult> _runRenameStrict(
  MirrorEngine engine,
  FolderSource? source,
  String fromRelativePath,
  String toRelativePath,
) async {
  final from = SafePath.tryNormalizeRelative(fromRelativePath);
  final to = SafePath.tryNormalizeRelative(toRelativePath);
  if (from == null ||
      to == null ||
      engine._config.isReservedPath(from) ||
      engine._config.isReservedPath(to)) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'invalid_path',
    );
  }
  if (from == to) {
    return const MoveResult(mirrorOk: true, sourceOk: true, pending: false);
  }
  try {
    await _ensureRoot(engine);
  } on Object catch (error) {
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'mirror_unavailable: $error',
    );
  }
  final state = await _loadState(engine);
  String fromPath;
  String toPath;
  try {
    fromPath = SafePath.resolveWithin(engine._root.path, from);
    toPath = SafePath.resolveWithin(engine._root.path, to);
  } on Object catch (error) {
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'unsafe_path: $error',
    );
  }
  if (FileSystemEntity.typeSync(fromPath, followLinks: false) !=
      FileSystemEntityType.file) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'not_found',
    );
  }
  if (FileSystemEntity.typeSync(toPath, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'target_exists',
    );
  }
  if (state.pending.contains(to)) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'target_pending',
    );
  }
  final oldPending = state.pending[from];
  final oldStamp = state.manifest.stampOf(from);

  if (source == null) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'source_unavailable',
    );
  }
  MirrorStamp? sourceFrom;
  MirrorStamp? sourceTo;
  try {
    sourceFrom = await source.stamp(from);
    sourceTo = await source.stamp(to);
  } on Object {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'source_unavailable',
    );
  }
  if (oldPending == null && sourceFrom == null) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'source_missing',
    );
  }
  if (sourceTo != null) {
    return const MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'source_target_exists',
    );
  }

  Uint8List? pendingBytes;
  if (oldPending != null) {
    try {
      pendingBytes = await File(fromPath).readAsBytes();
    } on Object {
      return const MoveResult(
        mirrorOk: false,
        sourceOk: false,
        pending: false,
        error: 'mirror_read_failed',
      );
    }
  }

  try {
    SafePath.ensureParentWithin(engine._root.path, to);
    await File(fromPath).rename(toPath);
  } on Object catch (error) {
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: 'mirror_rename_failed: $error',
    );
  }

  Future<MoveResult> rollback(String error) async {
    try {
      if (FileSystemEntity.typeSync(toPath, followLinks: false) ==
              FileSystemEntityType.file &&
          FileSystemEntity.typeSync(fromPath, followLinks: false) ==
              FileSystemEntityType.notFound) {
        await File(toPath).rename(fromPath);
      }
    } on Object {
      // Best-effort; the caller still gets an unsuccessful result.
    }
    return MoveResult(
      mirrorOk: false,
      sourceOk: false,
      pending: false,
      error: error,
    );
  }

  if (oldPending != null) {
    if (sourceFrom != null) {
      final renamed = await _safeRename(source, from, to);
      if (!renamed) return rollback('source_rename_failed');
      final wrote = await _safeWriteBytes(
        source,
        to,
        pendingBytes!,
        overwrite: true,
      );
      if (!wrote) {
        await _safeRename(source, to, from);
        return rollback('source_write_failed');
      }
    } else {
      final wrote = await _safeWriteBytes(
        source,
        to,
        pendingBytes!,
        overwrite: false,
      );
      if (!wrote) return rollback('source_write_failed');
    }
  } else {
    final renamed = await _safeRename(source, from, to);
    if (!renamed) return rollback('source_rename_failed');
  }

  state.pending.remove(from);
  state.pending.remove(to);
  state.manifest.remove(from);
  state.manifest.remove(to);
  final newStamp = await _safeStamp(source, to);
  if (newStamp != null) {
    String? fingerprint;
    if (oldPending != null) {
      if (engine._config.changeDetection == ChangeDetectionMode.content) {
        fingerprint = sha256Hex(pendingBytes!);
      }
    } else {
      fingerprint = oldStamp?.contentHash;
      if (fingerprint == null &&
          engine._config.changeDetection == ChangeDetectionMode.content) {
        fingerprint = await _mirrorFingerprint(engine, to);
      }
    }
    state.manifest.recordStamp(
      to,
      _stampWithFingerprint(newStamp, fingerprint)!,
    );
  }
  await _saveState(engine, state);
  return const MoveResult(mirrorOk: true, sourceOk: true, pending: false);
}
