/// Configuration for a [MirrorEngine] instance.
class MirrorConfig {
  const MirrorConfig({
    this.maxFileSizeBytes = 32 * 1024 * 1024,
    this.includeHidden = false,
    this.pathFilter,
    this.manifestFileName = defaultManifestFileName,
    this.pendingFileName = defaultPendingFileName,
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

  /// State file names are reserved and can never be used as mirrored paths.
  bool isReservedPath(String normalizedRelativePath) =>
      normalizedRelativePath == manifestFileName ||
      normalizedRelativePath == pendingFileName;
}
