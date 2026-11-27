// Compatibility with Flutter 3.38.
// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:file_relay/main.dart';
import 'package:file_relay/relay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android login, real file upload/download, system clipboard and logout',
    (tester) async {
      final relay = Relay();
      await tester.pumpWidget(MaterialApp(home: RelayHome(controller: relay)));
      Future<void> waitFor(bool Function() condition) async {
        final deadline = DateTime.now().add(const Duration(seconds: 45));
        while (!condition()) {
          if (DateTime.now().isAfter(deadline)) {
            fail('Timed out waiting for Android UI');
          }
          await tester.pump(const Duration(milliseconds: 200));
        }
        await tester.pumpAndSettle();
      }

      await waitFor(() => relay.ready);
      if (relay.signedIn) {
        await relay.logout();
        await tester.pumpAndSettle();
      }
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'http://127.0.0.1:18947');
      await tester.enterText(fields.at(1), 'integration');
      await tester.enterText(fields.at(2), 'integration-test-password');
      await tester.enterText(fields.at(3), 'Android 15 模拟器');
      await tester.ensureVisible(find.text('登录并同步'));
      await tester.tap(find.text('登录并同步'));
      await waitFor(() => relay.signedIn && relay.online);
      expect(find.text('我的设备中转站'), findsOneWidget);
      final data = utf8.encode('Android native transfer ${'data ' * 100000}');
      await relay.upload(
        'Android-native-verification.txt',
        data.length,
        Stream.value(data),
      );
      await relay.sync();
      final file = relay.files.singleWhere(
        (f) => f.name == 'Android-native-verification.txt',
      );
      final root = await getApplicationDocumentsDirectory();
      final destination = File('${root.path}/android-test-download.txt');
      if (await destination.exists()) await destination.delete();
      await relay.download(file, destination.path);
      expect(await destination.readAsBytes(), data);
      await relay.sendClipboard('来自真实 Android 系统的文本');
      await relay.copyRemote();
      expect(
        (await Clipboard.getData(Clipboard.kTextPlain))?.text,
        '来自真实 Android 系统的文本',
      );
      await relay.deleteFile(file);
      await destination.delete();
      await relay.logout();
      await tester.pumpAndSettle();
      expect(find.text('登录并同步'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
