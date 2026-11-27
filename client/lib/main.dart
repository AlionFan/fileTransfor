// Keep compatibility with Flutter 3.38; newer Flutter forwards this import.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'desktop_hub.dart';
import 'relay.dart';

part 'mac_workspace.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(RelayApp(enableDesktopHub: Platform.isMacOS));
}

class RelayApp extends StatelessWidget {
  const RelayApp({super.key, this.enableDesktopHub = false});
  final bool enableDesktopHub;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'FileRelay',
    debugShowCheckedModeBanner: false,
    theme: enableDesktopHub
        ? _macTheme(Brightness.light)
        : ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xff286458),
            ),
            scaffoldBackgroundColor: const Color(0xfff6f8f7),
            inputDecorationTheme: const InputDecorationTheme(
              border: OutlineInputBorder(),
            ),
            useMaterial3: true,
          ),
    darkTheme: enableDesktopHub ? _macTheme(Brightness.dark) : null,
    home: RelayHome(enableDesktopHub: enableDesktopHub),
  );
}

class RelayHome extends StatefulWidget {
  const RelayHome({super.key, this.controller, this.enableDesktopHub = false});
  final Relay? controller;
  final bool enableDesktopHub;
  @override
  State<RelayHome> createState() => _RelayHomeState();
}

class _RelayHomeState extends State<RelayHome> {
  late final relay = widget.controller ?? Relay();
  final server = TextEditingController();
  final user = TextEditingController();
  final password = TextEditingController();
  final device = TextEditingController();
  final clipboard = TextEditingController();
  DesktopHub? desktopHub;
  bool busy = false;
  bool showMacClipboard = false;

  @override
  void initState() {
    super.initState();
    relay.addListener(_update);
    if (widget.enableDesktopHub) desktopHub = DesktopHub(relay);
    unawaited(
      relay.initialize().then((_) {
        if (!mounted) return;
        server.text = relay.baseUrl;
        user.text = relay.username;
        device.text = relay.device;
      }),
    );
  }

  void _update() {
    if (mounted) setState(() {});
  }

  void updateMacDestination(bool isClipboard) {
    setState(() => showMacClipboard = isClipboard);
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> action(Future<void> Function() run) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await run();
    } catch (e) {
      message(e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> upload() async {
    final file = await FilePicker.pickFile();
    if (file == null) return;
    final size = await file.length();
    if (size == null) throw RelayError('无法确定文件大小');
    await relay.upload(file.name, size, file.readAsByteStream());
    message('上传完成，服务器保留 24 小时');
  }

  Future<void> download(RelayFile file) async {
    String destination;
    if (Platform.isAndroid) {
      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory('${dir.path}/received/${file.id}');
      await folder.create(recursive: true);
      destination = '${folder.path}/${file.name}';
      if (await File(destination).exists()) {
        // A previous verified download is available for export again.
        await exportAndroid(destination, file.name);
        return;
      }
    } else {
      final location = await getSaveLocation(suggestedName: file.name);
      if (location == null) return;
      destination = location.path;
      if (await File(destination).exists()) {
        throw RelayError('请使用新的文件名，避免覆盖已有文件');
      }
    }
    await relay.download(file, destination);
    message('文件已下载并通过 SHA-256 校验');
    if (Platform.isAndroid) {
      await exportAndroid(destination, file.name);
    }
  }

  Future<void> exportAndroid(String path, String name) async {
    if (!mounted) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('保存到文件'),
              subtitle: const Text('选择下载目录或其他文件夹'),
              onTap: () => Navigator.pop(context, 'save'),
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('分享到其他应用'),
              onTap: () => Navigator.pop(context, 'share'),
            ),
          ],
        ),
      ),
    );
    if (choice == 'save') {
      final saved = await const MethodChannel(
        'file_relay/export',
      ).invokeMethod<bool>('save', {'path': path, 'name': name});
      if (saved == true) message('文件已保存到选择的目录');
    } else if (choice == 'share') {
      await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
    }
  }

  Future<void> deleteFile(RelayFile file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除服务器文件？'),
        content: Text('“${file.name}”将从服务器删除，其他设备将无法再下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) await relay.deleteFile(file);
  }

  @override
  void dispose() {
    desktopHub?.dispose();
    relay.removeListener(_update);
    relay.dispose();
    for (final controller in [server, user, password, device, clipboard]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.enableDesktopHub) return macWindow();
    return Scaffold(
      appBar: AppBar(
        title: const Text('FileRelay'),
        actions: relay.signedIn
            ? [
                IconButton(
                  tooltip: '立即同步',
                  onPressed: busy ? null : relay.sync,
                  icon: const Icon(Icons.sync),
                ),
                IconButton(
                  tooltip: '退出登录',
                  onPressed: busy ? null : () => action(relay.logout),
                  icon: const Icon(Icons.logout),
                ),
                const SizedBox(width: 12),
              ]
            : null,
      ),
      body: !relay.ready
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: relay.signedIn ? dashboard() : loginForm(),
              ),
            ),
    );
  }

  Widget loginForm() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.enableDesktopHub)
              Center(child: _macMark(context, size: 56))
            else
              const Icon(Icons.devices, size: 56, color: Color(0xff286458)),
            const SizedBox(height: 20),
            Text(
              widget.enableDesktopHub ? '连接 FileRelay' : '让文件在设备间流动',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            const Text('连接你的私人服务器，登录后同步文件和文本剪贴板。', textAlign: TextAlign.center),
            const SizedBox(height: 28),
            TextField(
              controller: server,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '服务器地址',
                hintText: 'https://relay.example.com',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: user,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '用户名'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: password,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '密码'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: device,
              decoration: const InputDecoration(labelText: '这台设备的名称'),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: busy
                  ? null
                  : () => action(() async {
                      await relay.login(
                        server.text,
                        user.text,
                        password.text,
                        device.text,
                      );
                      password.clear();
                    }),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(busy ? '正在连接…' : '登录并同步'),
              ),
            ),
            const SizedBox(height: 16),
            Text(relay.status, textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );

  Widget dashboard() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 16,
        runSpacing: 12,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '我的设备中转站',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 8),
              Text('${relay.device} · ${relay.baseUrl}'),
            ],
          ),
          FilledButton.icon(
            onPressed: busy ? null : () => action(upload),
            icon: const Icon(Icons.upload_file),
            label: const Text('上传文件'),
          ),
        ],
      ),
      const SizedBox(height: 20),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            relay.online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
            color: relay.online ? const Color(0xff286458) : Colors.orange,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(relay.status)),
        ],
      ),
      if (relay.transferring) ...[
        const SizedBox(height: 16),
        Text(relay.transferLabel),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: relay.progress?.clamp(0, 1)),
      ],
      const SizedBox(height: 28),
      LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 800) {
            return Column(
              children: [
                filesPanel(),
                const SizedBox(height: 20),
                clipboardPanel(),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: filesPanel()),
              const SizedBox(width: 20),
              Expanded(flex: 2, child: clipboardPanel()),
            ],
          );
        },
      ),
    ],
  );

  Widget panel(String title, String subtitle, List<Widget> children) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 6),
          Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    ),
  );

  String sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  String expiryLabel(double seconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(
      (seconds * 1000).round(),
    ).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${date.month}/${date.day} ${two(date.hour)}:${two(date.minute)} 到期';
  }

  Widget filesPanel() => panel(
    '临时文件 · ${relay.files.length}',
    '上传成功后保留 24 小时，到期自动删除。下载到本机的副本会保留。',
    [
      if (relay.files.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 36),
          child: Column(
            children: [
              Icon(Icons.folder_open, size: 42, color: Colors.grey),
              SizedBox(height: 12),
              Text('还没有文件，上传后即可在其他设备看到。', textAlign: TextAlign.center),
            ],
          ),
        ),
      for (final file in relay.files)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Icon(Icons.insert_drive_file_outlined),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${sizeLabel(file.size)} · ${file.device}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    Text(
                      expiryLabel(file.expires),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: Platform.isAndroid ? '下载并导出' : '下载',
                onPressed: busy ? null : () => action(() => download(file)),
                icon: const Icon(Icons.download_outlined),
              ),
              IconButton(
                tooltip: '删除服务器文件',
                onPressed: busy ? null : () => action(() => deleteFile(file)),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
        ),
    ],
  );

  Widget clipboardPanel() => panel('文本剪贴板', '只同步最新一条文本，服务器保留 24 小时。', [
    SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: const Text('自动同步剪贴板'),
      subtitle: Text(Platform.isAndroid ? '应用在前台时读取与接收' : '应用运行时读取与接收'),
      value: relay.autoClipboard,
      onChanged: busy
          ? null
          : (value) => action(() => relay.setAutoClipboard(value)),
    ),
    const Text('开启后，复制的文本会上传至私人服务器；远端最新文本会写入本机剪贴板。'),
    const SizedBox(height: 20),
    Text(
      relay.clipText == null ? '服务器暂无文本' : '来自 ${relay.clipDevice}',
      style: Theme.of(context).textTheme.labelLarge,
    ),
    const SizedBox(height: 8),
    Container(
      constraints: const BoxConstraints(maxHeight: 200),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: widget.enableDesktopHub
            ? Theme.of(context).colorScheme.surfaceContainerLow
            : const Color(0xffeef3f1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        child: SelectableText(relay.clipText ?? '—'),
      ),
    ),
    const SizedBox(height: 8),
    OutlinedButton.icon(
      onPressed: busy || relay.clipText == null
          ? null
          : () => action(() async {
              await relay.copyRemote();
              message('已复制到本机剪贴板');
            }),
      icon: const Icon(Icons.content_copy),
      label: const Text('接收至本机剪贴板'),
    ),
    const SizedBox(height: 20),
    TextField(
      controller: clipboard,
      minLines: 3,
      maxLines: 6,
      decoration: const InputDecoration(
        labelText: '发送文本',
        hintText: '输入文字，或从本机剪贴板读取',
      ),
    ),
    const SizedBox(height: 12),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton(
          onPressed: busy
              ? null
              : () => action(() async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  clipboard.text = data?.text ?? '';
                }),
          child: const Text('读取本机剪贴板'),
        ),
        FilledButton(
          onPressed: busy
              ? null
              : () => action(() async {
                  await relay.sendClipboard(clipboard.text);
                  message('文本已同步至服务器');
                }),
          child: const Text('发送'),
        ),
      ],
    ),
  ]);
}
