import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

/// Smoke test proving the example consumes the published package without any
/// path/Git overrides: sync a temporary folder, edit a mirrored file, and
/// verify the write-back reaches the source.
void main() {
  test('published package syncs and writes back through public APIs', () async {
    final root = Directory.systemTemp.createTempSync('lfm_example_');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final sourceDir = Directory('${root.path}/source')
      ..createSync(recursive: true);
    final mirrorDir = Directory('${root.path}/mirror');
    File('${sourceDir.path}/note.md').writeAsStringSync('v1');

    final engine = MirrorEngine(mirrorDirectory: mirrorDir);
    final source = PathFolderSource(sourceDir.path);

    final report = await engine.sync(source);
    expect(report.sourceAvailable, isTrue);
    expect(report.copied, 1);
    expect(File('${mirrorDir.path}/note.md').readAsStringSync(), 'v1');

    final saved = await engine.saveEdit(source, 'note.md', 'v2'.codeUnits);
    expect(saved.mirrorOk, isTrue);
    expect(saved.sourceOk, isTrue);
    expect(saved.pending, isFalse);
    expect(File('${sourceDir.path}/note.md').readAsStringSync(), 'v2');
  });
}
