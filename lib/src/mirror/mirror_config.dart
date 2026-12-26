/// How incremental sync decides whether a mirrored file is up to date.
enum ChangeDetectionMode {
  /// Compare only source size and modification time. Unchanged files are not
  /// read, which keeps sync cheap on SAF and slow storage.
  metadata,

  /// Compare size and modification time first, then verify a SHA-256 content
  /// hash stored in the manifest. Files whose metadata matches are read from
  /// the source to detect edits that preserved both size and mtime.
  content,
}

/// Configuration for a [MirrorEngine] instance.
class MirrorConfig {
  const MirrorConfig({
    this.maxFileSizeBytes = 32 * 1024 * 1024,
    this.includeHidden = false,
    this.pathFilter,
    this.manifestFileName = defaultManifestFileName,
    this.pendingFileName = defaultPendingFileName,
    this.changeDetection = ChangeDetectionMode.metadata,
  });

  static const String defaultManifestFileName = '.lfm_manifest.json';
  static const String defaultPendingFileName = '.lfm_pending.json';

  /// Files larger than this are not mirrored. A previously mirrored file that
  /// grows beyond the cap is removed from the mirror on the next sync unless
  /// it has a pending edit.
  final int maxFileSizeBytes;

  /// Whether files or directories whose name starts with `.` are mirrored.
  final bool includeHidden;

  /// Optional filter applied to normalized relative paths during sync.
  /// Pending write-backs and explicit edits are never filtered.
  final bool Function(String relativePath)? pathFilter;

  final String manifestFileName;
  final String pendingFileName;

  /// Change detection strategy used by sync and pending write-back conflict
  /// checks. Defaults to metadata-only for backwards compatibility and to
  /// avoid reading unchanged files.
  final ChangeDetectionMode changeDetection;

  /// State file names are reserved and can never be used as mirrored paths.
  bool isReservedPath(String normalizedRelativePath) =>
      normalizedRelativePath == manifestFileName ||
      normalizedRelativePath == pendingFileName;
}
