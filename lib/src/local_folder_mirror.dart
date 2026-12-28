import 'dart:io';

import 'access/folder_access.dart';
import 'access/folder_grant.dart';
import 'access/folder_source.dart';
import 'access/platform_folder_access.dart';
import 'mirror/async_lock.dart';
import 'mirror/mirror_config.dart';
import 'mirror/mirror_engine.dart';
import 'mirror/mirror_reports.dart';
import 'mirror/mirror_state.dart';
import 'store/folder_store.dart';

/// High-level facade combining platform folder authorization, a persistent
/// folder list and one [MirrorEngine] per folder.
///
/// ```dart
/// final mirror = LocalFolderMirror(
///   mirrorRoot: '${appDocs.path}/local_folder_mirror',
///   folderStore: JsonFileFolderStore(File('${appDocs.path}/folders.json')),
/// );
/// final folder = await mirror.pickAndAddFolder();
/// // Later: incremental sync, edit, retry, conflict resolution...
/// ```
class LocalFolderMirror {
  LocalFolderMirror({
    required String mirrorRoot,
    FolderStore? folderStore,
    FolderAccess? access,
    MirrorConfig config = const MirrorConfig(),
    String Function(String folderName)? mirrorDirectoryName,
  })  : _mirrorRoot = _stripTrailingSeparator(mirrorRoot),
        _folderStore = folderStore ?? MemoryFolderStore(),
        _access = access ?? PlatformFolderAccess(),
        _config = config,
        _mirrorDirectoryName = mirrorDirectoryName;

  final String _mirrorRoot;
  final FolderStore _folderStore;
  final FolderAccess _access;
  final MirrorConfig _config;
  final String Function(String folderName)? _mirrorDirectoryName;

  final Map<String, MirrorEngine> _engines = <String, MirrorEngine>{};
  final Map<String, SerialLock> _locks = <String, SerialLock>{};

  static String _stripTrailingSeparator(String path) {
    final sep = Platform.pathSeparator;
    if (path.length > 1 && path.endsWith(sep)) {
      return path.substring(0, path.length - 1);
    }
    return path;
  }

  /// Directory where [folder]'s mirror lives. Mirrors are isolated by folder
  /// name, so folder names are made unique when added.
  ///
  /// By default folder names are sanitized for use as directory names. Hosts
  /// with an existing on-disk mirror layout can pass
  /// [mirrorDirectoryName] to preserve it; the returned value must be a
  /// single path segment, otherwise the default sanitization is used.
  Directory mirrorDirectoryFor(LocalFolderGrant folder) {
    return Directory(
      '$_mirrorRoot${Platform.pathSeparator}${_dirNameFor(folder.name)}',
    );
  }

  /// Lists persisted folder grants.
  Future<List<LocalFolderGrant>> listFolders() => _folderStore.load();

  /// Opens the platform picker, persists the new grant and (by default) runs
  /// an initial sync. Returns `null` if the user cancelled the picker.
  Future<LocalFolderGrant?> pickAndAddFolder({bool syncOnAdd = true}) async {
    final picked = await _access.pickFolder();
    if (picked == null) return null;
    final folders = await _folderStore.load();
    final baseName = _sanitizeName(picked.name);
    final takenNames = folders.map((folder) => folder.name).toSet();
    final takenDirs = folders.map((folder) => _dirNameFor(folder.name)).toSet();
    var name = baseName;
    var suffix = 2;
    while (takenNames.contains(name) || takenDirs.contains(_dirNameFor(name))) {
      name = '$baseName-$suffix';
      suffix++;
    }
    var grant = picked.copyWith(name: name);
    await _folderStore.save(<LocalFolderGrant>[...folders, grant]);
    if (syncOnAdd) {
      await sync(grant);
      final refreshed = (await _folderStore.load())
          .where((folder) => folder.name == name)
          .toList();
      if (refreshed.isNotEmpty) grant = refreshed.first;
    }
    return grant;
  }

  /// Incrementally syncs [folder]'s source into its mirror.
  ///
  /// When [onProgress] is provided it receives [SyncProgress] snapshots at
  /// sensible points during the run. Pass [retryPending] false to skip the
  /// automatic pending write-back retry before scanning.
  Future<SyncReport> sync(
    LocalFolderGrant folder, {
    bool retryPending = true,
    void Function(SyncProgress progress)? onProgress,
  }) {
    return _run(
      folder,
      (source) => _engineFor(folder).sync(
        source,
        retryPending: retryPending,
        onProgress: onProgress,
      ),
    );
  }

  /// Saves an edit to the mirror and attempts to write it back to the source.
  Future<SaveResult> saveEdit(
    LocalFolderGrant folder,
    String relativePath,
    List<int> bytes,
  ) {
    return _run(
      folder,
      (source) => _engineFor(folder).saveEdit(source, relativePath, bytes),
    );
  }

  /// Retries pending write-backs for [folder].
  Future<RetryReport> retryPending(
    LocalFolderGrant folder, {
    bool force = false,
  }) {
    return _run(
      folder,
      (source) => _engineFor(folder).retryPending(source, force: force),
    );
  }

  /// Explicitly resolves a pending conflict for [relativePath].
  Future<ResolveResult> resolveConflict(
    LocalFolderGrant folder,
    String relativePath,
    ConflictResolution resolution,
  ) {
    return _run(
      folder,
      (source) => _engineFor(folder).resolveConflict(
        source,
        relativePath,
        resolution,
      ),
    );
  }

  /// Renames or moves a mirrored file and attempts the source move.
  ///
  /// Pass [rollbackOnSourceFailure] true to write pending edits to the
  /// destination immediately and roll the mirror rename back if the source
  /// operation fails instead of queueing a pending move.
  Future<MoveResult> rename(
    LocalFolderGrant folder,
    String fromRelativePath,
    String toRelativePath, {
    bool rollbackOnSourceFailure = false,
  }) {
    return _run(
      folder,
      (source) => _engineFor(folder).rename(
        source,
        fromRelativePath,
        toRelativePath,
        rollbackOnSourceFailure: rollbackOnSourceFailure,
      ),
    );
  }

  Future<List<PendingEdit>> pendingEdits(LocalFolderGrant folder) =>
      _engineFor(folder).pendingEdits();

  Future<List<PendingEdit>> conflicts(LocalFolderGrant folder) =>
      _engineFor(folder).conflicts();

  Future<int> pendingCount(LocalFolderGrant folder) =>
      _engineFor(folder).pendingCount();

  Future<MirrorManifest> manifest(LocalFolderGrant folder) =>
      _engineFor(folder).readManifest();

  /// Pending entries across all persisted folders.
  Future<List<(LocalFolderGrant, PendingEdit)>> allPending() async {
    final out = <(LocalFolderGrant, PendingEdit)>[];
    for (final folder in await _folderStore.load()) {
      for (final edit in await _engineFor(folder).pendingEdits()) {
        out.add((folder, edit));
      }
    }
    return out;
  }

  /// Releases the platform authorization, deletes the mirror directory and
  /// removes the folder from the store. The source folder is never modified.
  Future<void> removeFolder(LocalFolderGrant folder) async {
    final key = mirrorDirectoryFor(folder).path;
    final lock = _locks.putIfAbsent(key, SerialLock.new);
    await lock.synchronized(() async {
      try {
        await _access.release(folder);
      } on Object {
        // Authorization may already be gone; removal still proceeds.
      }
      final dir = Directory(key);
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } on Object {
        // Mirror cleanup failure should not prevent removing the store entry.
      }
      _engines.remove(key);
      final folders = await _folderStore.load();
      await _folderStore.save(
        folders
            .where(
              (entry) => entry.uri != folder.uri && entry.name != folder.name,
            )
            .toList(),
      );
    });
  }

  MirrorEngine _engineFor(LocalFolderGrant folder) {
    final dir = mirrorDirectoryFor(folder);
    return _engines.putIfAbsent(
      dir.path,
      () => MirrorEngine(mirrorDirectory: dir, config: _config),
    );
  }

  Future<T> _run<T>(
    LocalFolderGrant folder,
    Future<T> Function(FolderSource? source) body,
  ) {
    final key = mirrorDirectoryFor(folder).path;
    final lock = _locks.putIfAbsent(key, SerialLock.new);
    return lock.synchronized(() async {
      FolderSession? session;
      try {
        session = await _access.open(folder);
      } on Object {
        session = null;
      }
      if (session != null) {
        await _persistRenewedGrant(folder, session.grant);
      }
      try {
        return await body(session?.source);
      } finally {
        if (session != null) {
          try {
            await session.close();
          } on Object {
            // Closing a scope must never mask the operation result.
          }
        }
      }
    });
  }

  Future<void> _persistRenewedGrant(
    LocalFolderGrant original,
    LocalFolderGrant renewed,
  ) async {
    final stable = renewed.copyWith(name: original.name);
    if (stable == original) return;
    try {
      final folders = await _folderStore.load();
      final index = folders.indexWhere(
        (folder) => folder.uri == original.uri || folder.name == original.name,
      );
      if (index < 0) return;
      folders[index] = stable;
      await _folderStore.save(folders);
    } on Object {
      // Persisting a renewed bookmark is best-effort; the in-memory grant
      // still carries it for this operation.
    }
  }

  static String _sanitizeName(String input) {
    var name = input.replaceAll(RegExp(r'[/\\\x00-\x1F:*?"<>|]'), '_').trim();
    while (name.endsWith('.') || name.endsWith(' ')) {
      name = name.substring(0, name.length - 1);
    }
    if (name.isEmpty || name == '.' || name == '..') return 'folder';
    if (name.length > 100) name = name.substring(0, 100);
    return name;
  }

  String _dirNameFor(String folderName) {
    final custom = _mirrorDirectoryName?.call(folderName);
    if (custom != null &&
        custom.isNotEmpty &&
        custom != '.' &&
        custom != '..' &&
        !custom.contains('/') &&
        !custom.contains('\\') &&
        !custom.contains('\x00')) {
      return custom;
    }
    return _sanitizeName(folderName);
  }
}
