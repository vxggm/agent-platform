// CDP 客户端 —— 驱动 chrome-headless-shell（桌面/macOS/Linux/Windows 全平台）。
//
// 【零依赖】用 dart:io 手写 RFC6455 WebSocket 客户端 + CDP JSON-RPC。
// headless-shell 启动参数：--remote-debugging-port=<port> --headless --no-sandbox
// 连接流程：GET http://127.0.0.1:<port>/json/list → 拿 webSocketDebuggerUrl → WS 连上
//   → Runtime.evaluate 执行 JS（等价于二代 WebViewController.runJavaScript）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class CdpTarget {
  const CdpTarget({
    required this.id, required this.title, required this.url,
    required this.webSocketDebuggerUrl,
  });
  final String id;
  final String title;
  final String url;
  final String webSocketDebuggerUrl;

  factory CdpTarget.fromJson(Map<String, dynamic> m) => CdpTarget(
    id: '${m['id'] ?? ''}',
    title: '${m['title'] ?? ''}',
    url: '${m['url'] ?? ''}',
    webSocketDebuggerUrl: '${m['webSocketDebuggerUrl'] ?? ''}',
  );
}

/// 极简 WebSocket 客户端（client-to-server mask，text frame）。
class _Ws {
  _Ws(this._socket);
  final Socket _socket;
  final _buf = BytesBuilder();
  final StreamController<String> _messages = StreamController.broadcast();
  Stream<String> get messages => _messages.stream;

  static Future<_Ws> connect(Uri uri) async {
    final s = await Socket.connect(uri.host, uri.port,
        timeout: const Duration(seconds: 5));
    final key = base64.encode(
        List<int>.generate(16, (_) => Random().nextInt(256)));
    s.writeln('GET ${uri.path}${uri.query.isEmpty ? '' : '?${uri.query}'} HTTP/1.1');
    s.writeln('Host: ${uri.host}:${uri.port}');
    s.writeln('Upgrade: websocket');
    s.writeln('Connection: Upgrade');
    s.writeln('Sec-WebSocket-Key: $key');
    s.writeln('Sec-WebSocket-Version: 13');
    s.writeln();
    final completer = Completer<_Ws>();
    var handshakeDone = false;
    final ws = _Ws(s);
    s.listen((data) {
      if (!handshakeDone) {
        final text = utf8.decode(data, allowMalformed: true);
        final idx = text.indexOf('\r\n\r\n');
        if (idx < 0) return;
        handshakeDone = true;
        final rest = data.sublist(idx + 4);
        if (rest.isNotEmpty) ws._feed(rest);
        if (!completer.isCompleted) completer.complete(ws);
      } else {
        ws._feed(data);
      }
    }, onError: (e) {
      if (!completer.isCompleted) completer.completeError(e);
    }, onDone: () {
      ws._messages.close();
    });
    return completer.future;
  }

  void _feed(List<int> data) {
    _buf.add(data);
    while (true) {
      final bytes = _buf.takeBytes();
      if (bytes.length < 2) {
        _buf.add(bytes);
        return;
      }
      // 只处理服务端发来的 unmasked text frame（fin=1, opcode=1）
      final opcode = bytes[0] & 0x0f;
      var len = bytes[1] & 0x7f;
      var offset = 2;
      if (len == 126) {
        if (bytes.length < 4) { _buf.add(bytes); return; }
        len = (bytes[2] << 8) | bytes[3];
        offset = 4;
      } else if (len == 127) {
        if (bytes.length < 10) { _buf.add(bytes); return; }
        len = 0;
        for (var i = 0; i < 8; i++) len = (len << 8) | bytes[2 + i];
        offset = 10;
      }
      if (bytes.length < offset + len) { _buf.add(bytes); return; }
      final payload = bytes.sublist(offset, offset + len);
      if (opcode == 1) {
        _messages.add(utf8.decode(payload, allowMalformed: true));
      }
      final rest = bytes.sublist(offset + len);
      if (rest.isEmpty) return;
      _buf.add(rest);
    }
  }

  void sendText(String text) {
    final payload = utf8.encode(text);
    final mask = List<int>.generate(4, (_) => Random().nextInt(256));
    final header = <int>[0x81];
    if (payload.length < 126) {
      header.add(0x80 | payload.length);
    } else if (payload.length < 65536) {
      header.add(0x80 | 126);
      header.addAll([(payload.length >> 8) & 0xff, payload.length & 0xff]);
    } else {
      header.add(0x80 | 127);
      for (var i = 7; i >= 0; i--) {
        header.add((payload.length >> (i * 8)) & 0xff);
      }
    }
    header.addAll(mask);
    final masked = List<int>.generate(payload.length,
        (i) => payload[i] ^ mask[i % 4]);
    _socket.add([...header, ...masked]);
  }

  void close() => _socket.close();
}

/// CDP 会话（一个 target 一个 WebSocket）。
class CdpSession {
  CdpSession(this._ws);
  final _Ws _ws;
  int _id = 0;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};

  static Future<CdpSession> connect(String wsUrl) async {
    final ws = await _Ws.connect(Uri.parse(wsUrl));
    final s = CdpSession(ws);
    ws.messages.listen((text) {
      try {
        final m = jsonDecode(text);
        if (m is Map && m['id'] is int) {
          final c = s._pending.remove(m['id']);
          c?.complete(Map<String, dynamic>.from(m));
        }
      } catch (_) {}
    });
    return s;
  }

  Future<Map<String, dynamic>> call(String method,
      [Map<String, dynamic>? params]) async {
    final id = ++_id;
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    _ws.sendText(jsonEncode({
      'id': id, 'method': method,
      if (params != null) 'params': params,
    }));
    return c.future.timeout(const Duration(seconds: 15), onTimeout: () {
      _pending.remove(id);
      throw TimeoutException('CDP $method timeout');
    });
  }

  /// 执行 JS（等价于二代 runJavaScriptReturningResult）。
  Future<Object?> evaluate(String expression) async {
    final r = await call('Runtime.evaluate', {
      'expression': expression,
      'returnByValue': true,
      'awaitPromise': true,
    });
    final result = r['result'];
    if (result is Map && result['result'] is Map) {
      return (result['result'] as Map)['value'];
    }
    return null;
  }

  void close() => _ws.close();
}

/// CDP 端点管理（headless-shell 的 /json/list + /json/new）。
class CdpEndpoint {
  CdpEndpoint(this.port);
  final int port;
  String get _base => 'http://127.0.0.1:$port';

  Future<List<CdpTarget>> listTargets() async {
    try {
      final r = await HttpClient().getUrl(Uri.parse('$_base/json/list'));
      final resp = await r.close();
      final body = await utf8.decoder.bind(resp).join();
      final d = jsonDecode(body);
      if (d is! List) return const [];
      return d.whereType<Map>()
          .map((e) => CdpTarget.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<CdpTarget?> newTarget({String? url}) async {
    try {
      final req = await HttpClient().putUrl(
          Uri.parse('$_base/json/new?${Uri.encodeComponent(url ?? 'about:blank')}'));
      final resp = await req.close();
      final body = await utf8.decoder.bind(resp).join();
      return CdpTarget.fromJson(Map<String, dynamic>.from(jsonDecode(body)));
    } catch (_) {
      return null;
    }
  }

  Future<void> activate(String targetId) async {
    try {
      final req = await HttpClient().getUrl(
          Uri.parse('$_base/json/activate/$targetId'));
      await (await req.close()).drain();
    } catch (_) {}
  }

  Future<void> closeTarget(String targetId) async {
    try {
      final req = await HttpClient().getUrl(
          Uri.parse('$_base/json/close/$targetId'));
      await (await req.close()).drain();
    } catch (_) {}
  }
}