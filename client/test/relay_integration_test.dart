import 'dart:convert';
import 'dart:io';

import 'package:file_relay/desktop_hub.dart';
import 'package:file_relay/relay.dart';
import 'package:flutter/services.dart';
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

  test(
    'HuB channel uploads files and an image, sends text and stages a download',
    () async {
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final relay = Relay();
      final hub = DesktopHub(relay);
      final temp = await Directory.systemTemp.createTemp('hub-test-');
      const channel = MethodChannel('file_relay/desktop_hub');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);

      Future<Object?> nativeCall(String method, [Object? arguments]) async {
        final data = channel.codec.encodeMethodCall(
          MethodCall(method, arguments),
        );
        final response = await messenger.handlePlatformMessage(
          channel.name,
          data,
          null,
        );
        return channel.codec.decodeEnvelope(response!);
      }

      try {
        await expectLater(
          nativeCall('sendText', 'unsigned session'),
          throwsA(isA<PlatformException>()),
        );
        await relay.initialize();
        await relay.login(
          server!,
          'integration',
          'integration-test-password',
          'Mac HuB integration',
        );
        await nativeCall('refresh');
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final file = await File(
          '${temp.path}/拖放-$stamp.txt',
        ).writeAsString('文件传输测试');
        final imageBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aP9sAAAAASUVORK5CYII=',
        );
        final image = await File(
          '${temp.path}/图片-$stamp.png',
        ).writeAsBytes(imageBytes);

        final result =
            await nativeCall('uploadFiles', [file.path, temp.path, image.path])
                as Map;
        expect(result['uploaded'], 2);
        expect(result['failures'], hasLength(1));
        await nativeCall('refresh');
        final received = relay.files.singleWhere(
          (file) => file.name == '图片-$stamp.png',
        );
        final verified = File(
          await nativeCall('download', received.id) as String,
        );
        try {
          expect(await verified.readAsBytes(), imageBytes);
        } finally {
          await verified.parent.delete(recursive: true);
        }
        await nativeCall('sendText', '从 HuB 发送的测试文本');
        await nativeCall('refresh');
        expect(relay.clipText, '从 HuB 发送的测试文本');

        await relay.deleteFile(received);
        await relay.deleteFile(
          relay.files.singleWhere((file) => file.name == '拖放-$stamp.txt'),
        );
        await relay.logout();
      } finally {
        hub.dispose();
        relay.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        await temp.delete(recursive: true);
      }
    },
    skip: server == null
        ? 'Set RELAY_TEST_URL to run against the local test server'
        : false,
  );
}
