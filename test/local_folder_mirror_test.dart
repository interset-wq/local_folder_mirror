import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

void main() {
  late Directory temp;
  late Directory docs;
  late Directory srcOne;
  late Directory srcTwo;
  late JsonFileFolderStore store;
  late FakeFolderAccess access;

  LocalFolderMirror createMirror({String rootName = 'mirrors'}) {
    return LocalFolderMirror(
      mirrorRoot: '${docs.path}/$rootName',
      folderStore: store,
      access: access,
    );
  }

  setUp(() {
    temp = createTempDir('facade');
    docs = Directory('${temp.path}/docs')..createSync();
    srcOne = Directory('${temp.path}/notes-one')..createSync();
    srcTwo = Directory('${temp.path}/notes-two')..createSync();
    store = JsonFileFolderStore(File('${docs.path}/folders.json'));
    access = FakeFolderAccess();
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('pickAndAddFolder persists grant, syncs and isolates duplicate names',
      () async {
    writeTextFile('${srcOne.path}/a.md', 'one');
    writeTextFile('${srcTwo.path}/b.md', 'two');
    final mirror = createMirror();

    access.nextPick = LocalFolderGrant(uri: srcOne.path, name: 'Notes');
    final first = await mirror.pickAndAddFolder();
    expect(first, isNotNull);
    expect(first!.name, 'Notes');
    expect((await mirror.listFolders()).length, 1);
    final firstDir = mirror.mirrorDirectoryFor(first);
    expect(readTextFile('${firstDir.path}/a.md'), 'one');
    expect(File('${docs.path}/folders.json').existsSync(), isTrue);
    expect(access.opened.length, 1);
    expect(access.closeCalls, 1);

    access.nextPick = LocalFolderGrant(uri: srcTwo.path, name: 'Notes');
    final second = await mirror.pickAndAddFolder();
    expect(second, isNotNull);
    expect(second!.name, 'Notes-2');
    final secondDir = mirror.mirrorDirectoryFor(second);
    expect(secondDir.path, isNot(firstDir.path));
    expect(readTextFile('${secondDir.path}/b.md'), 'two');
    expect(readTextFile('${firstDir.path}/a.md'), 'one');
    final folders =
        await JsonFileFolderStore(File('${docs.path}/folders.json')).load();
    expect(folders.map((f) => f.name).toList(), <String>['Notes', 'Notes-2']);

    // Reloading with a fresh facade lists the same persisted grants.
    final reloaded = createMirror();
    expect((await reloaded.listFolders()).length, 2);
  });

  test('pickAndAddFolder returns null on cancel', () async {
    final mirror = createMirror();
    access.nextPick = null;
    expect(await mirror.pickAndAddFolder(), isNull);
    expect(await mirror.listFolders(), isEmpty);
  });

  test('facade save, rename, retry and conflict resolution close sessions',
      () async {
    writeTextFile('${srcOne.path}/a.md', 'base');
    final mirror = createMirror();
    access.nextPick = LocalFolderGrant(uri: srcOne.path, name: 'Notes');
    final folder = (await mirror.pickAndAddFolder())!;
    final dir = mirror.mirrorDirectoryFor(folder);
    final beforeOps = access.closeCalls;

    final saved = await mirror.saveEdit(folder, 'a.md', utf8.encode('EDIT'));
    expect(saved.ok, isTrue);
    expect(readTextFile('${srcOne.path}/a.md'), 'EDIT');
    expect(readTextFile('${dir.path}/a.md'), 'EDIT');
    expect(access.closeCalls, beforeOps + 1);

    final moved = await mirror.rename(folder, 'a.md', 'b.md');
    expect(moved.ok, isTrue);
    expect(readTextFile('${srcOne.path}/b.md'), 'EDIT');
    expect(access.closeCalls, beforeOps + 2);

    access.openFails = true;
    final offlineSave =
        await mirror.saveEdit(folder, 'b.md', utf8.encode('PENDING'));
    expect(offlineSave.mirrorOk, isTrue);
    expect(offlineSave.pending, isTrue);
    expect(offlineSave.error, 'source_unavailable');
    expect(await mirror.pendingCount(folder), 1);
    expect(await mirror.conflicts(folder), isEmpty);
    expect(readTextFile('${dir.path}/b.md'), 'PENDING');
    expect(readTextFile('${srcOne.path}/b.md'), 'EDIT');
    final allPending = await mirror.allPending();
    expect(allPending.single.$1.name, 'Notes');
    expect(allPending.single.$2.relativePath, 'b.md');

    final offlineSync = await mirror.sync(folder);
    expect(offlineSync.sourceAvailable, isFalse);
    final offlineRetry = await mirror.retryPending(folder);
    expect(offlineRetry.sourceAvailable, isFalse);
    final offlineResolve = await mirror.resolveConflict(
      folder,
      'b.md',
      ConflictResolution.keepMirror,
    );
    expect(offlineResolve.ok, isFalse);
    expect(offlineResolve.error, 'source_unavailable');
    // Offline ops did not call the fake access close (no session opened).
    expect(access.closeCalls, beforeOps + 2);

    writeTextFile('${srcOne.path}/b.md', 'THEIRS');
    access.openFails = false;
    final sync = await mirror.sync(folder);
    expect(sync.sourceAvailable, isTrue);
    expect(sync.retryFailed, 1);
    expect((await mirror.conflicts(folder)).single.relativePath, 'b.md');
    expect(readTextFile('${dir.path}/b.md'), 'PENDING');
    expect(readTextFile('${srcOne.path}/b.md'), 'THEIRS');

    final resolved = await mirror.resolveConflict(
      folder,
      'b.md',
      ConflictResolution.keepMirror,
    );
    expect(resolved.ok, isTrue);
    expect(readTextFile('${srcOne.path}/b.md'), 'PENDING');
    expect(await mirror.pendingCount(folder), 0);
    expect(access.closeCalls, beforeOps + 4);
  });

  test('renewed bookmark and moved iOS path are persisted on open', () async {
    writeTextFile('${srcOne.path}/a.md', 'v1');
    final mirror = createMirror();
    const original = LocalFolderGrant(
      uri: '/old/path/Notes',
      name: 'Notes',
      bookmark: 'old-bookmark',
    );
    access.nextPick = original;
    final folder = (await mirror.pickAndAddFolder(syncOnAdd: false))!;
    expect(folder.bookmark, 'old-bookmark');

    // Simulate iOS resolving a moved folder and renewing a stale bookmark.
    access.onOpen = (grant) => grant.copyWith(
          uri: srcOne.path,
          bookmark: 'renewed-bookmark',
        );
    final report = await mirror.sync(folder);
    expect(report.sourceAvailable, isTrue);
    expect(report.copied, 1);
    final stored = (await mirror.listFolders()).single;
    expect(stored.uri, srcOne.path);
    expect(stored.bookmark, 'renewed-bookmark');
    expect(stored.name, 'Notes');
    expect(
        readTextFile('${mirror.mirrorDirectoryFor(folder).path}/a.md'), 'v1');
  });

  test('removeFolder releases grant, deletes mirror and keeps source intact',
      () async {
    writeTextFile('${srcOne.path}/a.md', 'one');
    writeTextFile('${srcTwo.path}/b.md', 'two');
    final mirror = createMirror();
    access.nextPick = LocalFolderGrant(uri: srcOne.path, name: 'Notes');
    final first = (await mirror.pickAndAddFolder())!;
    access.nextPick = LocalFolderGrant(uri: srcTwo.path, name: 'Other');
    final second = (await mirror.pickAndAddFolder())!;
    final firstDir = mirror.mirrorDirectoryFor(first);
    final secondDir = mirror.mirrorDirectoryFor(second);

    access.openFails = true;
    await mirror.saveEdit(first, 'pending.md', utf8.encode('pending'));
    access.openFails = false;

    await mirror.removeFolder(first);
    expect(access.released.single.uri, srcOne.path);
    expect(firstDir.existsSync(), isFalse);
    expect(secondDir.existsSync(), isTrue);
    expect(await mirror.listFolders(), <LocalFolderGrant>[second]);
    expect(await mirror.allPending(), isEmpty);
    // Source folder and its files are untouched.
    expect(readTextFile('${srcOne.path}/a.md'), 'one');
    expect(readTextFile('${srcTwo.path}/b.md'), 'two');
    final stored = await store.load();
    expect(stored.single.name, 'Other');
  });

  test('removeFolder still succeeds if release and store have stale path',
      () async {
    writeTextFile('${srcOne.path}/a.md', 'one');
    final mirror = createMirror();
    access.nextPick = LocalFolderGrant(uri: srcOne.path, name: 'Notes');
    final folder = (await mirror.pickAndAddFolder())!;
    // Move the stored grant's uri as if iOS had persisted a resolved path.
    final updated = folder.copyWith(uri: '${srcOne.path}-moved');
    await store.save(<LocalFolderGrant>[updated]);

    await mirror.removeFolder(folder);
    expect(await mirror.listFolders(), isEmpty);
    expect(mirror.mirrorDirectoryFor(folder).existsSync(), isFalse);
    expect(
      access.released.any((grant) => grant.name == 'Notes'),
      isTrue,
    );
  });

  test('corrupt folder store falls back to empty before adding folder',
      () async {
    writeTextFile('${srcOne.path}/a.md', 'one');
    File('${docs.path}/folders.json').writeAsStringSync('{corrupt');
    final mirror = createMirror();
    expect(await mirror.listFolders(), isEmpty);
    access.nextPick = LocalFolderGrant(uri: srcOne.path, name: 'Notes');
    final folder = await mirror.pickAndAddFolder();
    expect(folder, isNotNull);
    expect((await mirror.listFolders()).length, 1);
    expect(
      File('${docs.path}/folders.json.corrupt').readAsStringSync(),
      '{corrupt',
    );
  });

  test('default constructor uses memory store and platform access lazily',
      () async {
    final mirror = LocalFolderMirror(mirrorRoot: '${docs.path}/mem');
    // No platform calls are made by listFolders, so this works in tests.
    expect(await mirror.listFolders(), isEmpty);
  });

  test('mirrorDirectoryName preserves a host-specific flat layout', () async {
    writeTextFile('${srcOne.path}/a.md', 'one');
    final mirror = LocalFolderMirror(
      mirrorRoot: '${docs.path}/existing-root',
      folderStore: store,
      access: access,
      mirrorDirectoryName: (name) => name,
    );
    access.nextPick = LocalFolderGrant(uri: srcOne.path, name: 'My Notes');
    final folder = (await mirror.pickAndAddFolder())!;
    expect(
      mirror.mirrorDirectoryFor(folder).path,
      '${docs.path}/existing-root/My Notes',
    );
    expect(
      readTextFile('${docs.path}/existing-root/My Notes/a.md'),
      'one',
    );

    // Unsafe custom directory names fall back to default sanitization.
    final unsafe = LocalFolderMirror(
      mirrorRoot: '${docs.path}/existing-root',
      folderStore: store,
      access: access,
      mirrorDirectoryName: (_) => '../escape',
    );
    expect(
      unsafe.mirrorDirectoryFor(folder).path,
      '${docs.path}/existing-root/My Notes',
    );
  });
}
