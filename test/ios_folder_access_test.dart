import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';

import 'test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late List<MethodCall> calls;

  setUp(() {
    temp = createTempDir('ios_channel');
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(IosFolderAccess.channelDefault, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'pickFolder':
          return <String, Object?>{
            'path': '${temp.path}/Picked',
            'name': 'Picked',
            'bookmark': 'Ym9va21hcms=',
          };
        case 'startAccess':
          final args = (call.arguments as Map).cast<String, Object?>();
          if (args['bookmark'] == 'missing') return null;
          if (args['bookmark'] == 'throw') {
            throw PlatformException(code: 'boom');
          }
          return <String, Object?>{
            'path': '${temp.path}/Moved',
            'bookmark': 'cmVuZXdlZA==',
          };
        case 'stopAccess':
        case 'release':
          return null;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(IosFolderAccess.channelDefault, null);
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('ios access uses local_folder_mirror channel contract', () async {
    const access = IosFolderAccess();
    final picked = await access.pickFolder();
    expect(picked, isNotNull);
    expect(picked!.uri, '${temp.path}/Picked');
    expect(picked.name, 'Picked');
    expect(picked.bookmark, 'Ym9va21hcms=');
    expect(calls.single.method, 'pickFolder');

    final moved = Directory('${temp.path}/Moved')..createSync();
    writeTextFile('${moved.path}/a.md', 'moved-content');
    const folder = LocalFolderGrant(
      uri: '/old/Picked',
      name: 'Picked',
      bookmark: 'Ym9va21hcms=',
    );
    final session = await access.open(folder);
    expect(session, isNotNull);
    expect(session!.grant.uri, '${temp.path}/Moved');
    expect(session.grant.bookmark, 'cmVuZXdlZA==');
    expect(session.grant.name, 'Picked');
    expect(
      utf8.decode(await session.source.readBytes('a.md')),
      'moved-content',
    );
    final startCall = calls.firstWhere((call) => call.method == 'startAccess');
    expect((startCall.arguments as Map)['name'], 'Picked');
    expect((startCall.arguments as Map)['bookmark'], 'Ym9va21hcms=');

    await session.close();
    final stopCall = calls.firstWhere((call) => call.method == 'stopAccess');
    expect((stopCall.arguments as Map)['path'], '${temp.path}/Moved');

    await access.release(folder);
    final releaseCall = calls.firstWhere((call) => call.method == 'release');
    expect((releaseCall.arguments as Map)['name'], 'Picked');
  });

  test('ios open returns null for revoked or failing startAccess', () async {
    const access = IosFolderAccess();
    const invalid = LocalFolderGrant(
      uri: '/x',
      name: 'x',
      bookmark: 'missing',
    );
    expect(await access.open(invalid), isNull);

    const throwing = LocalFolderGrant(
      uri: '/x',
      name: 'x',
      bookmark: 'throw',
    );
    expect(await access.open(throwing), isNull);
  });
}
