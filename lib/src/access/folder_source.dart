import 'dart:typed_data';

import '../mirror/mirror_state.dart';

/// Metadata for one source file discovered during a folder scan.
class SourceFile {
  const SourceFile({
    required this.relativePath,
    required this.size,
    required this.mtimeMs,
  });

  /// Normalized `/`-separated path relative to the granted folder root.
  final String relativePath;
  final int size;
  final int mtimeMs;

  MirrorStamp get stamp => MirrorStamp(size, mtimeMs);

  @override
  String toString() => 'SourceFile($relativePath, $size bytes, $mtimeMs)';
}

/// Thrown when the entire source folder is missing, unauthorized or
/// unreadable. The engine keeps the existing mirror intact in that case.
class SourceUnavailableException implements Exception {
  const SourceUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'SourceUnavailableException: $message';
}

/// Read/write operations against a user-authorized folder.
///
/// Paths are always normalized `/`-separated relative paths. Implementations
/// must reject traversal and symbolic links rather than resolving them.
abstract class FolderSource {
  /// Lists all regular files under the root.
  ///
  /// Throws [SourceUnavailableException] when the root itself cannot be read
  /// so callers can preserve the mirror instead of pruning it.
  Future<List<SourceFile>> list();

  /// Returns the current snapshot of [relativePath], or `null` if the file
  /// does not exist (or is a directory).
  Future<MirrorStamp?> stamp(String relativePath);

  /// Reads the full contents of [relativePath].
  Future<Uint8List> readBytes(String relativePath);

  /// Writes [bytes] to [relativePath], creating missing parent directories.
  ///
  /// Returns `false` on an expected write failure. When [overwrite] is false
  /// an existing file is left untouched and `false` is returned.
  Future<bool> writeBytes(
    String relativePath,
    List<int> bytes, {
    bool overwrite = true,
  });

  /// Moves/renames [fromRelativePath] to [toRelativePath].
  ///
  /// Returns `false` if the source does not exist, the destination already
  /// exists, or the provider cannot perform the move.
  Future<bool> rename(String fromRelativePath, String toRelativePath);

  /// Deletes the file at [relativePath]. Returns `false` on failure.
  Future<bool> delete(String relativePath);
}
