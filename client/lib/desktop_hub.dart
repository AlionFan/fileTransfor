import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'relay.dart';

/// Connects the native desktop panel to the same session as the main window.
class DesktopHub {
  DesktopHub(this.relay) {
    _channel.setMethodCallHandler(_handle);
    relay.addListener(_scheduleSnapshot);
    _scheduleSnapshot();
  }

  static const _channel = MethodChannel('file_relay/desktop_hub');
  final Relay relay;
  Timer? _pendingSnapshot;

  Future<void> show() => _channel.invokeMethod<void>('show');

  void _scheduleSnapshot() {
    _pendingSnapshot ??= Timer(const Duration(milliseconds: 80), () {
      _pendingSnapshot = null;
      unawaited(
        _channel.invokeMethod<void>('snapshot', {
          'ready': relay.ready,
          'signedIn': relay.signedIn,
          'online': relay.online,
          'transferring': relay.transferring,
          'transferLabel': relay.transferLabel,
          'progress': relay.progress,
          'status': relay.status,
          'clipText': relay.clipText,
          'clipDevice': relay.clipDevice,
          'files': [
            for (final file in relay.files)
              {
                'id': file.id,
                'name': file.name,
                'size': file.size,
                'device': file.device,
                'expires': file.expires,
              },
          ],
        }),
      );
    });
  }

  Future<Object?> _handle(MethodCall call) async {
    try {
      if (call.method == 'refresh') {
        await relay.sync();
        return null;
      }
      if (!relay.signedIn) throw RelayError('请先登录 FileRelay');
      switch (call.method) {
        case 'uploadFiles':
          return await _upload((call.arguments as List).cast<String>());
        case 'sendText':
          final text = call.arguments as String;
          if (text.isEmpty) throw RelayError('没有可发送的文本');
          await relay.sendClipboard(text);
        case 'copyText':
          await relay.copyRemote();
        case 'download':
          final id = call.arguments as String;
          final file = relay.files.where((file) => file.id == id).firstOrNull;
          if (file == null) throw RelayError('文件已过期或已从服务器删除');
          final temp = await Directory.systemTemp.createTemp('filerelay-');
          final path = '${temp.path}/download';
          try {
            await relay.download(file, path);
            // The native caller owns the verified staging file after handoff.
            return path;
          } catch (_) {
            await temp.delete(recursive: true);
            rethrow;
          }
        default:
          throw MissingPluginException('Unknown HuB method: ${call.method}');
      }
      return null;
    } on RelayError catch (error) {
      throw PlatformException(code: 'relay', message: error.message);
    } on FileSystemException catch (error) {
      throw PlatformException(code: 'file_io', message: error.message);
    } on MissingPluginException {
      rethrow;
    } catch (error) {
      throw PlatformException(code: 'transfer', message: error.toString());
    }
  }

  Future<Map<String, Object>> _upload(List<String> paths) async {
    var uploaded = 0;
    final failures = <String>[];
    for (final path in paths) {
      final file = File(path);
      final name = file.uri.pathSegments.lastWhere(
        (part) => part.isNotEmpty,
        orElse: () => path,
      );
      try {
        if (!relay.signedIn) throw RelayError('请重新登录');
        if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
          throw RelayError('请选择普通文件');
        }
        final size = await file.length();
        await relay.upload(name, size, file.openRead());
        uploaded++;
      } catch (error) {
        failures.add('$name：$error');
      }
    }
    return {'uploaded': uploaded, 'failures': failures};
  }

  void dispose() {
    _pendingSnapshot?.cancel();
    relay.removeListener(_scheduleSnapshot);
    _channel.setMethodCallHandler(null);
  }
}
