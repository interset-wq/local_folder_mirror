/// Report of one [MirrorEngine.sync] run.
class SyncReport {
  const SyncReport({
    this.sourceAvailable = true,
    this.copied = 0,
    this.unchanged = 0,
    this.skippedBySize = 0,
    this.pruned = 0,
    this.retried = 0,
    this.retryFailed = 0,
    this.conflicts = 0,
    this.errors = const <String>[],
    this.pendingStateCorrupt = false,
    this.manifestStateCorrupt = false,
  });

  /// Whether the source folder could be opened and listed.
  final bool sourceAvailable;

  /// Number of files written into the mirror.
  final int copied;

  /// Number of source files whose mirror was already up to date.
  final int unchanged;

  /// Number of source files skipped because they exceed the size cap.
  final int skippedBySize;

  /// Number of stale mirror files removed because they disappeared from source.
  final int pruned;

  /// Pending edits successfully written back during this sync.
  final int retried;

  /// Pending edits that still failed or are in conflict after this sync.
  final int retryFailed;

  /// Pending entries currently marked as conflicted.
  final int conflicts;

  /// Non-fatal errors collected while copying individual files.
  final List<String> errors;

  /// True if the pending queue file was corrupt before this sync.
  final bool pendingStateCorrupt;

  /// True if the manifest file was corrupt before this sync.
  final bool manifestStateCorrupt;

  bool get hasErrors => errors.isNotEmpty;
}

/// Report of one [MirrorEngine.retryPending] run.
class RetryReport {
  const RetryReport({
    this.sourceAvailable = true,
    this.succeeded = 0,
    this.failed = 0,
    this.conflicts = 0,
    this.errors = const <String>[],
  });

  /// Whether a source was available to retry against.
  final bool sourceAvailable;
  final int succeeded;
  final int failed;

  /// Entries skipped because they are marked conflicted and `force` was false.
  final int conflicts;
  final List<String> errors;

  bool get hasPendingFailures => failed > 0;
}

/// Result of saving an edit to the mirror and attempting write-back.
class SaveResult {
  const SaveResult({
    required this.mirrorOk,
    required this.sourceOk,
    required this.pending,
    this.error,
  });

  /// Whether the mirror file was written.
  final bool mirrorOk;

  /// Whether the source folder was updated immediately.
  final bool sourceOk;

  /// Whether the edit is waiting in the pending write-back queue.
  final bool pending;

  final String? error;

  bool get ok => mirrorOk && sourceOk;
}

/// Result of resolving a pending conflict.
class ResolveResult {
  const ResolveResult({required this.ok, this.sourceOk = false, this.error});

  final bool ok;
  final bool sourceOk;
  final String? error;
}

/// Result of renaming or moving a mirrored file.
class MoveResult {
  const MoveResult({
    required this.mirrorOk,
    required this.sourceOk,
    required this.pending,
    this.error,
  });

  final bool mirrorOk;
  final bool sourceOk;

  /// Whether the source move is queued for later retry.
  final bool pending;
  final String? error;

  bool get ok => mirrorOk && sourceOk;
}

/// How an explicit conflict resolution should proceed.
enum ConflictResolution {
  /// Overwrite the source with the mirrored version (forces the pending entry).
  keepMirror,

  /// Discard the mirrored edit and refresh the mirror from the source.
  keepSource,
}

/// Phase of a [MirrorEngine.sync] run reported via [SyncProgress].
enum SyncPhase {
  /// Source folder is being listed.
  listing,

  /// Mirror files are being copied or refreshed from the source.
  copying,

  /// Stale mirror files are being removed.
  pruning,

  /// Queued local edits are being retried against the source.
  retryingPending,

  /// Sync finished.
  done,
}

/// Progress snapshot emitted during [MirrorEngine.sync].
class SyncProgress {
  const SyncProgress({
    required this.phase,
    this.completed = 0,
    this.total,
    this.relativePath,
  });

  /// Current sync phase.
  final SyncPhase phase;

  /// Number of items completed in the current phase, when known.
  final int completed;

  /// Total number of items in the current phase, when known.
  final int? total;

  /// Relative path of the item currently being processed, when relevant.
  final String? relativePath;
}
