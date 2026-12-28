import 'dart:io';
import 'dart:typed_data';

import '../access/folder_source.dart';
import 'async_lock.dart';
import 'atomic_file.dart';
import 'content_hash.dart';
import 'mirror_config.dart';
import 'mirror_reports.dart';
import 'mirror_state.dart';
import 'mirror_state_store.dart';
import 'safe_path.dart';

part 'mirror_engine_pending.dart';
part 'mirror_engine_rename.dart';
part 'mirror_engine_support.dart';
part 'mirror_engine_sync.dart';

/// Crash-safe incremental mirror engine for one granted folder.
///
/// The engine is independent of Flutter and platform channels: callers pass a
/// [FolderSource] (real path, SAF, or a fake in tests) and a mirror directory.
/// All operations are serialized per engine instance.
class MirrorEngine {
  MirrorEngine({
    required Directory mirrorDirectory,
    MirrorConfig config = const MirrorConfig(),
  })  : _root = mirrorDirectory,
        _config = config,
        _store = MirrorStateStore(mirrorDirectory, config: config);

  final Directory _root;
  final MirrorConfig _config;
  final MirrorStateStore _store;
  final SerialLock _lock = SerialLock();

  MirrorConfig get config => _config;
  Directory get mirrorDirectory => _root;
  MirrorStateStore get stateStore => _store;

  // ---------------------------------------------------------------------
  // Read-only state accessors
  // ---------------------------------------------------------------------

  Future<List<PendingEdit>> pendingEdits() async =>
      (await _store.load()).pending.items;

  Future<List<PendingEdit>> conflicts() async =>
      (await pendingEdits()).where((edit) => edit.conflict).toList();

  Future<int> pendingCount() async => (await _store.load()).pending.length;

  Future<MirrorManifest> readManifest() async => (await _store.load()).manifest;

  Future<MirrorStateLoad> readState() => _store.load();

  // ---------------------------------------------------------------------
  // Sync
  // ---------------------------------------------------------------------

  /// Retries pending write-backs, then incrementally copies changed source
  /// files into the mirror and removes mirror files deleted from the source.
  ///
  /// A `null` source means access could not be opened; the mirror and state
  /// are left untouched and [SyncReport.sourceAvailable] is `false`.
  ///
  /// When [onProgress] is provided it receives [SyncProgress] snapshots at
  /// sensible points during the run.
  ///
  /// When [retryPending] is false, queued pending edits are left untouched
  /// instead of being retried before the source scan. Pending paths are still
  /// protected from being overwritten by stale source content. Callers that
  /// separate retry from sync (or expose a raw sync in tests) can pass false.
  Future<SyncReport> sync(
    FolderSource? source, {
    bool retryPending = true,
    void Function(SyncProgress progress)? onProgress,
  }) =>
      _lock.synchronized(
        () => _runSync(
          this,
          source,
          retryPending: retryPending,
          onProgress: onProgress,
        ),
      );

  // ---------------------------------------------------------------------
  // Saving edits (mirror first, then source with pending fallback)
  // ---------------------------------------------------------------------

  /// Saves [bytes] for [relativePath] into the mirror and tries to write it
  /// back to [source].
  ///
  /// The mirror write always succeeds independently of source availability.
  /// If the source write fails, the path stays in the pending queue with the
  /// previous source snapshot as its conflict base.
  Future<SaveResult> saveEdit(
    FolderSource? source,
    String relativePath,
    List<int> bytes,
  ) =>
      _lock.synchronized(
        () => _runSaveEdit(this, source, relativePath, bytes),
      );

  // ---------------------------------------------------------------------
  // Pending write-back retry and conflict handling
  // ---------------------------------------------------------------------

  /// Retries every pending write-back. With [force] true, conflict markers
  /// and destination collisions are overwritten with the mirror version.
  Future<RetryReport> retryPending(FolderSource? source,
          {bool force = false}) =>
      _lock.synchronized(
        () => _runRetryPending(this, source, force: force),
      );

  /// Explicitly resolves a conflicted pending entry.
  ///
  /// [ConflictResolution.keepMirror] forces the pending write/move to the
  /// source. [ConflictResolution.keepSource] discards the mirror edit and
  /// refreshes the mirror file from the current source snapshot.
  Future<ResolveResult> resolveConflict(
    FolderSource? source,
    String relativePath,
    ConflictResolution resolution,
  ) =>
      _lock.synchronized(
        () => _runResolveConflict(this, source, relativePath, resolution),
      );

  // ---------------------------------------------------------------------
  // Rename / move with pending support
  // ---------------------------------------------------------------------

  /// Renames or moves a mirrored file.
  ///
  /// When [source] is available the source is renamed immediately. If that is
  /// impossible (source offline, provider refuses, target collides) or the
  /// file already has a pending edit, the mirror rename is kept and a pending
  /// entry with [PendingEdit.moveFrom] records the source move for retry.
  ///
  /// With [rollbackOnSourceFailure] true, the source and mirror stay in sync
  /// atomically from the caller's perspective: pending edits are written to
  /// the destination immediately, and any source failure rolls the mirror
  /// rename back and returns an unsuccessful [MoveResult] without queueing a
  /// pending move. This suits in-place rename UI where a failed source rename
  /// should leave both sides at the old path.
  Future<MoveResult> rename(
    FolderSource? source,
    String fromRelativePath,
    String toRelativePath, {
    bool rollbackOnSourceFailure = false,
  }) =>
      _lock.synchronized(
        () => rollbackOnSourceFailure
            ? _runRenameStrict(this, source, fromRelativePath, toRelativePath)
            : _runRename(this, source, fromRelativePath, toRelativePath),
      );
}
