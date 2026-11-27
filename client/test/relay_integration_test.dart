import 'dart:convert';
import 'dart:io';

import 'package:file_relay/relay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final server = Platform.environment['RELAY_TEST_URL'];
  test(
    'Real server: two devices transfer files and clipboard, logout revokes session',
    () async {
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final ubuntu = Relay();
      final android = Relay();
      final dir = await Directory.systemTemp.createTemp('relay-client-test-');
      try {
        await ubuntu.initialize();
        await ubuntu.login(
          server!,
          'integration',
          'integration-test-password',
          'Ubuntu test',
        );
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        await android.initialize();
        await android.login(
          server,
          'integration',
          'integration-test-password',
          'Android test',
        );
        final contents = utf8.encode('三端中转文件\n${'payload ' * 65536}');
        await ubuntu.upload(
          '测试文件.txt',
          contents.length,
          Stream.value(contents),
        );
        await android.sync();
        final file = android.files.singleWhere((e) => e.name == '测试文件.txt');
        expect(file.device, 'Ubuntu test');
        final destination = '${dir.path}/download.txt';
        await android.download(file, destination);
        expect(await File(destination).readAsBytes(), contents);
        final corrupt = RelayFile({
          'id': file.id,
          'name': file.name,
          'size': file.size,
          'sha256': 'invalid',
          'device': file.device,
          'expires': file.expires,
        });
        await expectLater(
          android.download(corrupt, '${dir.path}/bad.txt'),
          throwsA(isA<RelayError>()),
        );
        expect(await File('${dir.path}/bad.txt').exists(), isFalse);
        expect(dir.listSync().length, 1);
        await ubuntu.sendClipboard('来自 Ubuntu 的文本');
        await android.sync();
        expect(android.clipText, '来自 Ubuntu 的文本');
        await android.sendClipboard('来自 Android 的回复');
        await ubuntu.sync();
        expect(ubuntu.clipText, '来自 Android 的回复');
        await android.deleteFile(file);
        await ubuntu.sync();
        expect(ubuntu.files.where((e) => e.id == file.id), isEmpty);
        await android.logout();
        expect(android.signedIn, isFalse);
        await ubuntu.logout();
      } finally {
        ubuntu.dispose();
        android.dispose();
        await dir.delete(recursive: true);
      }
    },
    skip: server == null
        ? 'Set RELAY_TEST_URL to run against the local test server'
        : false,
  );
}
