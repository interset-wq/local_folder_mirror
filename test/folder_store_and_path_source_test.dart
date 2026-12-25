import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

void main() {
  group('LocalFolderGrant', () {
    test('round-trips JSON with and without bookmark', () {
      const android = LocalFolderGrant(uri: 'content://tree/1', name: 'Notes');
      expect(LocalFolderGrant.fromJson(android.toJson()), android);
      const ios = LocalFolderGrant(
        uri: '/private/var/mobile/Notes',
        name: 'Notes',
        bookmark: 'Ym9va21hcms=',
      );
      expect(LocalFolderGrant.fromJson(ios.toJson()), ios);
      expect(LocalFolderGrant.fromJson(const <String, Object>{}), isNull);
      expect(
        LocalFolderGrant.fromJson(
            const <String, Object>{'uri': 1, 'name': 'x'}),
        isNull,
      );
    });
  });

  group('FolderStore', () {
    late Directory temp;

    setUp(() {
      temp = createTempDir('folder_store');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('MemoryFolderStore keeps a copy', () async {
      final store = MemoryFolderStore();
      const grant = LocalFolderGrant(uri: '/a', name: 'a');
      await store.save(<LocalFolderGrant>[grant]);
      expect(await store.load(), <LocalFolderGrant>[grant]);
    });

    test('JsonFileFolderStore persists atomically and reloads', () async {
      final file = File('${temp.path}/folders.json');
      final store = JsonFileFolderStore(file);
      expect(await store.load(), isEmpty);
      const one = LocalFolderGrant(uri: '/one', name: 'one');
      const two = LocalFolderGrant(uri: '/two', name: 'two', bookmark: 'b64');
      await store.save(<LocalFolderGrant>[one, two]);
      expect(file.existsSync(), isTrue);
      final reloaded = await JsonFileFolderStore(file).load();
      expect(reloaded, <LocalFolderGrant>[one, two]);
      expect(
        temp.listSync().map((e) => e.uri.pathSegments.last),
        <String>['folders.json'],
      );
    });

    test('corrupt store falls back to empty and quarantines raw data',
        () async {
      final file = File('${temp.path}/folders.json')
        ..writeAsStringSync('{oops');
      final store = JsonFileFolderStore(file);
      expect(await store.load(), isEmpty);
      expect(File('${file.path}.corrupt').readAsStringSync(), '{oops');
      await store.save(const <LocalFolderGrant>[
        LocalFolderGrant(uri: '/ok', name: 'ok'),
      ]);
      expect((await store.load()).length, 1);
    });

    test('skips malformed entries inside a valid envelope', () async {
      final file = File('${temp.path}/folders.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object>{
            'version': 1,
            'folders': <Object>[
              <String, Object>{'uri': '/good', 'name': 'good'},
              <String, Object>{'uri': '', 'name': 'bad'},
              'nope',
            ],
          }),
        );
      final loaded = await JsonFileFolderStore(file).load();
      expect(loaded.map((f) => f.uri), <String>['/good']);
    });
  });

  group('PathFolderSource', () {
    late Directory temp;
    late Directory root;
    late Directory outside;
    late PathFolderSource source;

    setUp(() {
      temp = createTempDir('path_source');
      root = Directory('${temp.path}/root')..createSync();
      outside = Directory('${temp.path}/outside')..createSync();
      source = PathFolderSource(root.path);
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('lists regular files recursively with normalized paths', () async {
      writeTextFile('${root.path}/a.md', 'a');
      writeTextFile('${root.path}/sub/deep/b.txt', 'bb');
      writeTextFile('${root.path}/bad:name.txt', 'skip me');
      final outsideFile = File('${outside.path}/secret.txt')
        ..writeAsStringSync('secret');
      Link('${root.path}/link.txt').createSync(outsideFile.path);
      Link('${root.path}/linked-dir').createSync(outside.path);

      final files = await source.list();
      expect(
        files.map((f) => f.relativePath).toList()..sort(),
        <String>['a.md', 'sub/deep/b.txt'],
      );
      final b = files.firstWhere((f) => f.relativePath == 'sub/deep/b.txt');
      expect(b.size, 2);
      expect(b.stamp.size, 2);
    });

    test('stamp/read/write/rename/delete round trip', () async {
      expect(await source.stamp('missing.md'), isNull);
      expect(
        await source.writeBytes('new.md', utf8.encode('hello')),
        isTrue,
      );
      expect(readTextFile('${root.path}/new.md'), 'hello');
      final stamp = await source.stamp('new.md');
      expect(stamp?.size, 5);
      expect(utf8.decode(await source.readBytes('new.md')), 'hello');

      expect(
        await source.writeBytes('new.md', utf8.encode('x'), overwrite: false),
        isFalse,
      );
      expect(readTextFile('${root.path}/new.md'), 'hello');

      expect(await source.writeBytes('new.md', utf8.encode('bye')), isTrue);
      expect(readTextFile('${root.path}/new.md'), 'bye');

      expect(await source.rename('new.md', 'nested/moved.md'), isTrue);
      expect(exists('${root.path}/new.md'), isFalse);
      expect(readTextFile('${root.path}/nested/moved.md'), 'bye');
      expect(await source.rename('nested/moved.md', 'nested/moved.md'), isTrue);

      expect(await source.delete('nested/moved.md'), isTrue);
      expect(exists('${root.path}/nested/moved.md'), isFalse);
      expect(await source.delete('nested/moved.md'), isFalse);
    });

    test('refuses traversal and symlink paths', () async {
      writeTextFile('${outside.path}/outside.txt', 'outside');
      Link('${root.path}/link-dir').createSync(outside.path);
      Link('${root.path}/link-file').createSync('${outside.path}/outside.txt');

      await expectLater(
        source.readBytes('../outside/outside.txt'),
        throwsA(isA<InvalidPathException>()),
      );
      await expectLater(
        source.readBytes('link-dir/outside.txt'),
        throwsA(isA<UnsafePathException>()),
      );
      expect(
        await source.writeBytes('../outside/hacked.txt', utf8.encode('bad')),
        isFalse,
      );
      expect(
        await source.writeBytes('link-dir/hacked.txt', utf8.encode('bad')),
        isFalse,
      );
      expect(exists('${outside.path}/hacked.txt'), isFalse);
      expect(
        await source.writeBytes('link-file', utf8.encode('bad')),
        isFalse,
      );
      expect(readTextFile('${outside.path}/outside.txt'), 'outside');
      expect(await source.delete('link-dir/outside.txt'), isFalse);
      expect(exists('${outside.path}/outside.txt'), isTrue);
    });

    test('fails gracefully when root is missing', () async {
      root.deleteSync(recursive: true);
      await expectLater(
          source.list(), throwsA(isA<SourceUnavailableException>()));
      expect(await source.stamp('a.md'), isNull);
      await expectLater(
        source.readBytes('a.md'),
        throwsA(isA<SourceUnavailableException>()),
      );
      expect(await source.writeBytes('a.md', utf8.encode('x')), isFalse);
      expect(await source.rename('a.md', 'b.md'), isFalse);
      expect(await source.delete('a.md'), isFalse);
      expect(root.existsSync(), isFalse);
    });

    test('rename refuses existing destination and missing source', () async {
      writeTextFile('${root.path}/a.md', 'a');
      writeTextFile('${root.path}/b.md', 'b');
      expect(await source.rename('a.md', 'b.md'), isFalse);
      expect(readTextFile('${root.path}/b.md'), 'b');
      expect(await source.rename('missing.md', 'c.md'), isFalse);
      expect(await source.rename('a.md', '../escape.md'), isFalse);
    });
  });
}
