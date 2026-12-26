import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';
import 'package:local_folder_mirror/src/mirror/content_hash.dart';

import 'test_helpers.dart';

void main() {
  group('sha256Hex', () {
    test('matches standard SHA-256 test vectors', () {
      expect(
        sha256Hex(<int>[]),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        sha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        sha256Hex(
          utf8.encode(
              'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      // Multi-block input (longer than one 64-byte chunk).
      expect(
        sha256Hex(List<int>.filled(1000, 0x61)),
        '41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3',
      );
    });
  });

  group('content change detection', () {
    late Directory temp;
    late Directory srcDir;
    late Directory mirrorDir;
    late PathFolderSource source;

    setUp(() {
      temp = createTempDir('content_change');
      srcDir = Directory('${temp.path}/src')..createSync();
      mirrorDir = Directory('${temp.path}/mirror');
      source = PathFolderSource(srcDir.path);
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    MirrorEngine contentEngine({int maxFileSizeBytes = 1024}) => MirrorEngine(
          mirrorDirectory: mirrorDir,
          config: MirrorConfig(
            maxFileSizeBytes: maxFileSizeBytes,
            changeDetection: ChangeDetectionMode.content,
          ),
        );

    MirrorEngine metadataEngine({int maxFileSizeBytes = 1024}) => MirrorEngine(
          mirrorDirectory: mirrorDir,
          config: MirrorConfig(maxFileSizeBytes: maxFileSizeBytes),
        );

    test('detects same-size same-mtime edits and stores a fingerprint',
        () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('aaaa'),
          mtimeMs: mtime);
      final engine = contentEngine();

      final first = await engine.sync(source);
      expect(first.copied, 1);
      final manifest = await engine.readManifest();
      final stamp = manifest.stampOf('a.md');
      expect(stamp, isNotNull);
      expect(stamp!.contentHash, sha256Hex(utf8.encode('aaaa')));
      expect(
        File('${mirrorDir.path}/${MirrorConfig.defaultManifestFileName}')
            .readAsStringSync(),
        contains('"h"'),
      );

      // Same length and exact same mtime, different content.
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('bbbb'),
          mtimeMs: mtime);
      final second = await engine.sync(source);
      expect(second.copied, 1);
      expect(second.unchanged, 0);
      expect(second.errors, isEmpty);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'bbbb');
      expect(
        (await engine.readManifest()).stampOf('a.md')?.contentHash,
        sha256Hex(utf8.encode('bbbb')),
      );

      // Unchanged files are not reported or rewritten again.
      final counting = FlakyFolderSource(srcDir.path);
      final third = await engine.sync(counting);
      expect(third.copied, 0);
      expect(third.unchanged, 1);
      expect(third.errors, isEmpty);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'bbbb');
    });

    test('default metadata mode still skips same-size same-mtime edits',
        () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('aaaa'),
          mtimeMs: mtime);
      final engine = metadataEngine();

      await engine.sync(source);
      final manifestText = File(
        '${mirrorDir.path}/${MirrorConfig.defaultManifestFileName}',
      ).readAsStringSync();
      expect(manifestText, isNot(contains('"h"')));

      writeBytesFile('${srcDir.path}/a.md', utf8.encode('bbbb'),
          mtimeMs: mtime);
      final counting = FlakyFolderSource(srcDir.path);
      final report = await engine.sync(counting);
      expect(report.copied, 0);
      expect(report.unchanged, 1);
      expect(counting.readCalls, 0);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'aaaa');
    });

    test('legacy manifests without hashes load and migrate safely', () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('aaaa'),
          mtimeMs: mtime);
      writeBytesFile('${srcDir.path}/b.md', utf8.encode('bbbb'),
          mtimeMs: mtime);
      // Produce a metadata-only manifest without "h" fields.
      await metadataEngine().sync(source);
      final legacy = (await contentEngine().readManifest());
      expect(legacy.stampOf('a.md')?.contentHash, isNull);

      // b.md was externally edited with the same size and mtime before the
      // switch to content mode; a legacy mirror could be stale.
      writeBytesFile('${srcDir.path}/b.md', utf8.encode('BBBB'),
          mtimeMs: mtime);

      final engine = contentEngine();
      final report = await engine.sync(source);
      expect(report.copied, 1);
      expect(report.unchanged, 1);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'aaaa');
      expect(readTextFile('${mirrorDir.path}/b.md'), 'BBBB');
      final manifest = await engine.readManifest();
      expect(manifest.stampOf('a.md')?.contentHash,
          sha256Hex(utf8.encode('aaaa')));
      expect(manifest.stampOf('b.md')?.contentHash,
          sha256Hex(utf8.encode('BBBB')));

      final again = await engine.sync(FlakyFolderSource(srcDir.path));
      expect(again.copied, 0);
      expect(again.unchanged, 2);
    });

    test('source read failure leaves mirror and manifest intact', () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('aaaa'),
          mtimeMs: mtime);
      final engine = contentEngine();
      await engine.sync(source);
      final manifestBefore = (await engine.readManifest()).encode();

      writeBytesFile('${srcDir.path}/a.md', utf8.encode('bbbb'),
          mtimeMs: mtime);
      final failing = FlakyFolderSource(srcDir.path)..failReads = true;
      final failed = await engine.sync(failing);
      expect(failed.sourceAvailable, isTrue);
      expect(failed.copied, 0);
      expect(failed.unchanged, 0);
      expect(
          failed.errors.any((e) => e.contains('source_read_failed')), isTrue);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'aaaa');
      expect((await engine.readManifest()).encode(), manifestBefore);
      expect((await engine.stateStore.load()).manifestCorrupt, isFalse);

      // Once readable again the edit is detected and applied.
      final recovered = await engine.sync(source);
      expect(recovered.copied, 1);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'bbbb');
      expect(
        (await engine.readManifest()).stampOf('a.md')?.contentHash,
        sha256Hex(utf8.encode('bbbb')),
      );
    });

    test('size cap, pruning and corrupt manifest remain safe in content mode',
        () async {
      writeBytesFile('${srcDir.path}/small.md', utf8.encode('small'));
      writeBytesFile('${srcDir.path}/big.md', utf8.encode('x' * 64));
      final engine = contentEngine(maxFileSizeBytes: 8);

      final first = await engine.sync(source);
      expect(first.copied, 1);
      expect(first.skippedBySize, 1);
      final manifest = await engine.readManifest();
      expect(manifest.contains('small.md'), isTrue);
      expect(manifest.contains('big.md'), isFalse);
      expect(manifest.stampOf('small.md')?.contentHash, isNotNull);

      // Grow the mirrored file past the cap: it is skipped and pruned.
      writeBytesFile('${srcDir.path}/small.md', utf8.encode('x' * 64));
      final second = await engine.sync(source);
      expect(second.copied, 0);
      expect(second.skippedBySize, 2);
      expect(second.pruned, 1);
      expect(exists('${mirrorDir.path}/small.md'), isFalse);
      expect((await engine.readManifest()).isEmpty, isTrue);

      // A corrupt manifest falls back to recopying with fresh fingerprints.
      writeBytesFile('${srcDir.path}/small.md', utf8.encode('fresh'));
      engine.stateStore.manifestFile.writeAsStringSync('{broken');
      final repaired = await engine.sync(source);
      expect(repaired.manifestStateCorrupt, isTrue);
      expect(repaired.copied, 1);
      expect(readTextFile('${mirrorDir.path}/small.md'), 'fresh');
      expect(
        (await engine.readManifest()).stampOf('small.md')?.contentHash,
        sha256Hex(utf8.encode('fresh')),
      );
    });

    test('pending local edits are not overwritten and content conflicts work',
        () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('base'),
          mtimeMs: mtime);
      final engine = contentEngine();
      await engine.sync(source);

      final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
      final saved = await engine.saveEdit(flaky, 'a.md', utf8.encode('MINE'));
      expect(saved.mirrorOk, isTrue);
      expect(saved.pending, isTrue);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'MINE');
      final pending = (await engine.pendingEdits()).single;
      expect(pending.base?.contentHash, sha256Hex(utf8.encode('base')));

      // External edit preserving size and mtime while our edit is pending.
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('EVIL'),
          mtimeMs: mtime);
      final synced = await engine.sync(flaky);
      expect(synced.copied, 0);
      expect(synced.conflicts, 1);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'MINE');
      expect(readTextFile('${srcDir.path}/a.md'), 'EVIL');
      expect((await engine.pendingEdits()).single.conflict, isTrue);

      flaky.failWrites = false;
      final resolved = await engine.resolveConflict(
        flaky,
        'a.md',
        ConflictResolution.keepMirror,
      );
      expect(resolved.ok, isTrue);
      expect(readTextFile('${srcDir.path}/a.md'), 'MINE');
      expect(
        (await engine.readManifest()).stampOf('a.md')?.contentHash,
        sha256Hex(utf8.encode('MINE')),
      );
      final after = await engine.sync(source);
      expect(after.copied, 0);
      expect(after.unchanged, 1);
    });

    test(
        'keepSource refreshes the fingerprint and pending move conflicts detect '
        'same-metadata source edits', () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('aaaa'),
          mtimeMs: mtime);
      final engine = contentEngine();
      await engine.sync(source);

      final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
      await engine.saveEdit(flaky, 'a.md', utf8.encode('MINE'));
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('bbbb'),
          mtimeMs: mtime);
      final conflicted = await engine.sync(flaky);
      expect(conflicted.conflicts, 1);
      final kept = await engine.resolveConflict(
        flaky,
        'a.md',
        ConflictResolution.keepSource,
      );
      expect(kept.ok, isTrue);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'bbbb');
      expect(
        (await engine.readManifest()).stampOf('a.md')?.contentHash,
        sha256Hex(utf8.encode('bbbb')),
      );
      var report = await engine.sync(source);
      expect(report.copied, 0);
      expect(report.unchanged, 1);

      // Pending move whose old source path is edited with the same metadata.
      flaky.failWrites = false;
      flaky.failRenames = true;
      final moved = await engine.rename(flaky, 'a.md', 'b.md');
      expect(moved.pending, isTrue);
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('zzzz'),
          mtimeMs: mtime);
      flaky.failRenames = false;
      final moveRetry = await engine.retryPending(flaky);
      expect(moveRetry.conflicts, 1);
      expect((await engine.pendingEdits()).single.conflict, isTrue);
      expect(readTextFile('${srcDir.path}/a.md'), 'zzzz');
      expect(exists('${srcDir.path}/b.md'), isFalse);
      expect(readTextFile('${mirrorDir.path}/b.md'), 'bbbb');
    });

    test('successful edits and renames keep fingerprints in sync', () async {
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('v1'));
      final engine = contentEngine();
      await engine.sync(source);

      final saved = await engine.saveEdit(source, 'a.md', utf8.encode('v2!!'));
      expect(saved.ok, isTrue);
      expect(
        (await engine.readManifest()).stampOf('a.md')?.contentHash,
        sha256Hex(utf8.encode('v2!!')),
      );
      var report = await engine.sync(source);
      expect(report.copied, 0);
      expect(report.unchanged, 1);

      final moved = await engine.rename(source, 'a.md', 'sub/b.md');
      expect(moved.ok, isTrue);
      final movedManifest = await engine.readManifest();
      expect(movedManifest.contains('a.md'), isFalse);
      expect(
        movedManifest.stampOf('sub/b.md')?.contentHash,
        sha256Hex(utf8.encode('v2!!')),
      );
      report = await engine.sync(source);
      expect(report.copied, 0);
      expect(report.unchanged, 1);

      final flaky = FlakyFolderSource(srcDir.path)..failWrites = true;
      await engine.saveEdit(flaky, 'sub/b.md', utf8.encode('v3!?'));
      flaky.failWrites = false;
      final retried = await engine.retryPending(flaky);
      expect(retried.succeeded, 1);
      expect(
        (await engine.readManifest()).stampOf('sub/b.md')?.contentHash,
        sha256Hex(utf8.encode('v3!?')),
      );
      report = await engine.sync(source);
      expect(report.copied, 0);
      expect(report.unchanged, 1);
    });

    test(
        'corrupt pending queue preserves existing mirror files in content mode',
        () async {
      const mtime = 1700000000000;
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('aaaa'),
          mtimeMs: mtime);
      final engine = contentEngine();
      await engine.sync(source);

      File('${mirrorDir.path}/a.md').writeAsStringSync('LOCAL');
      engine.stateStore.pendingFile.writeAsStringSync('not json');
      writeBytesFile('${srcDir.path}/a.md', utf8.encode('bbbb'),
          mtimeMs: mtime);

      final report = await engine.sync(source);
      expect(report.pendingStateCorrupt, isTrue);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'LOCAL');
      expect(readTextFile('${srcDir.path}/a.md'), 'bbbb');
      expect((await engine.stateStore.load()).pendingCorrupt, isFalse);

      // Following clean sync re-verifies and repairs the mirror.
      final recovered = await engine.sync(source);
      expect(recovered.copied, 1);
      expect(readTextFile('${mirrorDir.path}/a.md'), 'bbbb');
    });
  });

  group('MirrorStamp fingerprint serialization', () {
    test('round-trips optional hashes and accepts legacy entries', () {
      const legacy = '{"version":1,"files":{"a.md":{"s":4,"m":100}}}';
      final legacyManifest = MirrorManifest.decode(legacy);
      final legacyStamp = legacyManifest.stampOf('a.md');
      expect(legacyStamp, const MirrorStamp(4, 100));
      expect(legacyStamp?.contentHash, isNull);

      final hash = sha256Hex(utf8.encode('aaaa'));
      final manifest = MirrorManifest.empty()
        ..record('a.md', 4, 100, contentHash: hash);
      final decoded = MirrorManifest.decode(manifest.encode());
      expect(decoded.stampOf('a.md'), MirrorStamp(4, 100, contentHash: hash));
    });

    test('drops entries with malformed hashes without throwing', () {
      final raw = '{"version":1,"files":{'
          '"ok.md":{"s":1,"m":2,"h":"${'a' * 64}"},'
          '"short.md":{"s":1,"m":2,"h":"abc"},'
          '"badtype.md":{"s":1,"m":2,"h":42},'
          '"legacy.md":{"s":3,"m":4}'
          '}}';
      final manifest = MirrorManifest.tryDecode(raw);
      expect(manifest, isNotNull);
      expect(manifest!.files.keys.toSet(), <String>{'ok.md', 'legacy.md'});
      expect(manifest.stampOf('legacy.md')?.contentHash, isNull);
    });

    test('pending base stamps round-trip content hashes', () {
      final hash = sha256Hex(utf8.encode('base'));
      final pending = PendingEdits.empty()
        ..put(PendingEdit(
          relativePath: 'a.md',
          base: MirrorStamp(4, 100, contentHash: hash),
        ));
      final decoded = PendingEdits.decode(pending.encode());
      expect(decoded['a.md']?.base?.contentHash, hash);
    });
  });
}
