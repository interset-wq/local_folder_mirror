import 'dart:typed_data';

import 'package:saf/saf.dart';

import '../mirror/mirror_state.dart';
import '../mirror/safe_path.dart';
import 'folder_source.dart';

/// [FolderSource] backed by an Android Storage Access Framework tree URI.
///
/// Uses the maintained `saf` plugin for persisted tree grant traversal and
/// document I/O, while path normalization and safety checks stay in Dart.
class SafFolderSource implements FolderSource {
  SafFolderSource(this.rootUri, {Saf? saf}) : _saf = saf ?? Saf();

  final String rootUri;
  final Saf _saf;

  @override
  Future<List<SourceFile>> list() async {
    try {
      final files = <SourceFile>[];
      await for (final entry in _saf.walk(rootUri)) {
        final file = entry.file;
        if (file.isDir) continue;
        final rel = SafePath.tryNormalizeRelative(entry.relativePath);
        if (rel == null) continue;
        files.add(
          SourceFile(
            relativePath: rel,
            size: file.length,
            mtimeMs: file.lastModified,
          ),
        );
      }
      return files;
    } on Object catch (error) {
      throw SourceUnavailableException('Cannot list SAF folder: $error');
    }
  }

  Future<SafDocumentFile?> _find(String relativePath) async {
    final normalized = SafePath.normalizeRelative(relativePath);
    final segments = normalized.split('/');
    return _saf.child(rootUri, segments);
  }

  @override
  Future<MirrorStamp?> stamp(String relativePath) async {
    final doc = await _find(relativePath);
    if (doc == null || doc.isDir) return null;
    return MirrorStamp(doc.length, doc.lastModified);
  }

  @override
  Future<Uint8List> readBytes(String relativePath) async {
    final doc = await _find(relativePath);
    if (doc == null || doc.isDir) {
      throw SourceUnavailableException('SAF file not found: $relativePath');
    }
    return _saf.readFileBytes(doc.uri);
  }

  @override
  Future<bool> writeBytes(
    String relativePath,
    List<int> bytes, {
    bool overwrite = true,
  }) async {
    try {
      final normalized = SafePath.normalizeRelative(relativePath);
      final segments = normalized.split('/');
      final name = segments.removeLast();
      final existing = await _saf.child(
          rootUri, segments.isEmpty ? [name] : [...segments, name]);
      if (existing != null) {
        if (existing.isDir) return false;
        if (!overwrite) return false;
      }
      final parentUri = segments.isEmpty
          ? rootUri
          : (await _saf.mkdirp(rootUri, segments)).uri;
      final written = await _saf.writeFileBytes(
        parentUri,
        name,
        _mimeOf(name),
        Uint8List.fromList(bytes),
        overwrite: existing != null,
      );
      if (written.name != name) {
        // Some providers auto-rename on a race; do not leave a stray copy.
        try {
          await _saf.delete(written.uri);
        } on Object {
          // Best-effort cleanup.
        }
        return false;
      }
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> rename(String fromRelativePath, String toRelativePath) async {
    try {
      final from = SafePath.normalizeRelative(fromRelativePath);
      final to = SafePath.normalizeRelative(toRelativePath);
      if (from == to) return true;
      final fromSegments = from.split('/');
      final toSegments = to.split('/');
      final fromName = fromSegments.removeLast();
      final toName = toSegments.removeLast();
      final fromParentUri = fromSegments.isEmpty
          ? rootUri
          : (await _saf.child(rootUri, fromSegments))?.uri;
      if (fromParentUri == null) return false;
      final source = await _saf.child(fromParentUri, [fromName]);
      if (source == null || source.isDir) return false;
      final destination = await _saf.child(
          rootUri, toSegments.isEmpty ? [toName] : [...toSegments, toName]);
      if (destination != null) return false;
      final sameParent = fromSegments.join('/') == toSegments.join('/');
      if (sameParent) {
        final renamed = await _saf.rename(source.uri, toName);
        return renamed.name == toName;
      }
      final destDir = toSegments.isEmpty
          ? rootUri
          : (await _saf.mkdirp(rootUri, toSegments)).uri;
      final moved = await _saf.moveTo(source.uri, destDir);
      if (moved.name == toName) return true;
      final renamed = await _saf.rename(moved.uri, toName);
      return renamed.name == toName;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> delete(String relativePath) async {
    try {
      final doc = await _find(relativePath);
      if (doc == null || doc.isDir) return false;
      await _saf.delete(doc.uri);
      return true;
    } on Object {
      return false;
    }
  }

  static String _mimeOf(String name) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 ? name.substring(dot).toLowerCase() : '';
    return switch (ext) {
      '.md' || '.markdown' || '.mdx' => 'text/markdown',
      '.txt' || '.log' => 'text/plain',
      '.json' => 'application/json',
      '.yaml' || '.yml' => 'application/yaml',
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.gif' => 'image/gif',
      '.svg' => 'image/svg+xml',
      '.pdf' => 'application/pdf',
      _ => 'application/octet-stream',
    };
  }
}
