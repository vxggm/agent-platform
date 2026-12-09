// 本地反代网关 —— App 进程内 HttpServer，零外部二进制、零子进程。
//
// 【暴露端点（OpenAI 兼容）】
//   GET  /v1/models           → 调 WorkbuddyService.models()
//   POST /v1/chat/completions → 转发上游 {chat_upstream}/v2/chat/completions，SSE 透传
//   GET  /health              → 状态
//
// 【上游】照 workbuddy2api-hub v2.2.0：CHAT_PATH=/v2/chat/completions（wb_proxy.py:325）
// 【鉴权】Bearer token 用用户配置的 WorkBuddy token；客户端可用任意 key（或设 apiKey 校验）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'workbuddy_service.dart';

class GatewayStatus {
  const GatewayStatus({required this.running, this.port, this.error});
  final bool running;
  final int? port;
  final String? error;
}

/// 进程内本地反代网关（单例）。
class LocalGateway {
  LocalGateway._();
  static final LocalGateway instance = LocalGateway._();

  HttpServer? _server;
  final WorkbuddyService _svc = WorkbuddyService.instance;
  String? _apiKey; // 可选：客户端要带的 key；null=不校验

  bool get isRunning => _server != null;

  Future<GatewayStatus> start({int port = 8788, String? apiKey}) async {
    if (_server != null) {
      return GatewayStatus(running: true, port: port);
    }
    _apiKey = apiKey;
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      _server!.listen(_handle);
      return GatewayStatus(running: true, port: port);
    } catch (e) {
      return GatewayStatus(running: false, error: '$e');
    }
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  bool _authorized(HttpRequest req) {
    if (_apiKey == null || _apiKey!.isEmpty) return true;
    final auth = req.headers.value('authorization') ?? '';
    return auth == 'Bearer $_apiKey';
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (path == '/health') {
        return _json(req, 200, {
          'status': 'ok', 'gateway': 'workspace2-local',
          'configured': await _svc.isConfigured(),
        });
      }
      if (!_authorized(req)) {
        return _json(req, 401, {'error': {'message': 'invalid api key'}});
      }
      if (path == '/v1/models' || path == '/models') {
        final r = await _svc.models();
        return _json(req, r.ok ? 200 : 500, r.data ?? {'error': r.message});
      }
      if (path == '/v1/chat/completions' && req.method == 'POST') {
        return _proxyChat(req);
      }
      _json(req, 404, {'error': {'message': 'not found', 'path': path}});
    } catch (e) {
      _json(req, 500, {'error': {'message': '$e'}});
    }
  }

  /// 转发 chat 到上游，SSE 逐块透传。
  Future<void> _proxyChat(HttpRequest req) async {
    final bodyBytes = await req.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    Map<String, dynamic> body;
    try {
      body = jsonDecode(utf8.decode(bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      return _json(req, 400, {'error': {'message': 'invalid json'}});
    }
    final token = await _svc.getToken();
    if (token.isEmpty) {
      return _json(req, 401, {'error': {'message': 'no WorkBuddy token configured'}});
    }
    final cfg = await _svc.realmConfig();
    final upstream = '${cfg.chatUpstream}/v2/chat/completions';
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      'Authorization': 'Bearer $token',
      'X-Requested-With': 'XMLHttpRequest',
      'User-Agent': 'WorkBuddy/5.8.4',
      'Origin': cfg.origin,
      'Referer': '${cfg.origin}/',
    };
    try {
      final client = HttpClient();
      final ureq = await client.openUrl('POST', Uri.parse(upstream));
      headers.forEach((k, v) => ureq.headers.set(k, v));
      ureq.add(bodyBytes);
      final resp = await ureq.close();
      req.response.statusCode = resp.statusCode;
      req.response.headers.set('Content-Type',
          resp.headers.value('content-type') ?? 'text/event-stream');
      await for (final chunk in resp) {
        req.response.add(chunk);
        await req.response.flush();
      }
      client.close();
      await req.response.close();
    } catch (e) {
      _json(req, 502, {'error': {'message': 'upstream error: $e'}});
    }
  }

  void _json(HttpRequest req, int code, Object data) {
    req.response.statusCode = code;
    req.response.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.response.add(utf8.encode(jsonEncode(data)));
    req.response.close();
  }
}