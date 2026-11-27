import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class RelayError implements Exception {
  RelayError(this.message, [this.status = 0]);
  final String message;
  final int status;
  @override
  String toString() => message;
}

class RelayFile {
  RelayFile(Map<String, dynamic> json)
    : id = json['id'] as String,
      name = json['name'] as String,
      size = json['size'] as int,
      checksum = json['sha256'] as String,
      device = json['device'] as String,
      expires = (json['expires'] as num).toDouble();
  final String id, name, checksum, device;
  final int size;
  final double expires;
}

class Relay extends ChangeNotifier with WidgetsBindingObserver {
  final _storage = const FlutterSecureStorage(
    mOptions: MacOsOptions(
      accountName: 'cn.joybeat.fileRelay.sessions',
      usesDataProtectionKeychain: false,
    ),
  );
  final _http = http.Client();
  SharedPreferences? _prefs;
  String baseUrl = '', device = '', username = '';
  String? _token;
  bool ready = false, online = false, autoClipboard = false;
  bool _cycling = false, _disposed = false;
  int _generation = 0, clipVersion = 0, _appliedVersion = -1;
  String? clipText, clipDevice, _lastLocal;
  String status = '尚未连接', transferLabel = '';
  double? progress;
  int maxFileBytes = 0;
  List<RelayFile> files = [];
  Timer? _timer;
  http.Client? _transfer;
  bool get signedIn => _token != null;
  bool get transferring => _transfer != null;
  bool get _clipboardAvailable =>
      !Platform.isAndroid ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    WidgetsBinding.instance.addObserver(this);
    try {
      _prefs = await SharedPreferences.getInstance();
      baseUrl =
          _prefs!.getString('server') ?? 'https://filetransfor.joybeat.cn';
      username = _prefs!.getString('username') ?? 'admin';
      device =
          _prefs!.getString('device') ??
          '${Platform.localHostname}-${DateTime.now().millisecondsSinceEpoch}';
      await _prefs!.setString('device', device);
      autoClipboard = _prefs!.getBool('autoClipboard') ?? false;
      _token = await _storage.read(key: 'relay_token');
    } catch (e) {
      status = '无法读取安全存储：$e';
    }
    ready = true;
    _changed();
    if (signedIn) _start();
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: query);
  Map<String, String> get _headers => {'Authorization': 'Bearer $_token'};

  Future<Map<String, dynamic>> _json(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    final timeout = Duration(seconds: path.endsWith('/complete') ? 120 : 20);
    final request = http.Request(method, _uri(path));
    request.headers.addAll(_headers);
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final streamed = await _http.send(request).timeout(timeout);
    final response = await http.Response.fromStream(streamed).timeout(timeout);
    if (response.statusCode >= 400) {
      if (response.statusCode == 401 && signedIn) await _forget();
      var message = '服务器返回 ${response.statusCode}';
      try {
        message = jsonDecode(
          utf8.decode(response.bodyBytes),
        )['detail'].toString();
      } catch (_) {}
      throw RelayError(message, response.statusCode);
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<void> login(
    String server,
    String user,
    String password,
    String name,
  ) async {
    final uri = Uri.tryParse(server.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                ['localhost', '127.0.0.1', '::1'].contains(uri.host)))) {
      throw RelayError('请输入 HTTPS 服务器地址，例如 https://relay.example.com');
    }
    if (name.trim().isEmpty || name.length > 128) {
      throw RelayError('请输入设备名称（最多 128 字符）');
    }
    baseUrl = server.trim().replaceFirst(RegExp(r'/+$'), '');
    device = name.trim();
    username = user.trim();
    final data = await _json('POST', '/api/login', {
      'username': username,
      'password': password,
      'device': device,
    });
    final token = data['token'] as String;
    // Do not report a persistent session if the OS keychain is unavailable.
    await _storage.write(key: 'relay_token', value: token);
    await _prefs!.setString('server', baseUrl);
    await _prefs!.setString('device', device);
    await _prefs!.setString('username', username);
    _token = token;
    _start();
    _changed();
  }

  void _start() {
    _timer?.cancel();
    unawaited(sync());
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(sync()),
    );
  }

  Future<void> _forget() async {
    _generation++;
    _timer?.cancel();
    _transfer?.close();
    _transfer = null;
    _token = null;
    files = [];
    clipText = null;
    clipDevice = null;
    clipVersion = 0;
    _appliedVersion = -1;
    _lastLocal = null;
    online = false;
    status = '请重新登录';
    await _storage.delete(key: 'relay_token');
    _changed();
  }

  Future<void> logout() async {
    // Keep the local token if revocation fails, so logout can be retried.
    await _json('POST', '/api/logout');
    await _forget();
  }

  Future<void> setAutoClipboard(bool value) async {
    autoClipboard = value;
    _appliedVersion = -1;
    _lastLocal = null;
    await _prefs!.setBool('autoClipboard', value);
    _changed();
    await sync();
  }

  Future<void> sync() async {
    if (!signedIn || _cycling || _disposed) return;
    _cycling = true;
    final generation = _generation;
    try {
      final snapshot = await _json('GET', '/api/sync');
      if (!signedIn || generation != _generation) return;
      files = (snapshot['files'] as List)
          .map((e) => RelayFile(e as Map<String, dynamic>))
          .toList();
      maxFileBytes = snapshot['max_file_bytes'] as int;
      final clip = snapshot['clipboard'] as Map<String, dynamic>;
      clipVersion = clip['version'] as int;
      clipText = clip['text'] as String?;
      clipDevice = clip['device'] as String?;
      online = true;
      status = '已连接 · 每 3 秒同步';
      if (autoClipboard && _clipboardAvailable) {
        if (_appliedVersion != clipVersion) {
          if (clipText != null) {
            await Clipboard.setData(ClipboardData(text: clipText!));
            _lastLocal = clipText;
          }
          _appliedVersion = clipVersion;
        }
        final local = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        if (local != null && _lastLocal != null && local != _lastLocal) {
          await sendClipboard(local);
        }
        _lastLocal = local;
      }
    } catch (e) {
      online = false;
      status = '同步未完成，将自动重试：$e';
    } finally {
      _cycling = false;
      _changed();
    }
  }

  Future<void> sendClipboard(String text) async {
    if (text.runes.length > 100000) throw RelayError('剪贴板最多支持 100000 字符');
    try {
      final result = await _json('PUT', '/api/clipboard', {
        'text': text,
        'device': device,
        'expected_version': clipVersion,
      });
      clipVersion = result['version'] as int;
      _appliedVersion = clipVersion;
      clipText = text;
      clipDevice = device;
      _lastLocal = text;
      _changed();
    } on RelayError catch (e) {
      if (e.status == 409) {
        _appliedVersion = -1;
        if (!_cycling) await sync();
        throw RelayError('其他设备已更新剪贴板，请查看最新内容后重试');
      }
      rethrow;
    }
  }

  Future<void> copyRemote() async {
    if (clipText == null) throw RelayError('服务器暂无剪贴板内容');
    await Clipboard.setData(ClipboardData(text: clipText!));
    _lastLocal = clipText;
    _appliedVersion = clipVersion;
  }

  Future<void> deleteFile(RelayFile file) async {
    await _json('DELETE', '/api/files/${file.id}');
    files.removeWhere((e) => e.id == file.id);
    _changed();
  }

  Future<void> _checkResponse(http.StreamedResponse response) async {
    if (response.statusCode < 400) return;
    final body = await response.stream.bytesToString();
    if (response.statusCode == 401) await _forget();
    String message = '传输失败 (${response.statusCode})';
    try {
      message = jsonDecode(body)['detail'].toString();
    } catch (_) {}
    throw RelayError(message, response.statusCode);
  }

  Future<void> upload(String name, int size, Stream<List<int>> stream) async {
    if (transferring) throw RelayError('请等待当前传输完成');
    if (maxFileBytes > 0 && size > maxFileBytes) {
      throw RelayError('文件超过服务器大小限制');
    }
    final client = http.Client();
    _transfer = client;
    transferLabel = '正在上传 $name';
    progress = 0;
    _changed();
    String? id;
    var sent = 0;
    try {
      final start = await _json('POST', '/api/uploads', {
        'name': name,
        'size': size,
      });
      id = start['id'] as String;
      final chunkSize = start['chunk_bytes'] as int;
      var buffer = BytesBuilder(copy: false);
      Future<void> sendChunk(List<int> bytes) async {
        final request = http.Request(
          'PUT',
          _uri('/api/uploads/$id', {'offset': '$sent'}),
        );
        request.headers.addAll(_headers);
        request.headers['Content-Type'] = 'application/octet-stream';
        request.bodyBytes = bytes;
        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 55));
        await _checkResponse(response);
        final body = await response.stream.bytesToString();
        sent = (jsonDecode(body) as Map<String, dynamic>)['offset'] as int;
        progress = size == 0 ? 1 : sent / size;
        _changed();
      }

      await for (final data in stream) {
        final view = data is Uint8List ? data : Uint8List.fromList(data);
        var offset = 0;
        while (offset < data.length) {
          final count = (chunkSize - buffer.length).clamp(
            0,
            data.length - offset,
          );
          buffer.add(Uint8List.sublistView(view, offset, offset + count));
          offset += count;
          if (buffer.length == chunkSize) {
            await sendChunk(buffer.takeBytes());
            buffer = BytesBuilder(copy: false);
          }
        }
      }
      if (buffer.isNotEmpty) await sendChunk(buffer.takeBytes());
      await _json('POST', '/api/uploads/$id/complete');
      id = null;
      await sync();
    } finally {
      if (id != null && signedIn) {
        try {
          await _json('DELETE', '/api/uploads/$id');
        } catch (_) {}
      }
      client.close();
      if (identical(_transfer, client)) _transfer = null;
      progress = null;
      _changed();
    }
  }

  Future<void> download(RelayFile file, String destination) async {
    if (transferring) throw RelayError('请等待当前传输完成');
    final target = File(destination);
    // A verified staging file is renamed only after the full transfer succeeds.
    final part = File(
      '$destination.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    final client = http.Client();
    _transfer = client;
    transferLabel = '正在下载 ${file.name}';
    progress = 0;
    _changed();
    IOSink? sink;
    try {
      final request = http.Request('GET', _uri('/api/files/${file.id}'));
      request.headers.addAll(_headers);
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      await _checkResponse(response);
      sink = part.openWrite();
      var received = 0;
      await sink.addStream(
        response.stream.timeout(const Duration(seconds: 60)).map((chunk) {
          received += chunk.length;
          progress = file.size == 0 ? 1 : received / file.size;
          _changed();
          return chunk;
        }),
      );
      await sink.close();
      sink = null;
      if (received != file.size ||
          (await sha256.bind(part.openRead()).first).toString() !=
              file.checksum) {
        throw RelayError('文件校验失败，请重新下载');
      }
      if (await target.exists()) throw RelayError('目标文件已存在，请选择其他名称');
      await part.rename(destination);
    } finally {
      await sink?.close();
      if (await part.exists()) await part.delete();
      client.close();
      if (identical(_transfer, client)) _transfer = null;
      progress = null;
      _changed();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(sync());
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _http.close();
    _transfer?.close();
    super.dispose();
  }
}
