import 'dart:io';
import 'dart:typed_data';

import '../mirror/atomic_file.dart';
import '../mirror/mirror_state.dart';
import '../mirror/safe_path.dart';
import 'folder_source.dart';

/// [FolderSource] backed by a real filesystem path (desktop, or an iOS
/// security-scoped folder while access is active).
///
/// Symlinks are never followed: listing skips `Link` entries, and every
/// read/write checks each path component with `followLinks: false`.
class PathFolderSource implements FolderSource {
  PathFolderSource(String rootPath) : _root = _stripTrailingSeparator(rootPath);

  final String _root;

  String get rootPath => _root;

  static String _stripTrailingSeparator(String path) {
    final sep = Platform.pathSeparator;
    if (path.length > 1 && path.endsWith(sep)) {
      return path.substring(0, path.length - 1);
    }
    return path;
  }

  bool get _rootExists {
    final type = FileSystemEntity.typeSync(_root);
    return type == FileSystemEntityType.directory;
  }

  @override
  Future<List<SourceFile>> list() async {
    if (!_rootExists) {
      throw SourceUnavailableException('Source folder not found: $_root');
    }
    final root = Directory(_root);
    final files = <SourceFile>[];
    try {
      await for (final entity
          in root.list(recursive: true, followLinks: false)) {
        // Links are emitted as Link entities because followLinks is false.
        if (entity is! File) continue;
        final prefix = '$_root${Platform.pathSeparator}';
        if (!entity.path.startsWith(prefix)) continue;
        final relRaw = entity.path.substring(prefix.length);
        final rel = SafePath.tryNormalizeRelative(relRaw);
        if (rel == null) continue;
        final type =
            await FileSystemEntity.type(entity.path, followLinks: false);
        if (type != FileSystemEntityType.file) continue;
        final stat = await entity.stat();
        files.add(
          SourceFile(
            relativePath: rel,
            size: stat.size,
            mtimeMs: stat.modified.millisecondsSinceEpoch,
          ),
        );
      }
    } on FileSystemException catch (error) {
      throw SourceUnavailableException(
        'Cannot list source folder "$_root": ${error.message}',
      );
    }
    return files;
  }

  @override
  Future<MirrorStamp?> stamp(String relativePath) async {
    if (!_rootExists) return null;
    final path = SafePath.resolveWithin(_root, relativePath);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.file) return null;
    final stat = File(path).statSync();
    return MirrorStamp(stat.size, stat.modified.millisecondsSinceEpoch);
  }

  @override
  Future<Uint8List> readBytes(String relativePath) async {
    if (!_rootExists) {
      throw SourceUnavailableException('Source folder not found: $_root');
    }
    final path = SafePath.resolveWithin(_root, relativePath);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.file) {
      throw SourceUnavailableException('Source file not found: $relativePath');
    }
    return File(path).readAsBytes();
  }

  @override
  Future<bool> writeBytes(
    String relativePath,
    List<int> bytes, {
    bool overwrite = true,
  }) async {
    try {
      if (!_rootExists) return false;
      final normalized = SafePath.normalizeRelative(relativePath);
      final path = SafePath.resolveWithin(_root, normalized);
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.directory ||
          type == FileSystemEntityType.link) {
        return false;
      }
      if (type == FileSystemEntityType.file && !overwrite) return false;
      SafePath.ensureParentWithin(_root, normalized);
      await AtomicFile.writeBytes(path, bytes);
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> rename(String fromRelativePath, String toRelativePath) async {
    try {
      if (!_rootExists) return false;
      final from = SafePath.normalizeRelative(fromRelativePath);
      final to = SafePath.normalizeRelative(toRelativePath);
      if (from == to) return true;
      final fromPath = SafePath.resolveWithin(_root, from);
      final toPath = SafePath.resolveWithin(_root, to);
      if (FileSystemEntity.typeSync(fromPath, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      if (FileSystemEntity.typeSync(toPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return false;
      }
      SafePath.ensureParentWithin(_root, to);
      await File(fromPath).rename(toPath);
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> delete(String relativePath) async {
    try {
      if (!_rootExists) return false;
      final path = SafePath.resolveWithin(_root, relativePath);
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      await File(path).delete();
      return true;
    } on Object {
      return false;
    }
  }
}
