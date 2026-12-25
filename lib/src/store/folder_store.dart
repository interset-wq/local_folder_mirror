import 'dart:convert';
import 'dart:io';

import '../access/folder_grant.dart';
import '../mirror/atomic_file.dart';

/// Persistent store for the list of authorized folders.
///
/// Inject any implementation into [LocalFolderMirror]. The package ships an
/// in-memory store for tests and an atomic JSON file store with corrupt-file
/// fallback.
abstract class FolderStore {
  Future<List<LocalFolderGrant>> load();
  Future<void> save(List<LocalFolderGrant> folders);
}

/// Volatile store; useful in tests and short-lived sessions.
class MemoryFolderStore implements FolderStore {
  MemoryFolderStore(
      [Iterable<LocalFolderGrant> initial = const <LocalFolderGrant>[]])
      : _folders = List<LocalFolderGrant>.of(initial);

  List<LocalFolderGrant> _folders;

  @override
  Future<List<LocalFolderGrant>> load() async =>
      List<LocalFolderGrant>.of(_folders);

  @override
  Future<void> save(List<LocalFolderGrant> folders) async {
    _folders = List<LocalFolderGrant>.of(folders);
  }
}

/// Atomically persisted JSON folder list.
///
/// A missing, empty or corrupt file is treated as an empty list. Corrupt
/// contents are copied to `<file>.corrupt` before the next save replaces the
/// file so the old grants can still be inspected.
class JsonFileFolderStore implements FolderStore {
  JsonFileFolderStore(this.file);

  final File file;

  @override
  Future<List<LocalFolderGrant>> load() async {
    String? text;
    try {
      if (await file.exists()) text = await file.readAsString();
    } on Object {
      return <LocalFolderGrant>[];
    }
    if (text == null || text.trim().isEmpty) return <LocalFolderGrant>[];
    try {
      final raw = jsonDecode(text);
      final list = raw is Map ? raw['folders'] : raw;
      if (list is! List) throw const FormatException('Expected a folder list');
      final grants = <LocalFolderGrant>[];
      for (final item in list) {
        final grant = LocalFolderGrant.fromJson(item);
        if (grant != null) grants.add(grant);
      }
      return grants;
    } on Object {
      try {
        await File('${file.path}.corrupt').writeAsString(text, flush: true);
      } on Object {
        // Quarantine is best-effort.
      }
      return <LocalFolderGrant>[];
    }
  }

  @override
  Future<void> save(List<LocalFolderGrant> folders) async {
    final encoded = jsonEncode(<String, Object>{
      'version': 1,
      'folders': <Object>[for (final folder in folders) folder.toJson()],
    });
    await AtomicFile.writeString(file.path, encoded);
  }
}
