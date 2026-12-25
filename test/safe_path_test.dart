import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

void main() {
  group('SafePath.tryNormalizeRelative', () {
    test('normalizes valid relative paths', () {
      expect(SafePath.tryNormalizeRelative('notes/a.md'), 'notes/a.md');
      expect(SafePath.tryNormalizeRelative('notes\\a.md'), 'notes/a.md');
      expect(SafePath.tryNormalizeRelative('a/b/c.txt'), 'a/b/c.txt');
      expect(SafePath.tryNormalizeRelative('.obsidian/app.json'),
          '.obsidian/app.json');
      expect(SafePath.tryNormalizeRelative('with space.md'), 'with space.md');
    });

    test('rejects traversal and absolute paths', () {
      expect(SafePath.tryNormalizeRelative(''), isNull);
      expect(SafePath.tryNormalizeRelative('/etc/passwd'), isNull);
      expect(SafePath.tryNormalizeRelative(r'C:\Windows\x'), isNull);
      expect(SafePath.tryNormalizeRelative('../x.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a/../../x.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a/../b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('./a.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a/./b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a//b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a/'), isNull);
    });

    test('rejects invalid, hidden-state and oversized segments', () {
      expect(SafePath.tryNormalizeRelative('a:b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a*b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a?b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a\u0000b.md'), isNull);
      expect(SafePath.tryNormalizeRelative('a\u001fb.md'), isNull);
      expect(SafePath.tryNormalizeRelative('trailingdot.'), isNull);
      expect(SafePath.tryNormalizeRelative('trailingspace '), isNull);
      expect(SafePath.tryNormalizeRelative('${'a' * 256}.md'), isNull);
    });

    test('normalizeRelative throws InvalidPathException', () {
      expect(
        () => SafePath.normalizeRelative('../escape'),
        throwsA(isA<InvalidPathException>()),
      );
    });

    test('detects hidden paths', () {
      expect(SafePath.isHidden('.git/config'), isTrue);
      expect(SafePath.isHidden('a/.hidden/file.md'), isTrue);
      expect(SafePath.isHidden('a/visible.md'), isFalse);
    });
  });

  group('SafePath containment', () {
    late Directory rootTemp;
    late Directory outsideTemp;
    late Directory root;

    setUp(() {
      rootTemp = createTempDir('safe_root');
      outsideTemp = createTempDir('safe_outside');
      root = Directory('${rootTemp.path}/root')..createSync();
    });

    tearDown(() {
      if (rootTemp.existsSync()) rootTemp.deleteSync(recursive: true);
      if (outsideTemp.existsSync()) outsideTemp.deleteSync(recursive: true);
    });

    test('resolveWithin rejects symlinked file and directory components', () {
      final outsideFile = File('${outsideTemp.path}/secret.txt')
        ..writeAsStringSync('secret');
      Link('${root.path}/file-link').createSync(outsideFile.path);
      Link('${root.path}/dir-link').createSync(outsideTemp.path);

      expect(
        () => SafePath.resolveWithin(root.path, 'file-link'),
        throwsA(isA<UnsafePathException>()),
      );
      expect(
        () => SafePath.resolveWithin(root.path, 'dir-link/secret.txt'),
        throwsA(isA<UnsafePathException>()),
      );
      expect(
        SafePath.resolveWithin(root.path, 'normal/deep/file.md'),
        '${root.path}/normal/deep/file.md',
      );
    });

    test('ensureParentWithin creates real directories and refuses symlinks',
        () {
      SafePath.ensureParentWithin(root.path, 'a/b/c.md');
      expect(Directory('${root.path}/a/b').existsSync(), isTrue);
      writeTextFile('${root.path}/a/file.md', 'x');
      expect(
        () => SafePath.ensureParentWithin(root.path, 'a/file.md/child.md'),
        throwsA(isA<InvalidPathException>()),
      );
      Link('${root.path}/escape').createSync(outsideTemp.path);
      expect(
        () => SafePath.ensureParentWithin(root.path, 'escape/child.md'),
        throwsA(isA<UnsafePathException>()),
      );
      expect(File('${outsideTemp.path}/child.md').existsSync(), isFalse);
    });

    test('resolveWithin rejects intermediate non-directory', () {
      writeTextFile('${root.path}/file.md', 'x');
      expect(
        () => SafePath.resolveWithin(root.path, 'file.md/child.md'),
        throwsA(isA<InvalidPathException>()),
      );
    });
  });
}
