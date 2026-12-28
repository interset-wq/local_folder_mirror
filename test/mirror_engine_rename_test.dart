import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

void main() {
  late Directory temp;
  late Directory srcDir;
  late Directory mirrorDir;
  late FlakyFolderSource source;
  late MirrorEngine engine;

  setUp(() {
    temp = createTempDir('rename');
    srcDir = Directory('${temp.path}/src')..createSync();
    mirrorDir = Directory('${temp.path}/mirror');
    source = FlakyFolderSource(srcDir.path);
    engine = MirrorEngine(mirrorDirectory: mirrorDir);
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('rename moves mirror and source immediately when possible', () async {
    writeTextFile('${srcDir.path}/dir/a.md', 'A');
    await engine.sync(source);

    final result = await engine.rename(source, 'dir/a.md', 'dir/b.md');
    expect(result.ok, isTrue);
    expect(result.mirrorOk, isTrue);
    expect(result.sourceOk, isTrue);
    expect(result.pending, isFalse);
    expect(exists('${mirrorDir.path}/dir/a.md'), isFalse);
    expect(readTextFile('${mirrorDir.path}/dir/b.md'), 'A');
    expect(exists('${srcDir.path}/dir/a.md'), isFalse);
    expect(readTextFile('${srcDir.path}/dir/b.md'), 'A');
    expect(await engine.pendingCount(), 0);
    expect((await engine.readManifest()).files.keys.toList(),
        <String>['dir/b.md']);

    // Move across directories creates the destination parent.
    final moved = await engine.rename(source, 'dir/b.md', 'other/c.md');
    expect(moved.ok, isTrue);
    expect(readTextFile('${mirrorDir.path}/other/c.md'), 'A');
    expect(readTextFile('${srcDir.path}/other/c.md'), 'A');
    final report = await engine.sync(source);
    expect(report.copied, 0);
    expect(report.unchanged, 1);
    expect(report.pruned, 0);
  });

  test('failed source rename queues pending move and retry completes it',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'A');
    await engine.sync(source);
    final oldStamp = (await engine.readManifest()).stampOf('a.md');
    source.failRenames = true;

    final result = await engine.rename(source, 'a.md', 'b.md');
    expect(result.mirrorOk, isTrue);
    expect(result.sourceOk, isFalse);
    expect(result.pending, isTrue);
    expect(result.error, 'source_rename_failed');
    expect(exists('${mirrorDir.path}/a.md'), isFalse);
    expect(readTextFile('${mirrorDir.path}/b.md'), 'A');
    expect(readTextFile('${srcDir.path}/a.md'), 'A');
    expect(exists('${srcDir.path}/b.md'), isFalse);
    final pending = (await engine.pendingEdits()).single;
    expect(pending.relativePath, 'b.md');
    expect(pending.moveFrom, 'a.md');
    expect(pending.base, oldStamp);

    // Sync while destination writes fail must keep the pending move and mirror.
    source.failWrites = true;
    final failedSync = await engine.sync(source);
    expect(failedSync.retryFailed, 1);
    expect(readTextFile('${mirrorDir.path}/b.md'), 'A');
    expect(exists('${mirrorDir.path}/a.md'), isFalse);

    source.failRenames = false;
    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(retried.failed, 0);
    expect(await engine.pendingCount(), 0);
    expect(exists('${srcDir.path}/a.md'), isFalse);
    expect(readTextFile('${srcDir.path}/b.md'), 'A');
    expect(readTextFile('${mirrorDir.path}/b.md'), 'A');
    expect((await engine.readManifest()).files.keys.toList(), <String>['b.md']);

    final report = await engine.sync(source);
    expect(report.copied, 0);
    expect(report.unchanged, 1);
  });

  test('rename while source offline queues a pending move for later', () async {
    writeTextFile('${srcDir.path}/a.md', 'A');
    await engine.sync(source);

    final result = await engine.rename(null, 'a.md', 'moved/b.md');
    expect(result.mirrorOk, isTrue);
    expect(result.sourceOk, isFalse);
    expect(result.pending, isTrue);
    expect(result.error, 'source_unavailable');
    expect(readTextFile('${mirrorDir.path}/moved/b.md'), 'A');
    expect(exists('${mirrorDir.path}/a.md'), isFalse);
    expect(readTextFile('${srcDir.path}/a.md'), 'A');
    final pending = (await engine.pendingEdits()).single;
    expect(pending.moveFrom, 'a.md');
    expect(pending.relativePath, 'moved/b.md');

    // Sync with an offline source is a no-op and preserves the move.
    final offlineSync = await engine.sync(null);
    expect(offlineSync.sourceAvailable, isFalse);
    expect(await engine.pendingCount(), 1);

    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(exists('${srcDir.path}/a.md'), isFalse);
    expect(readTextFile('${srcDir.path}/moved/b.md'), 'A');
    expect(await engine.pendingCount(), 0);
  });

  test('renaming a file with a pending edit carries the edit and base',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'v1');
    await engine.sync(source);
    final base = (await engine.readManifest()).stampOf('a.md');
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('EDITED'));
    expect((await engine.pendingEdits()).single.relativePath, 'a.md');

    final moved = await engine.rename(source, 'a.md', 'b.md');
    expect(moved.mirrorOk, isTrue);
    expect(moved.sourceOk, isFalse);
    expect(moved.pending, isTrue);
    expect(moved.error, isNull);
    expect(readTextFile('${mirrorDir.path}/b.md'), 'EDITED');
    expect(exists('${mirrorDir.path}/a.md'), isFalse);
    final pending = (await engine.pendingEdits()).single;
    expect(pending.relativePath, 'b.md');
    expect(pending.moveFrom, 'a.md');
    expect(pending.base, base);
    expect(await engine.pendingCount(), 1);
    expect(readTextFile('${srcDir.path}/a.md'), 'v1');
    expect(exists('${srcDir.path}/b.md'), isFalse);

    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(await engine.pendingCount(), 0);
    expect(exists('${srcDir.path}/a.md'), isFalse);
    expect(readTextFile('${srcDir.path}/b.md'), 'EDITED');
    expect(readTextFile('${mirrorDir.path}/b.md'), 'EDITED');
  });

  test('renaming a pending new file keeps a plain pending write at new path',
      () async {
    source.failWrites = true;
    await engine.saveEdit(source, 'new.md', utf8.encode('NEW'));
    expect((await engine.pendingEdits()).single.moveFrom, isNull);

    final moved = await engine.rename(source, 'new.md', 'renamed.md');
    expect(moved.mirrorOk, isTrue);
    expect(moved.pending, isTrue);
    expect(readTextFile('${mirrorDir.path}/renamed.md'), 'NEW');
    expect(exists('${mirrorDir.path}/new.md'), isFalse);
    final pending = (await engine.pendingEdits()).single;
    expect(pending.relativePath, 'renamed.md');
    expect(pending.moveFrom, isNull);
    expect(pending.base, isNull);

    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(readTextFile('${srcDir.path}/renamed.md'), 'NEW');
    expect(exists('${srcDir.path}/new.md'), isFalse);
  });

  test('pending move detects destination collision and resolves explicitly',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'A');
    await engine.sync(source);
    source.failRenames = true;
    await engine.rename(source, 'a.md', 'b.md');
    writeTextFile('${srcDir.path}/b.md', 'EXISTING');

    source.failRenames = false;
    final conflicted = await engine.retryPending(source);
    expect(conflicted.conflicts, 1);
    expect(conflicted.failed, 1);
    expect(readTextFile('${srcDir.path}/a.md'), 'A');
    expect(readTextFile('${srcDir.path}/b.md'), 'EXISTING');
    expect(readTextFile('${mirrorDir.path}/b.md'), 'A');
    expect((await engine.pendingEdits()).single.conflict, isTrue);

    final resolved = await engine.resolveConflict(
      source,
      'b.md',
      ConflictResolution.keepMirror,
    );
    expect(resolved.ok, isTrue);
    expect(exists('${srcDir.path}/a.md'), isFalse);
    expect(readTextFile('${srcDir.path}/b.md'), 'A');
    expect(readTextFile('${mirrorDir.path}/b.md'), 'A');
    expect(await engine.pendingCount(), 0);
  });

  test('keepSource on a conflicted pending move restores old mirror path',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'A');
    await engine.sync(source);
    source.failRenames = true;
    await engine.rename(source, 'a.md', 'b.md');
    writeTextFile('${srcDir.path}/b.md', 'EXISTING');
    source.failRenames = false;
    await engine.retryPending(source);
    expect((await engine.pendingEdits()).single.conflict, isTrue);

    final resolved = await engine.resolveConflict(
      source,
      'b.md',
      ConflictResolution.keepSource,
    );
    expect(resolved.ok, isTrue);
    expect(readTextFile('${srcDir.path}/a.md'), 'A');
    expect(readTextFile('${srcDir.path}/b.md'), 'EXISTING');
    expect(exists('${mirrorDir.path}/b.md'), isFalse);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'A');
    expect(await engine.pendingCount(), 0);
  });

  test('pending move restores content when old source file was deleted',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'A');
    await engine.sync(source);
    source.failRenames = true;
    await engine.rename(source, 'a.md', 'b.md');
    File('${srcDir.path}/a.md').deleteSync();

    source.failRenames = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(retried.conflicts, 0);
    expect(readTextFile('${srcDir.path}/b.md'), 'A');
    expect(exists('${srcDir.path}/a.md'), isFalse);
    expect(readTextFile('${mirrorDir.path}/b.md'), 'A');
    expect(await engine.pendingCount(), 0);
  });

  test(
      'rename rejects missing source, existing target, reserved and traversal paths',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'A');
    writeTextFile('${srcDir.path}/b.md', 'B');
    await engine.sync(source);

    expect(
        (await engine.rename(source, 'missing.md', 'c.md')).error, 'not_found');
    expect(
        (await engine.rename(source, 'a.md', 'b.md')).error, 'target_exists');
    expect(readTextFile('${mirrorDir.path}/a.md'), 'A');
    expect(readTextFile('${mirrorDir.path}/b.md'), 'B');
    expect(readTextFile('${srcDir.path}/a.md'), 'A');
    expect(readTextFile('${srcDir.path}/b.md'), 'B');
    expect(
      (await engine.rename(source, '../a.md', 'c.md')).error,
      'invalid_path',
    );
    expect(
      (await engine.rename(source, 'a.md', MirrorConfig.defaultPendingFileName))
          .error,
      'invalid_path',
    );
    expect(
      (await engine.rename(source, 'a.md', 'a.md')).ok,
      isTrue,
    );
  });

  group('strict rename rollback', () {
    test('failed source rename rolls the mirror rename back', () async {
      writeTextFile('${srcDir.path}/a.md', 'A');
      await engine.sync(source);
      source.failRenames = true;

      final result = await engine.rename(
        source,
        'a.md',
        'b.md',
        rollbackOnSourceFailure: true,
      );
      expect(result.mirrorOk, isFalse);
      expect(result.sourceOk, isFalse);
      expect(result.pending, isFalse);
      expect(result.error, 'source_rename_failed');
      expect(readTextFile('${mirrorDir.path}/a.md'), 'A');
      expect(exists('${mirrorDir.path}/b.md'), isFalse);
      expect(readTextFile('${srcDir.path}/a.md'), 'A');
      expect(exists('${srcDir.path}/b.md'), isFalse);
      expect(await engine.pendingEdits(), isEmpty);
      expect((await engine.readManifest()).stampOf('a.md'), isNotNull);
      expect((await engine.readManifest()).stampOf('b.md'), isNull);
    });

    test('missing source file rolls the mirror rename back', () async {
      writeTextFile('${mirrorDir.path}/orphan.md', 'mirror only');
      final result = await engine.rename(
        source,
        'orphan.md',
        'renamed.md',
        rollbackOnSourceFailure: true,
      );
      expect(result.mirrorOk, isFalse);
      expect(result.error, 'source_missing');
      expect(readTextFile('${mirrorDir.path}/orphan.md'), 'mirror only');
      expect(exists('${mirrorDir.path}/renamed.md'), isFalse);
      expect(await engine.pendingEdits(), isEmpty);
    });

    test('existing source target is rejected without touching the mirror',
        () async {
      writeTextFile('${srcDir.path}/a.md', 'A');
      await engine.sync(source);
      // Created externally after the last sync, so only the source has it.
      writeTextFile('${srcDir.path}/b.md', 'B');

      final result = await engine.rename(
        source,
        'a.md',
        'b.md',
        rollbackOnSourceFailure: true,
      );
      expect(result.ok, isFalse);
      expect(result.error, 'source_target_exists');
      expect(readTextFile('${mirrorDir.path}/a.md'), 'A');
      expect(exists('${mirrorDir.path}/b.md'), isFalse);
      expect(readTextFile('${srcDir.path}/a.md'), 'A');
      expect(readTextFile('${srcDir.path}/b.md'), 'B');
    });

    test('pending new file is created at the destination immediately',
        () async {
      final saved = await engine.saveEdit(
        null,
        'draft.md',
        utf8.encode('draft body'),
      );
      expect(saved.pending, isTrue);
      expect(await engine.pendingCount(), 1);

      final result = await engine.rename(
        source,
        'draft.md',
        'final.md',
        rollbackOnSourceFailure: true,
      );
      expect(result.ok, isTrue);
      expect(await engine.pendingCount(), 0);
      expect(exists('${mirrorDir.path}/draft.md'), isFalse);
      expect(readTextFile('${mirrorDir.path}/final.md'), 'draft body');
      expect(exists('${srcDir.path}/draft.md'), isFalse);
      expect(readTextFile('${srcDir.path}/final.md'), 'draft body');
      final manifest = await engine.readManifest();
      expect(manifest.stampOf('final.md'), isNotNull);
    });

    test('pending edit of existing file is written to the new source path',
        () async {
      writeTextFile('${srcDir.path}/a.md', 'old');
      await engine.sync(source);
      final saved = await engine.saveEdit(
        null,
        'a.md',
        utf8.encode('edited'),
      );
      expect(saved.pending, isTrue);

      final result = await engine.rename(
        source,
        'a.md',
        'b.md',
        rollbackOnSourceFailure: true,
      );
      expect(result.ok, isTrue);
      expect(await engine.pendingCount(), 0);
      expect(exists('${srcDir.path}/a.md'), isFalse);
      expect(readTextFile('${srcDir.path}/b.md'), 'edited');
      expect(readTextFile('${mirrorDir.path}/b.md'), 'edited');
    });

    test('failed destination write rolls back both source and mirror',
        () async {
      writeTextFile('${srcDir.path}/a.md', 'old');
      await engine.sync(source);
      await engine.saveEdit(null, 'a.md', utf8.encode('edited'));
      source.failWrites = true;

      final result = await engine.rename(
        source,
        'a.md',
        'b.md',
        rollbackOnSourceFailure: true,
      );
      expect(result.ok, isFalse);
      expect(result.pending, isFalse);
      expect(result.error, 'source_write_failed');
      expect(readTextFile('${srcDir.path}/a.md'), 'old');
      expect(exists('${srcDir.path}/b.md'), isFalse);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'edited');
      expect(exists('${mirrorDir.path}/b.md'), isFalse);
      final pending = await engine.pendingEdits();
      expect(pending.single.relativePath, 'a.md');
    });
  });
}
