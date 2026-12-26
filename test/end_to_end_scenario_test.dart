import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

/// End-to-end scenario using the facade, a real temporary source tree and a
/// flaky source wrapper: offline edit, stale sync, conflict, resolve, rename.
void main() {
  late Directory temp;
  late Directory sourceDir;
  late FlakyFolderSource flaky;
  late FakeFolderAccess access;
  late LocalFolderMirror mirror;
  late LocalFolderGrant folder;

  setUp(() async {
    temp = createTempDir('end_to_end_scenario');
    sourceDir = Directory('${temp.path}/vault')..createSync();
    writeTextFile('${sourceDir.path}/notes/a.md', 'original');
    writeTextFile('${sourceDir.path}/other.md', 'other');
    flaky = FlakyFolderSource(sourceDir.path);
    access = FakeFolderAccess(
      sourceFactory: (_) => flaky,
      nextPick: LocalFolderGrant(uri: sourceDir.path, name: 'vault'),
    );
    mirror = LocalFolderMirror(
      mirrorRoot: '${temp.path}/mirrors',
      folderStore: JsonFileFolderStore(File('${temp.path}/folders.json')),
      access: access,
    );
    folder = (await mirror.pickAndAddFolder())!;
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('offline edit survives stale sync, conflicts, resolves and renames',
      () async {
    final mirrorDir = mirror.mirrorDirectoryFor(folder);
    expect(readTextFile('${mirrorDir.path}/notes/a.md'), 'original');

    // Source becomes unwritable: edit lands in the mirror and pending queue.
    flaky.failWrites = true;
    final saved = await mirror.saveEdit(
      folder,
      'notes/a.md',
      utf8.encode('offline edit'),
    );
    expect(saved.pending, isTrue);
    expect(saved.sourceOk, isFalse);
    expect(readTextFile('${sourceDir.path}/notes/a.md'), 'original');
    expect(readTextFile('${mirrorDir.path}/notes/a.md'), 'offline edit');

    // A stale sync must never replace the pending mirror edit.
    final staleSync = await mirror.sync(folder);
    expect(staleSync.copied, 0);
    expect(staleSync.retryFailed, 1);
    expect(readTextFile('${mirrorDir.path}/notes/a.md'), 'offline edit');
    expect(readTextFile('${sourceDir.path}/notes/a.md'), 'original');

    // Another device edits the same source file before write-back succeeds.
    writeTextFile('${sourceDir.path}/notes/a.md', 'external update');
    final conflictSync = await mirror.sync(folder);
    expect(conflictSync.conflicts, 1);
    expect((await mirror.conflicts(folder)).single.relativePath, 'notes/a.md');
    expect(readTextFile('${mirrorDir.path}/notes/a.md'), 'offline edit');
    expect(readTextFile('${sourceDir.path}/notes/a.md'), 'external update');

    // User explicitly keeps the mirrored edit.
    flaky.failWrites = false;
    final resolved = await mirror.resolveConflict(
      folder,
      'notes/a.md',
      ConflictResolution.keepMirror,
    );
    expect(resolved.ok, isTrue);
    expect(readTextFile('${sourceDir.path}/notes/a.md'), 'offline edit');
    expect(await mirror.pendingCount(folder), 0);

    // Rename while the source refuses renames: pending move, then retry.
    flaky.failRenames = true;
    final moved =
        await mirror.rename(folder, 'notes/a.md', 'archive/renamed.md');
    expect(moved.pending, isTrue);
    expect(
        readTextFile('${mirrorDir.path}/archive/renamed.md'), 'offline edit');
    expect(exists('${mirrorDir.path}/notes/a.md'), isFalse);
    final pendingMove = (await mirror.pendingEdits(folder)).single;
    expect(pendingMove.moveFrom, 'notes/a.md');

    flaky.failRenames = false;
    final retried = await mirror.retryPending(folder);
    expect(retried.succeeded, 1);
    expect(exists('${sourceDir.path}/notes/a.md'), isFalse);
    expect(
        readTextFile('${sourceDir.path}/archive/renamed.md'), 'offline edit');
    expect(await mirror.allPending(), isEmpty);

    // Removing the app folder releases the grant and deletes only the mirror.
    await mirror.removeFolder(folder);
    expect(access.released.single.name, 'vault');
    expect(mirrorDir.existsSync(), isFalse);
    expect(
        readTextFile('${sourceDir.path}/archive/renamed.md'), 'offline edit');
    expect(readTextFile('${sourceDir.path}/other.md'), 'other');
    expect(await mirror.listFolders(), isEmpty);
  });
}
