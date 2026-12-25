part of 'mirror_engine.dart';

class _EngineState {
  _EngineState({
    required this.manifest,
    required this.pending,
    required this.manifestCorrupt,
    required this.pendingCorrupt,
  });

  final MirrorManifest manifest;
  final PendingEdits pending;
  final bool manifestCorrupt;
  final bool pendingCorrupt;
}

enum _OutcomeKind { succeeded, failed, conflict }

class _RetryOutcome {
  const _RetryOutcome._(this.kind, [this.error]);

  const _RetryOutcome.succeeded() : this._(_OutcomeKind.succeeded);

  const _RetryOutcome.conflict() : this._(_OutcomeKind.conflict);

  const _RetryOutcome.failed(String error) : this._(_OutcomeKind.failed, error);

  final _OutcomeKind kind;
  final String? error;
}

Future<void> _ensureRoot(MirrorEngine engine) async {
  final type = FileSystemEntity.typeSync(engine._root.path, followLinks: false);
  if (type == FileSystemEntityType.link) {
    throw UnsafePathException(
        'Mirror root is a symbolic link: ${engine._root.path}');
  }
  if (type == FileSystemEntityType.notFound) {
    await engine._root.create(recursive: true);
  } else if (type != FileSystemEntityType.directory) {
    throw const InvalidPathException('Mirror root is not a directory');
  }
}

Future<_EngineState> _loadState(MirrorEngine engine) async {
  final load = await engine._store.load();
  return _EngineState(
    manifest: load.manifest,
    pending: load.pending,
    manifestCorrupt: load.manifestCorrupt,
    pendingCorrupt: load.pendingCorrupt,
  );
}

Future<void> _saveState(MirrorEngine engine, _EngineState state) =>
    engine._store.save(state.manifest, state.pending);

Future<void> _writeMirrorBytes(
  MirrorEngine engine,
  String rel,
  List<int> bytes,
) async {
  final path = SafePath.resolveWithin(engine._root.path, rel);
  SafePath.ensureParentWithin(engine._root.path, rel);
  await AtomicFile.writeBytes(path, bytes);
}

Future<void> _deleteMirrorFile(MirrorEngine engine, String rel) async {
  final path = SafePath.resolveWithin(engine._root.path, rel);
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.file) {
    await File(path).delete();
  }
}

bool _mirrorFileExists(MirrorEngine engine, String rel) {
  try {
    final path = SafePath.resolveWithin(engine._root.path, rel);
    return FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.file;
  } on Object {
    return false;
  }
}

Future<MirrorStamp?> _safeStamp(FolderSource source, String rel) async {
  try {
    return await source.stamp(rel);
  } on Object {
    return null;
  }
}

Future<bool> _safeWriteBytes(
  FolderSource source,
  String rel,
  List<int> bytes, {
  bool overwrite = true,
}) async {
  try {
    return await source.writeBytes(rel, bytes, overwrite: overwrite);
  } on Object {
    return false;
  }
}

Future<bool> _safeDelete(FolderSource source, String rel) async {
  try {
    return await source.delete(rel);
  } on Object {
    return false;
  }
}

Future<bool> _safeRename(FolderSource source, String from, String to) async {
  try {
    return await source.rename(from, to);
  } on Object {
    return false;
  }
}

Future<bool?> _bytesEqual(
  FolderSource source,
  String rel,
  List<int> expected,
) async {
  try {
    final bytes = await source.readBytes(rel);
    if (bytes.length != expected.length) return false;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != expected[i]) return false;
    }
    return true;
  } on Object {
    return null;
  }
}
