import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

class _ScriptedSource implements FolderSource {
  _ScriptedSource(this.entries, this.contents);

  final List<SourceFile> entries;
  final Map<String, List<int>> contents;
  int readCalls = 0;

  @override
  Future<List<SourceFile>> list() async => entries;

  @override
  Future<MirrorStamp?> stamp(String relativePath) async {
    for (final entry in entries) {
      if (entry.relativePath == relativePath) return entry.stamp;
    }
    return null;
  }

  @override
  Future<Uint8List> readBytes(String relativePath) async {
    readCalls++;
    final bytes = contents[relativePath];
    if (bytes == null) throw StateError('missing $relativePath');
    return Uint8List.fromList(bytes);
  }

  @override
  Future<bool> writeBytes(
    String relativePath,
    List<int> bytes, {
    bool overwrite = true,
  }) async =>
      false;

  @override
  Future<bool> rename(String fromRelativePath, String toRelativePath) async =>
      false;

  @override
  Future<bool> delete(String relativePath) async => false;
}

void main() {
  late Directory temp;
  late Directory srcDir;
  late Directory mirrorDir;
  late PathFolderSource source;
  late MirrorEngine engine;

  setUp(() {
    temp = createTempDir('sync');
    srcDir = Directory('${temp.path}/src')..createSync();
    mirrorDir = Directory('${temp.path}/mirror');
    source = PathFolderSource(srcDir.path);
    engine = MirrorEngine(
      mirrorDirectory: mirrorDir,
      config: const MirrorConfig(maxFileSizeBytes: 64),
    );
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('initial sync copies, second sync skips unchanged without reads',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    writeTextFile('${srcDir.path}/sub/b.md', 'beta');
    writeTextFile('${srcDir.path}/sub/deep/c.txt', 'gamma');

    final first = await engine.sync(source);
    expect(first.sourceAvailable, isTrue);
    expect(first.copied, 3);
    expect(first.unchanged, 0);
    expect(first.errors, isEmpty);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'alpha');
    expect(readTextFile('${mirrorDir.path}/sub/b.md'), 'beta');
    expect(readTextFile('${mirrorDir.path}/sub/deep/c.txt'), 'gamma');
    expect((await engine.readManifest()).length, 3);

    final counting = FlakyFolderSource(srcDir.path);
    final second = await engine.sync(counting);
    expect(second.copied, 0);
    expect(second.unchanged, 3);
    expect(second.pruned, 0);
    expect(counting.listCalls, 1);
    expect(counting.readCalls, 0);
  });

  test('incremental sync copies changed file and prunes deleted files',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    writeTextFile('${srcDir.path}/sub/b.md', 'beta');
    writeTextFile('${srcDir.path}/sub/deep/c.txt', 'gamma');
    await engine.sync(source);

    writeTextFile('${srcDir.path}/sub/b.md', 'beta-updated');
    writeTextFile('${srcDir.path}/d.md', 'delta');
    File('${srcDir.path}/a.md').deleteSync();
    File('${srcDir.path}/sub/deep/c.txt').deleteSync();
    Directory('${srcDir.path}/sub/deep').deleteSync();

    final counting = FlakyFolderSource(srcDir.path);
    final report = await engine.sync(counting);
    expect(report.copied, 2);
    expect(report.unchanged, 0);
    expect(report.pruned, 2);
    expect(counting.readCalls, 2);
    expect(readTextFile('${mirrorDir.path}/sub/b.md'), 'beta-updated');
    expect(readTextFile('${mirrorDir.path}/d.md'), 'delta');
    expect(exists('${mirrorDir.path}/a.md'), isFalse);
    expect(exists('${mirrorDir.path}/sub/deep/c.txt'), isFalse);
    expect(Directory('${mirrorDir.path}/sub/deep').existsSync(), isFalse);
    final manifest = await engine.readManifest();
    expect(manifest.files.keys.toSet(), <String>{'d.md', 'sub/b.md'});
  });

  test('source unavailable preserves mirror and manifest', () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    await engine.sync(source);
    final manifestBefore = await engine.readManifest();

    final failing = FlakyFolderSource(srcDir.path)..failLists = true;
    writeTextFile('${srcDir.path}/a.md', 'changed-while-offline');
    final report = await engine.sync(failing);
    expect(report.sourceAvailable, isFalse);
    expect(report.errors.any((e) => e.contains('source_unavailable')), isTrue);
    expect(report.pruned, 0);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'alpha');
    expect((await engine.readManifest()).encode(), manifestBefore.encode());

    srcDir.deleteSync(recursive: true);
    final missingReport = await engine.sync(PathFolderSource(srcDir.path));
    expect(missingReport.sourceAvailable, isFalse);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'alpha');
  });

  test('null source leaves state untouched', () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    await engine.sync(source);
    final report = await engine.sync(null);
    expect(report.sourceAvailable, isFalse);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'alpha');
  });

  test('max file size cap skips oversized and prunes if a mirrored file grows',
      () async {
    writeTextFile('${srcDir.path}/small.md', '12345');
    writeTextFile('${srcDir.path}/big.md', 'x' * 100);
    final first = await engine.sync(source);
    expect(first.copied, 1);
    expect(first.skippedBySize, 1);
    expect(exists('${mirrorDir.path}/small.md'), isTrue);
    expect(exists('${mirrorDir.path}/big.md'), isFalse);

    writeTextFile('${srcDir.path}/small.md', 'x' * 100);
    final second = await engine.sync(source);
    expect(second.copied, 0);
    expect(second.skippedBySize, 2);
    expect(second.pruned, 1);
    expect(exists('${mirrorDir.path}/small.md'), isFalse);
    expect((await engine.readManifest()).isEmpty, isTrue);
  });

  test('hidden files and pathFilter are skipped during sync', () async {
    writeTextFile('${srcDir.path}/keep.md', 'keep');
    writeTextFile('${srcDir.path}/skip.tmp', 'skip');
    writeTextFile('${srcDir.path}/.secret.md', 'secret');
    writeTextFile('${srcDir.path}/.hidden/nested.md', 'hidden');
    final filtered = MirrorEngine(
      mirrorDirectory: mirrorDir,
      config: MirrorConfig(
        maxFileSizeBytes: 64,
        pathFilter: (path) => !path.endsWith('.tmp'),
      ),
    );
    final report = await filtered.sync(source);
    expect(report.copied, 1);
    expect(exists('${mirrorDir.path}/keep.md'), isTrue);
    expect(exists('${mirrorDir.path}/skip.tmp'), isFalse);
    expect(exists('${mirrorDir.path}/.secret.md'), isFalse);
    expect(exists('${mirrorDir.path}/.hidden/nested.md'), isFalse);

    final includingHidden = MirrorEngine(
      mirrorDirectory: mirrorDir,
      config: const MirrorConfig(includeHidden: true, maxFileSizeBytes: 64),
    );
    final second = await includingHidden.sync(source);
    expect(second.copied, 3);
    expect(readTextFile('${mirrorDir.path}/.hidden/nested.md'), 'hidden');
  });

  test('rejects malicious source paths and symlink mirror components',
      () async {
    final outside = Directory('${temp.path}/outside')..createSync();
    final scripted = _ScriptedSource(
      const <SourceFile>[
        SourceFile(relativePath: '../outside/evil.md', size: 3, mtimeMs: 1),
        SourceFile(relativePath: '/abs.md', size: 3, mtimeMs: 1),
        SourceFile(relativePath: 'a/../../evil.md', size: 3, mtimeMs: 1),
        SourceFile(relativePath: 'ok.md', size: 2, mtimeMs: 1),
      ],
      <String, List<int>>{'ok.md': utf8.encode('ok')},
    );
    final report = await engine.sync(scripted);
    expect(report.copied, 1);
    expect(report.errors.where((e) => e.contains('invalid_source_path')).length,
        3);
    expect(readTextFile('${mirrorDir.path}/ok.md'), 'ok');
    expect(exists('${temp.path}/outside/evil.md'), isFalse);
    expect(exists('${temp.path}/evil.md'), isFalse);

    // A symlinked directory inside the mirror must never be written through.
    mirrorDir.createSync(recursive: true);
    Link('${mirrorDir.path}/linked').createSync(outside.path);
    final scripted2 = _ScriptedSource(
      const <SourceFile>[
        SourceFile(relativePath: 'linked/evil.md', size: 3, mtimeMs: 2),
      ],
      <String, List<int>>{'linked/evil.md': utf8.encode('bad')},
    );
    final second = await engine.sync(scripted2);
    expect(second.copied, 0);
    expect(second.errors.any((e) => e.contains('unsafe_mirror_path')), isTrue);
    expect(exists('${outside.path}/evil.md'), isFalse);
    // Source symlinks are skipped by PathFolderSource.
    Link('${srcDir.path}/link.md').createSync('${outside.path}/target.md');
    writeTextFile('${srcDir.path}/real.md', 'real');
    final third = await engine.sync(source);
    expect(third.copied, 1);
    expect(exists('${mirrorDir.path}/link.md'), isFalse);
  });

  test('corrupt manifest is quarantined and sync rebuilds safely', () async {
    writeTextFile('${srcDir.path}/a.md', 'v1');
    await engine.sync(source);
    writeTextFile('${mirrorDir.path}/keep-extra.md', 'extra');
    final manifestFile = File(
      '${mirrorDir.path}/${MirrorConfig.defaultManifestFileName}',
    )..writeAsStringSync('{broken json');

    writeTextFile('${srcDir.path}/a.md', 'v2');
    final report = await engine.sync(source);
    expect(report.manifestStateCorrupt, isTrue);
    expect(report.sourceAvailable, isTrue);
    expect(report.copied, 1);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'v2');
    expect(readTextFile('${mirrorDir.path}/keep-extra.md'), 'extra');
    expect(File('${manifestFile.path}.corrupt').readAsStringSync(),
        '{broken json');
    final repaired = await engine.readManifest();
    expect(repaired.contains('a.md'), isTrue);
    final valid = await engine.stateStore.load();
    expect(valid.manifestCorrupt, isFalse);
  });

  test('corrupt pending queue preserves existing mirror files', () async {
    writeTextFile('${srcDir.path}/a.md', 'v1');
    await engine.sync(source);
    // Simulate an edit whose pending queue got corrupted.
    File('${mirrorDir.path}/a.md').writeAsStringSync('EDITED-LOCAL');
    final pendingFile = File(
      '${mirrorDir.path}/${MirrorConfig.defaultPendingFileName}',
    )..writeAsStringSync('not json');
    writeTextFile('${srcDir.path}/a.md', 'STALE-SOURCE');

    final report = await engine.sync(source);
    expect(report.pendingStateCorrupt, isTrue);
    expect(
        report.errors.any((e) => e.contains('pending_state_corrupt')), isTrue);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'EDITED-LOCAL');
    expect(readTextFile('${srcDir.path}/a.md'), 'STALE-SOURCE');
    expect(File('${pendingFile.path}.corrupt').readAsStringSync(), 'not json');
    expect((await engine.pendingEdits()), isEmpty);
  });

  test('pending edit is never overwritten by stale source during sync',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
    final saved =
        await engine.saveEdit(flaky, 'a.md', utf8.encode('LOCAL-EDIT'));
    expect(saved.mirrorOk, isTrue);
    expect(saved.sourceOk, isFalse);
    expect(saved.pending, isTrue);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'LOCAL-EDIT');
    expect(readTextFile('${srcDir.path}/a.md'), 'base');

    for (var i = 0; i < 2; i++) {
      final report = await engine.sync(flaky);
      expect(report.sourceAvailable, isTrue);
      expect(report.copied, 0);
      expect(report.retried, 0);
      expect(report.retryFailed, 1);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'LOCAL-EDIT');
      expect(readTextFile('${srcDir.path}/a.md'), 'base');
      expect((await engine.pendingEdits()).length, 1);
    }

    // Even if the source changes while the edit is pending, sync must not
    // clobber the mirror; it only flags a conflict on retry.
    writeTextFile('${srcDir.path}/a.md', 'SOURCE-CHANGED');
    final conflictReport = await engine.sync(flaky);
    expect(conflictReport.retryFailed, 1);
    expect(conflictReport.conflicts, 1);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'LOCAL-EDIT');
    expect(readTextFile('${srcDir.path}/a.md'), 'SOURCE-CHANGED');
    final pending = await engine.pendingEdits();
    expect(pending.single.conflict, isTrue);
  });

  test('successful retry is persisted even if source listing then fails',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'base');
    await engine.sync(source);
    final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
    await engine.saveEdit(flaky, 'a.md', utf8.encode('LOCAL-EDIT'));
    expect(await engine.pendingCount(), 1);

    flaky.failWrites = false;
    flaky.failLists = true;
    final report = await engine.sync(flaky);
    expect(report.sourceAvailable, isFalse);
    expect(report.retried, 1);
    expect(readTextFile('${srcDir.path}/a.md'), 'LOCAL-EDIT');
    expect(await engine.pendingCount(), 0);
  });

  test('sync reports progress phases, counts and paths', () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    writeTextFile('${srcDir.path}/sub/b.md', 'beta');

    final events = <SyncProgress>[];
    final report = await engine.sync(source, onProgress: events.add);

    expect(report.copied, 2);
    expect(events, isNotEmpty);
    expect(events.first.phase, SyncPhase.listing);
    expect(events.first.total, isNull);

    final listingDone = events
        .where((e) => e.phase == SyncPhase.listing && e.total != null)
        .toList();
    expect(listingDone, isNotEmpty);
    expect(listingDone.last.total, 2);

    final copying = events.where((e) => e.phase == SyncPhase.copying).toList();
    expect(copying, isNotEmpty);
    expect(copying.first.completed, 0);
    expect(copying.first.total, 2);
    final copiedPaths = copying
        .where((e) => e.relativePath != null)
        .map((e) => e.relativePath)
        .toSet();
    expect(copiedPaths, <String>{'a.md', 'sub/b.md'});
    expect(copying.last.completed, 2);

    expect(events.last.phase, SyncPhase.done);
    expect(events.last.completed, 2);
    expect(events.last.total, 2);
  });

  test('sync reports pruning and retry progress', () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    writeTextFile('${srcDir.path}/gone.md', 'gone');
    await engine.sync(source);

    final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
    await engine.saveEdit(flaky, 'a.md', utf8.encode('LOCAL-EDIT'));
    File('${srcDir.path}/gone.md').deleteSync();

    final events = <SyncProgress>[];
    final report = await engine.sync(flaky, onProgress: events.add);

    expect(report.pruned, 1);
    expect(report.retryFailed, 1);

    final retrying =
        events.where((e) => e.phase == SyncPhase.retryingPending).toList();
    expect(retrying, isNotEmpty);
    expect(retrying.first.total, 1);
    expect(retrying.first.completed, 0);
    expect(retrying.last.completed, 1);
    expect(retrying.last.relativePath, 'a.md');

    final pruning = events.where((e) => e.phase == SyncPhase.pruning).toList();
    expect(pruning, isNotEmpty);
    expect(pruning.last.relativePath, 'gone.md');
    expect(pruning.last.completed, 1);
    expect(pruning.last.total, 1);

    expect(events.last.phase, SyncPhase.done);
  });

  test('sync can skip automatic pending retry while protecting edits',
      () async {
    writeTextFile('${srcDir.path}/a.md', 'alpha');
    await engine.sync(source);

    final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
    await engine.saveEdit(flaky, 'a.md', utf8.encode('LOCAL-EDIT'));
    expect(await engine.pendingCount(), 1);
    flaky.failWrites = false;

    // Even if the source changes, a raw sync must not retry or overwrite the
    // pending mirror edit.
    writeTextFile('${srcDir.path}/a.md', 'source changed');

    final raw = await engine.sync(flaky, retryPending: false);
    expect(raw.retried, 0);
    expect(raw.retryFailed, 0);
    expect(raw.copied, 0);
    expect(await engine.pendingCount(), 1);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'LOCAL-EDIT');
    expect(readTextFile('${srcDir.path}/a.md'), 'source changed');
    expect(flaky.writeCalls, 1, reason: 'only the failed save write was tried');

    final normal = await engine.sync(flaky);
    expect(normal.retryFailed, 1);
    expect(normal.conflicts, 1);
    expect(await engine.pendingCount(), 1);
    expect(readTextFile('${mirrorDir.path}/a.md'), 'LOCAL-EDIT');
  });
}
