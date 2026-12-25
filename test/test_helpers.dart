import 'dart:io';
import 'dart:typed_data';

import 'package:local_folder_mirror/local_folder_mirror.dart';

/// Creates a temporary directory under the project's git-ignored `temp/`.
Directory createTempDir(String label) {
  final base = Directory('temp/test_tmp');
  if (!base.existsSync()) base.createSync(recursive: true);
  return base.createTempSync('${label}_');
}

int _mtimeCounter = 0;

/// Returns a deterministic, strictly increasing mtime in milliseconds so
/// tests never depend on filesystem timestamp granularity.
int nextMtimeMs() {
  _mtimeCounter++;
  return 1700000000000 + _mtimeCounter * 1000;
}

/// Writes [content] to [path] and assigns a deterministic mtime.
void writeTextFile(String path, String content, {int? mtimeMs}) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content, flush: true);
  file.setLastModifiedSync(
    DateTime.fromMillisecondsSinceEpoch(mtimeMs ?? nextMtimeMs()),
  );
}

void writeBytesFile(String path, List<int> bytes, {int? mtimeMs}) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  file.setLastModifiedSync(
    DateTime.fromMillisecondsSinceEpoch(mtimeMs ?? nextMtimeMs()),
  );
}

String readTextFile(String path) => File(path).readAsStringSync();

bool exists(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

/// Wrapper around [PathFolderSource] with injectable failures and counters.
class FlakyFolderSource implements FolderSource {
  FlakyFolderSource(String root)
      : _delegate = PathFolderSource(root),
        root = root;

  final String root;
  final PathFolderSource _delegate;

  bool failWrites = false;
  bool failRenames = false;
  bool failLists = false;
  bool failDeletes = false;
  bool failReads = false;
  int listCalls = 0;
  int readCalls = 0;
  int writeCalls = 0;
  int renameCalls = 0;
  int deleteCalls = 0;

  @override
  Future<List<SourceFile>> list() {
    listCalls++;
    if (failLists) {
      throw const SourceUnavailableException('simulated list failure');
    }
    return _delegate.list();
  }

  @override
  Future<MirrorStamp?> stamp(String relativePath) =>
      _delegate.stamp(relativePath);

  @override
  Future<Uint8List> readBytes(String relativePath) {
    readCalls++;
    if (failReads) {
      throw const SourceUnavailableException('simulated read failure');
    }
    return _delegate.readBytes(relativePath);
  }

  @override
  Future<bool> writeBytes(
    String relativePath,
    List<int> bytes, {
    bool overwrite = true,
  }) {
    writeCalls++;
    if (failWrites) return Future<bool>.value(false);
    return _delegate.writeBytes(relativePath, bytes, overwrite: overwrite);
  }

  @override
  Future<bool> rename(String fromRelativePath, String toRelativePath) {
    renameCalls++;
    if (failRenames) return Future<bool>.value(false);
    return _delegate.rename(fromRelativePath, toRelativePath);
  }

  @override
  Future<bool> delete(String relativePath) {
    deleteCalls++;
    if (failDeletes) return Future<bool>.value(false);
    return _delegate.delete(relativePath);
  }
}

class FakeFolderAccess implements FolderAccess {
  FakeFolderAccess({
    FolderSource Function(LocalFolderGrant grant)? sourceFactory,
    this.nextPick,
    this.openFails = false,
    this.onOpen,
  }) : _sourceFactory =
            sourceFactory ?? ((grant) => PathFolderSource(grant.uri));

  final FolderSource Function(LocalFolderGrant grant) _sourceFactory;

  LocalFolderGrant? nextPick;
  bool openFails;
  LocalFolderGrant Function(LocalFolderGrant grant)? onOpen;
  final List<LocalFolderGrant> opened = <LocalFolderGrant>[];
  final List<LocalFolderGrant> released = <LocalFolderGrant>[];
  int closeCalls = 0;

  @override
  Future<LocalFolderGrant?> pickFolder() async => nextPick;

  @override
  Future<FolderSession?> open(LocalFolderGrant folder) async {
    opened.add(folder);
    if (openFails) return null;
    final granted = onOpen?.call(folder) ?? folder;
    return FolderSession(
      grant: granted,
      source: _sourceFactory(granted),
      onClose: () async {
        closeCalls++;
      },
    );
  }

  @override
  Future<void> release(LocalFolderGrant folder) async {
    released.add(folder);
  }
}
