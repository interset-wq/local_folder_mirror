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
    temp = createTempDir('pending');
    srcDir = Directory('${temp.path}/src')..createSync();
    mirrorDir = Directory('${temp.path}/mirror');
    source = FlakyFolderSource(srcDir.path);
    engine = MirrorEngine(mirrorDirectory: mirrorDir);
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('saveEdit writes mirror and source immediately when possible', () async {
    writeTextFile('${srcDir.path}/a.md', 'v1');
    await engine.sync(source);

    final result = await engine.saveEdit(source, 'a.md', utf8.encode('v2'));
    expect(result.ok, isTrue);
    expect(result.mirrorOk, isTrue);
    expect(result.sourceOk, isTrue);
    expect(result.pending, isFalse);
    expect(await engine.pendingCount(), 0);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'v2');
    expect(readTextFile('${srcDir.path}/a.md'), 'v2');

    final report = await engine.sync(source);
    expect(report.copied, 0);
    expect(report.unchanged, 1);
  });

  test('saveEdit creates new files in mirror and source', () async {
    final result = await engine.saveEdit(
      source,
      'notes/new.md',
      utf8.encode('fresh'),
    );
    expect(result.ok, isTrue);
    expect(result.pending, isFalse);
    expect(readTextFile('${mirrorDir.path}/notes/new.md'), 'fresh');
    expect(readTextFile('${srcDir.path}/notes/new.md'), 'fresh');
    expect((await engine.readManifest()).contains('notes/new.md'), isTrue);
  });

  test('saveEdit rejects invalid and reserved paths', () async {
    for (final path in <String>[
      '../escape.md',
      '/abs.md',
      MirrorConfig.defaultManifestFileName,
      MirrorConfig.defaultPendingFileName,
    ]) {
      final result = await engine.saveEdit(source, path, utf8.encode('x'));
      expect(result.mirrorOk, isFalse);
      expect(result.error, 'invalid_path');
    }
    expect(exists('${temp.path}/escape.md'), isFalse);
  });

  test('write-back failure queues pending, retry succeeds when source recovers',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'v1');
    await engine.sync(source);
    source.failWrites = true;

    final saved = await engine.saveEdit(source, 'a.md', utf8.encode('EDITED'));
    expect(saved.mirrorOk, isTrue);
    expect(saved.sourceOk, isFalse);
    expect(saved.pending, isTrue);
    expect(saved.error, 'write_failed');
    expect(readTextFile('${mirrorDir.path}/a.md'), 'EDITED');
    expect(readTextFile('${srcDir.path}/a.md'), 'v1');
    final pending = await engine.pendingEdits();
    expect(pending.length, 1);
    expect(pending.single.relativePath, 'a.md');
    expect(pending.single.base, isNotNull);
    expect(pending.single.conflict, isFalse);

    // Repeated failing retries keep the edit safe.
    final failedRetry = await engine.retryPending(source);
    expect(failedRetry.succeeded, 0);
    expect(failedRetry.failed, 1);
    expect(failedRetry.conflicts, 0);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'EDITED');

    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(retried.failed, 0);
    expect(await engine.pendingCount(), 0);
    expect(readTextFile('${srcDir.path}/a.md'), 'EDITED');
    expect(readTextFile('${mirrorDir.path}/a.md'), 'EDITED');

    final report = await engine.sync(source);
    expect(report.copied, 0);
    expect(report.unchanged, 1);
  });

  test('retry detects source changes and explicit keepMirror resolves conflict',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('MINE'));
    writeTextFile('${srcDir.path}/a.md', 'THEIRS');

    final conflicted = await engine.retryPending(source);
    expect(conflicted.succeeded, 0);
    expect(conflicted.conflicts, 1);
    expect(conflicted.failed, 1);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'MINE');
    expect(readTextFile('${srcDir.path}/a.md'), 'THEIRS');
    final pending = await engine.pendingEdits();
    expect(pending.single.conflict, isTrue);

    // Another non-forced retry and sync must keep both sides intact.
    final again = await engine.retryPending(source);
    expect(again.conflicts, 1);
    final synced = await engine.sync(source);
    expect(synced.retryFailed, 1);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'MINE');
    expect(readTextFile('${srcDir.path}/a.md'), 'THEIRS');

    source.failWrites = false;
    final resolved = await engine.resolveConflict(
      source,
      'a.md',
      ConflictResolution.keepMirror,
    );
    expect(resolved.ok, isTrue);
    expect(resolved.sourceOk, isTrue);
    expect(await engine.pendingCount(), 0);
    expect(readTextFile('${srcDir.path}/a.md'), 'MINE');
    expect(readTextFile('${mirrorDir.path}/a.md'), 'MINE');
  });

  test('keepSource discards pending edit and refreshes mirror from source',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('MINE'));
    writeTextFile('${srcDir.path}/a.md', 'THEIRS');
    final conflicted = await engine.retryPending(source);
    expect(conflicted.conflicts, 1);

    source.failWrites = false;
    final resolved = await engine.resolveConflict(
      source,
      'a.md',
      ConflictResolution.keepSource,
    );
    expect(resolved.ok, isTrue);
    expect(await engine.pendingCount(), 0);
    expect(readTextFile('${srcDir.path}/a.md'), 'THEIRS');
    expect(readTextFile('${mirrorDir.path}/a.md'), 'THEIRS');
    final report = await engine.sync(source);
    expect(report.copied, 0);
    expect(report.unchanged, 1);
  });

  test('keepSource removes mirror file when source was deleted', () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('MINE'));
    writeTextFile('${srcDir.path}/a.md', 'THEIRS');
    await engine.retryPending(source);
    expect((await engine.pendingEdits()).single.conflict, isTrue);

    File('${srcDir.path}/a.md').deleteSync();
    source.failWrites = false;
    final resolved = await engine.resolveConflict(
      source,
      'a.md',
      ConflictResolution.keepSource,
    );
    expect(resolved.ok, isTrue);
    expect(exists('${mirrorDir.path}/a.md'), isFalse);
    expect((await engine.readManifest()).contains('a.md'), isFalse);
    expect(await engine.pendingCount(), 0);
  });

  test('force retry resolves conflict without explicit resolveConflict',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('MINE'));
    writeTextFile('${srcDir.path}/a.md', 'THEIRS');
    await engine.retryPending(source);
    expect((await engine.pendingEdits()).single.conflict, isTrue);

    source.failWrites = false;
    final forced = await engine.retryPending(source, force: true);
    expect(forced.succeeded, 1);
    expect(forced.failed, 0);
    expect(await engine.pendingCount(), 0);
    expect(readTextFile('${srcDir.path}/a.md'), 'MINE');
  });

  test('new file pending conflicts when a different source file appears',
      () async {
    source.failWrites = true;
    final saved = await engine.saveEdit(source, 'new.md', utf8.encode('MINE'));
    expect(saved.mirrorOk, isTrue);
    expect(saved.pending, isTrue);
    expect((await engine.pendingEdits()).single.base, isNull);

    writeTextFile('${srcDir.path}/new.md', 'THEIRS');
    final conflicted = await engine.retryPending(source);
    expect(conflicted.conflicts, 1);
    expect((await engine.pendingEdits()).single.conflict, isTrue);
    expect(readTextFile('${mirrorDir.path}/new.md'), 'MINE');
    expect(readTextFile('${srcDir.path}/new.md'), 'THEIRS');

    source.failWrites = false;
    final resolved = await engine.resolveConflict(
      source,
      'new.md',
      ConflictResolution.keepMirror,
    );
    expect(resolved.ok, isTrue);
    expect(readTextFile('${srcDir.path}/new.md'), 'MINE');
  });

  test('new file pending is idempotent when source already has same bytes',
      () async {
    source.failWrites = true;
    await engine.saveEdit(source, 'same.md', utf8.encode('SAME'));
    writeTextFile('${srcDir.path}/same.md', 'SAME');

    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(retried.conflicts, 0);
    expect(await engine.pendingCount(), 0);
    expect(readTextFile('${srcDir.path}/same.md'), 'SAME');
  });

  test('source deletion while pending restores file from mirror on retry',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('EDITED'));
    File('${srcDir.path}/a.md').deleteSync();

    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(retried.conflicts, 0);
    expect(readTextFile('${srcDir.path}/a.md'), 'EDITED');
    expect((await engine.pendingEdits()), isEmpty);
  });

  test('saveEdit without source still queues pending for later retry',
      () async {
    final saved = await engine.saveEdit(
      null,
      'offline.md',
      utf8.encode('offline-content'),
    );
    expect(saved.mirrorOk, isTrue);
    expect(saved.sourceOk, isFalse);
    expect(saved.pending, isTrue);
    expect(saved.error, 'source_unavailable');
    expect(readTextFile('${mirrorDir.path}/offline.md'), 'offline-content');
    expect(await engine.pendingCount(), 1);

    final noSourceRetry = await engine.retryPending(null);
    expect(noSourceRetry.sourceAvailable, isFalse);
    expect(await engine.pendingCount(), 1);
    final noSourceResolve = await engine.resolveConflict(
      null,
      'offline.md',
      ConflictResolution.keepMirror,
    );
    expect(noSourceResolve.ok, isFalse);
    expect(noSourceResolve.error, 'source_unavailable');

    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(readTextFile('${srcDir.path}/offline.md'), 'offline-content');
    expect(await engine.pendingCount(), 0);
  });

  test('repeated edits to a pending file keep the original base and stay safe',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    source.failWrites = true;
    await engine.saveEdit(source, 'a.md', utf8.encode('edit1'));
    await engine.saveEdit(source, 'a.md', utf8.encode('edit2'));
    final pending = (await engine.pendingEdits()).single;
    expect(pending.base, isNotNull);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'edit2');

    source.failWrites = false;
    final retried = await engine.retryPending(source);
    expect(retried.succeeded, 1);
    expect(readTextFile('${srcDir.path}/a.md'), 'edit2');
  });

  test('pending queue with missing mirror file is dropped cleanly', () async {
    source.failWrites = true;
    await engine.saveEdit(source, 'gone.md', utf8.encode('edit'));
    File('${mirrorDir.path}/gone.md').deleteSync();
    source.failWrites = false;
    final report = await engine.retryPending(source);
    expect(report.failed, 0);
    expect(await engine.pendingCount(), 0);
  });

  test('resolveConflict reports when there is no pending entry', () async {
    final result = await engine.resolveConflict(
      source,
      'missing.md',
      ConflictResolution.keepMirror,
    );
    expect(result.ok, isFalse);
    expect(result.error, 'no_pending_edit');
  });

  test('saveEdit conflict detected immediately when source changed since sync',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    writeTextFile('${srcDir.path}/a.md', 'THEIRS');

    final saved = await engine.saveEdit(source, 'a.md', utf8.encode('MINE'));
    expect(saved.mirrorOk, isTrue);
    expect(saved.sourceOk, isFalse);
    expect(saved.pending, isTrue);
    expect(saved.error, 'conflict');
    expect(readTextFile('${srcDir.path}/a.md'), 'THEIRS');
    expect(readTextFile('${mirrorDir.path}/a.md'), 'MINE');
    expect((await engine.pendingEdits()).single.conflict, isTrue);
  });
}
