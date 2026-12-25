import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

void main() {
  group('MirrorManifest', () {
    test('round-trips files and snapshots', () {
      final manifest = MirrorManifest.empty()
        ..record('a.md', 10, 1000)
        ..recordStamp('sub/b.txt', const MirrorStamp(5, 2000));
      final decoded = MirrorManifest.decode(manifest.encode());
      expect(decoded.length, 2);
      expect(decoded.stampOf('a.md'), const MirrorStamp(10, 1000));
      expect(decoded.stampOf('sub/b.txt'), const MirrorStamp(5, 2000));
      expect(decoded.needsCopy('a.md', 10, 1000), isFalse);
      expect(decoded.needsCopy('a.md', 11, 1000), isTrue);
      expect(decoded.needsCopy('missing.md', 1, 1), isTrue);
      expect(decoded.stalePaths({'a.md'}), <String>['sub/b.txt']);
    });

    test('falls back to empty on corrupt JSON', () {
      expect(MirrorManifest.decode('{not json').isEmpty, isTrue);
      expect(MirrorManifest.decode('[]').isEmpty, isTrue);
      expect(MirrorManifest.decode('{"files":"nope"}').isEmpty, isTrue);
      expect(MirrorManifest.tryDecode('{not json'), isNull);
      expect(MirrorManifest.tryDecode(''), isNotNull);
      expect(MirrorManifest.tryDecode('')!.isEmpty, isTrue);
      expect(MirrorManifest.tryDecode(null), isNotNull);
      expect(MirrorManifest.tryDecode(null)!.isEmpty, isTrue);
    });

    test('drops unsafe or malformed entries during decode', () {
      const raw = '{"version":1,"files":{'
          '"../escape.md":{"s":1,"m":2},'
          '"a/../../evil.md":{"s":1,"m":2},'
          '"ok.md":{"s":3,"m":4},'
          '"badstamp.md":{"s":"x","m":2},'
          '"negative.md":{"s":-1,"m":2}'
          '}}';
      final manifest = MirrorManifest.decode(raw);
      expect(manifest.files.keys, <String>['ok.md']);
      expect(manifest.stampOf('ok.md'), const MirrorStamp(3, 4));
    });
  });

  group('PendingEdits', () {
    test('round-trips write, conflict and move entries', () {
      final pending = PendingEdits.empty()
        ..put(const PendingEdit(relativePath: 'a.md', base: MirrorStamp(1, 10)))
        ..put(
          const PendingEdit(
            relativePath: 'b.md',
            base: MirrorStamp(2, 20),
            conflict: true,
            moveFrom: 'old.md',
          ),
        )
        ..put(const PendingEdit(relativePath: 'new.md'));
      final decoded = PendingEdits.decode(pending.encode());
      expect(decoded.length, 3);
      expect(decoded['a.md']?.base, const MirrorStamp(1, 10));
      expect(decoded['a.md']?.isMove, isFalse);
      expect(decoded['b.md']?.conflict, isTrue);
      expect(decoded['b.md']?.moveFrom, 'old.md');
      expect(decoded['new.md']?.base, isNull);
      expect(decoded.hasMoveFrom('old.md'), isTrue);
      expect(decoded.conflictCount, 1);
    });

    test('markConflict updates the entry', () {
      final pending = PendingEdits.empty()
        ..put(const PendingEdit(relativePath: 'a.md', base: MirrorStamp(1, 2)))
        ..markConflict('a.md');
      expect(pending['a.md']?.conflict, isTrue);
    });

    test('drops unsafe paths and self-moves, falls back on corrupt JSON', () {
      const raw = '{"version":1,"files":['
          '{"p":"../escape.md"},'
          '{"p":"ok.md","f":"ok.md"},'
          '{"p":"moved.md","f":"../bad.md","c":true}'
          ']}';
      final decoded = PendingEdits.decode(raw);
      expect(decoded.items.map((e) => e.relativePath),
          <String>['ok.md', 'moved.md']);
      expect(decoded['ok.md']?.moveFrom, isNull);
      expect(decoded['moved.md']?.moveFrom, isNull);
      expect(decoded['moved.md']?.conflict, isTrue);
      expect(PendingEdits.decode('{bad').isEmpty, isTrue);
      expect(PendingEdits.tryDecode('{bad'), isNull);
      expect(PendingEdits.tryDecode('{"files":{}}'), isNull);
    });
  });

  group('MirrorStateStore', () {
    late Directory temp;

    setUp(() {
      temp = createTempDir('state_store');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('saves atomically and loads valid state', () async {
      final store = MirrorStateStore(temp);
      final manifest = MirrorManifest.empty()..record('a.md', 1, 2);
      final pending = PendingEdits.empty()
        ..put(const PendingEdit(relativePath: 'a.md'));
      await store.save(manifest, pending);
      final loaded = await store.load();
      expect(loaded.manifest.stampOf('a.md'), const MirrorStamp(1, 2));
      expect(loaded.pending.contains('a.md'), isTrue);
      expect(loaded.manifestCorrupt, isFalse);
      expect(loaded.pendingCorrupt, isFalse);
      final names = temp.listSync().map((e) => e.uri.pathSegments.last).toList()
        ..sort();
      expect(names, <String>[
        MirrorConfig.defaultManifestFileName,
        MirrorConfig.defaultPendingFileName,
      ]);
    });

    test('quarantines corrupt manifest and falls back to empty', () async {
      final manifestFile = File(
        '${temp.path}/${MirrorConfig.defaultManifestFileName}',
      );
      manifestFile.writeAsStringSync('{broken');
      final store = MirrorStateStore(temp);
      final loaded = await store.load();
      expect(loaded.manifestCorrupt, isTrue);
      expect(loaded.manifest.isEmpty, isTrue);
      expect(
          File('${manifestFile.path}.corrupt').readAsStringSync(), '{broken');
      await store.saveManifest(MirrorManifest.empty()..record('x.md', 1, 1));
      final reloaded = await store.load();
      expect(reloaded.manifestCorrupt, isFalse);
      expect(reloaded.manifest.contains('x.md'), isTrue);
    });

    test('quarantines corrupt pending queue', () async {
      final pendingFile = File(
        '${temp.path}/${MirrorConfig.defaultPendingFileName}',
      );
      pendingFile.writeAsStringSync('not-json');
      final store = MirrorStateStore(temp);
      final loaded = await store.load();
      expect(loaded.pendingCorrupt, isTrue);
      expect(loaded.pending.isEmpty, isTrue);
      expect(
          File('${pendingFile.path}.corrupt').readAsStringSync(), 'not-json');
    });
  });
}
