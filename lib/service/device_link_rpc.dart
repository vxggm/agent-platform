// 设备互联 RPC —— TCP 长连 + 请求/响应（纯端对端，无加密）。
//
// 【分工】拆帧/封帧/粘包交给 Rust 核心（dl_frame_push/take/wrap），
//   本文件只做 Dart 的 ServerSocket/Socket I/O + 请求响应对应 + handler 分发。
// 【帧格式】4 字节大端长度 + UTF-8 JSON（Rust 负责）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'device_link_ffi.dart';

const int kRpcPort = 18900;

/// RPC 服务端：监听 TCP，收请求、分发 handler、回响应。
class DeviceRpcServer {
  DeviceRpcServer._();
  static final DeviceRpcServer instance = DeviceRpcServer._();

  ServerSocket? _server;
  int _clientSeq = 0;
  bool get isRunning => _server != null;

  final Map<String, Future<String> Function(String params)> _handlers = {};
  void register(String method, Future<String> Function(String params) handler) =>
      _handlers[method] = handler;
  void unregister(String method) => _handlers.remove(method);

  Future<void> start() async {
    if (_server != null) return;
    _server = await ServerSocket.bind(InternetAddress.anyIPv4, kRpcPort);
    _server!.listen(_onClient);
  }

  void stop() {
    _server?.close();
    _server = null;
  }

  Future<void> _onClient(Socket sock) async {
    final key = 's:${sock.remoteAddress.address}:${sock.remotePort}:${++_clientSeq}';
    sock.listen(
      (data) async {
        dlFramePush(key, data); // Rust 拆帧（处理粘包/半包）
        String? payload;
        while ((payload = dlFrameTake(key)) != null) {
          await _handleFrame(sock, payload!);
        }
      },
      onError: (_) => dlFrameClose(key),
      onDone: () { dlFrameClose(key); sock.close(); },
    );
  }

  Future<void> _handleFrame(Socket sock, String payload) async {
    try {
      final m = jsonDecode(payload) as Map<String, dynamic>;
      if ('${m['kind'] ?? ''}' != 'req') return;
      final id = '${m['id'] ?? ''}';
      final method = '${m['method'] ?? ''}';
      final params = '${m['params'] ?? ''}';
      final handler = _handlers[method];
      String result;
      bool ok;
      if (handler == null) {
        ok = false;
        result = '未知方法: $method';
      } else {
        try { result = await handler(params); ok = true; }
        catch (e) { ok = false; result = '$e'; }
      }
      final resp = dlRpcResponse(id, ok, result) ?? '{}';
      sendFrame(sock, resp);
    } catch (_) {}
  }

  /// 封帧并发送（Rust 封帧）。
  static void sendFrame(Socket sock, String json) {
    final bytes = dlFrameWrap(json);
    if (bytes.isNotEmpty) sock.add(bytes);
  }
}

/// RPC 客户端：连一台对端设备，发请求等响应。
class DeviceRpcClient {
  DeviceRpcClient(this.host, [this.port = kRpcPort]);

  final String host;
  final int port;
  Socket? _socket;
  String _key = '';
  int _nextId = 0;
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};

  bool get connected => _socket != null;

  Future<void> connect({Duration timeout = const Duration(seconds: 5)}) async {
    if (_socket != null) return;
    _socket = await Socket.connect(host, port, timeout: timeout);
    _key = 'c:$host:$port:${DateTime.now().microsecondsSinceEpoch}';
    _socket!.listen(
      (data) {
        dlFramePush(_key, data); // Rust 拆帧
        String? payload;
        while ((payload = dlFrameTake(_key)) != null) {
          try {
            final m = jsonDecode(payload!) as Map<String, dynamic>;
            if ('${m['kind'] ?? ''}' != 'resp') continue;
            final id = '${m['id'] ?? ''}';
            final c = _pending.remove(id);
            c?.complete(m);
          } catch (_) {}
        }
      },
      onError: (e) => _failAll('$e'),
      onDone: () { _failAll('连接已断开'); _socket = null; },
    );
  }

  void _failAll(String reason) {
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(reason);
    }
    _pending.clear();
  }

  Future<Map<String, dynamic>> call(String method, String params,
      {Duration timeout = const Duration(seconds: 30)}) async {
    final sock = _socket;
    if (sock == null) throw '未连接';
    final id = 'r${++_nextId}-${DateTime.now().microsecondsSinceEpoch}';
    final req = dlRpcRequest(id, method, params) ?? '{}';
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    DeviceRpcServer.sendFrame(sock, req);
    return c.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw 'RPC 超时: $method';
    });
  }

  void close() {
    if (_key.isNotEmpty) dlFrameClose(_key);
    _socket?.close();
    _socket = null;
    _failAll('已关闭');
  }
}