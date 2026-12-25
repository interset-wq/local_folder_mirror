import 'dart:convert';
import 'dart:io';

/// Writes files through a sibling temporary file followed by an atomic rename.
///
/// A crash while writing leaves the previous file intact and only a stray
/// temporary file that later writes can clean up. Used for both mirror content
/// and JSON state so partial writes never corrupt the manifest or pending
/// queue.
class AtomicFile {
  AtomicFile._();

  static int _counter = 0;

  static Future<void> writeBytes(String path, List<int> bytes) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final name =
        file.uri.pathSegments.isEmpty ? 'file' : file.uri.pathSegments.last;
    final temp = File(
      '${file.parent.path}${Platform.pathSeparator}'
      '.$name.tmp-${DateTime.now().microsecondsSinceEpoch}-${_counter++}',
    );
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } on Object {
      try {
        if (await temp.exists()) await temp.delete();
      } on Object {
        // Best-effort cleanup only.
      }
      rethrow;
    }
  }

  static Future<void> writeString(String path, String contents) =>
      writeBytes(path, utf8.encode(contents));
}
