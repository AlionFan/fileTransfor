// Compatibility with Flutter 3.38.
// ignore_for_file: deprecated_member_use
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_relay/main.dart';
import 'package:file_relay/relay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PreviewRelay extends Relay {
  PreviewRelay() {
    ready = true;
    online = true;
    device = 'Ubuntu 工作站';
    baseUrl = 'https://relay.example.com';
    status = '已连接 · 每 3 秒同步';
    files = [
      RelayFile({
        'id': 'preview',
        'name': '旅行计划.pdf',
        'size': 2457600,
        'sha256': 'example',
        'device': '我的 Android',
        'expires': 1794585600.0,
      }),
    ];
    clipText = '下午的会议改到 15:30，资料已上传到中转站。';
    clipDevice = 'MacBook';
  }
  @override
  bool get signedIn => true;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> sync() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets(
    'Login requires HTTPS and does not enable clipboard automatically',
    (tester) async {
      await tester.pumpWidget(const RelayApp());
      await tester.pumpAndSettle();
      expect(find.text('登录并同步'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField).at(0),
        'http://example.com',
      );
      await tester.enterText(find.byType(TextField).at(1), 'admin');
      await tester.enterText(find.byType(TextField).at(2), 'password');
      await tester.tap(find.text('登录并同步'));
      await tester.pumpAndSettle();
      expect(find.textContaining('请输入 HTTPS'), findsOneWidget);
      expect(find.text('登录并同步'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final width in [390.0, 1100.0]) {
    testWidgets('Dashboard fits ${width.toInt()} px and clipboard is opt-in', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(home: RelayHome(controller: PreviewRelay())),
      );
      await tester.pumpAndSettle();
      expect(find.text('旅行计划.pdf'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final toggle = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
      expect(toggle.value, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final width in [480.0, 960.0]) {
    testWidgets(
      'Mac workspace keeps files and clipboard reachable at ${width.toInt()}',
      (tester) async {
        tester.view.physicalSize = Size(width, 680);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const channel = MethodChannel('file_relay/desktop_hub');
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        await tester.pumpWidget(
          MaterialApp(
            home: RelayHome(controller: PreviewRelay(), enableDesktopHub: true),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('旅行计划.pdf'), findsOneWidget);
        expect(find.byTooltip('下载 旅行计划.pdf'), findsOneWidget);
        await tester.tap(find.byTooltip('打开 HuB'));
        await tester.pumpAndSettle();
        expect(calls, contains('show'));

        await tester.tap(find.widgetWithText(TextButton, '剪贴板'));
        await tester.pumpAndSettle();
        expect(find.text('接收至本机剪贴板'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('Render desktop preview when requested', (tester) async {
    if (Platform.environment['RELAY_RENDER_PREVIEW'] != '1') return;
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final path = Platform.environment['RELAY_PREVIEW_FONT'];
    if (path != null) {
      final loader = FontLoader('Roboto')
        ..addFont(
          Future.value(ByteData.sublistView(File(path).readAsBytesSync())),
        );
      await loader.load();
    }
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xff286458),
            ),
            scaffoldBackgroundColor: const Color(0xfff6f8f7),
          ),
          home: RelayHome(controller: PreviewRelay()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final picture = await boundary.toImage();
      final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
      final output = File('../artifacts/desktop-preview.png');
      await output.parent.create(recursive: true);
      await output.writeAsBytes(bytes!.buffer.asUint8List());
      picture.dispose();
    });
    await tester.pumpWidget(const SizedBox());
  });
}
