// 拉取模型列表。四家 provider 的接口各不相同，这里分别处理。
//
// 【为什么必须做】
//   主人反馈「配置 API 没有获取模型列表的按钮」——
//   之前只能手打模型名，打错一个字符就是 404，体验极差。
//
// 【各家接口】
//   OpenAI 兼容 / Grok：GET {base}/models
//        Authorization: Bearer <key>
//        返回 {"data":[{"id":"gpt-4o-mini"}, ...]}
//   Claude：GET {base}/models
//        x-api-key: <key>
//        anthropic-version: 2023-06-01
//        返回 {"data":[{"id":"claude-3-5-sonnet-20241022"}, ...]}
//   Gemini：GET {base}/models?key=<key>
//        返回 {"models":[{"name":"models/gemini-2.0-flash"}, ...]}
//        name 带 "models/" 前缀，要剥掉才是可用的 model 名。
//
// 【自建网关】
//   一代的 hub 网关端口位是 /kami/api/hub/v1，它走 OpenAI 兼容协议，
//   所以直接按 openaiChat 分支处理即可。
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'ai_client.dart';

/// 拉取失败。
class ModelListException implements Exception {
  ModelListException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 模型列表服务。无状态，用完即弃。
class ModelListService {
  ModelListService({http.Client? client}) : _http = client ?? http.Client();

  final http.Client _http;

  void close() => _http.close();

  /// 拉取模型名列表（已排序）。
  Future<List<String>> fetch(ProviderConfig cfg) async {
    final base = cfg.trimmedBase;
    if (base.isEmpty) {
      throw ModelListException('Base URL 为空');
    }
    if (cfg.apiKey.trim().isEmpty) {
      throw ModelListException('API Key 为空');
    }

    switch (cfg.kind) {
      case ProviderKind.openaiChat:
      case ProviderKind.grok:
        return _fetchOpenAiStyle(base, cfg.apiKey);

      case ProviderKind.claude:
        return _fetchClaude(base, cfg.apiKey);

      case ProviderKind.gemini:
        return _fetchGemini(base, cfg.apiKey);
    }
  }

  Future<List<String>> _fetchOpenAiStyle(String base, String key) async {
    final uri = Uri.parse('$base/models');
    final res = await _get(uri, {
      'Authorization': 'Bearer $key',
      'Accept': 'application/json',
    });

    final m = _decodeNullable(res.body);
    final list = <String>[];
    if (m != null) {
      // 标准 OpenAI：{"data":[{"id":...}]}
      final data = m['data'];
      if (data is List) {
        for (final e in data) {
          if (e is Map && e['id'] is String) list.add(e['id'] as String);
        }
      }
      // 少数网关直接返回 ["a","b"]
      final models = m['models'];
      if (list.isEmpty && models is List) {
        for (final e in models) {
          if (e is String) {
            list.add(e);
          } else if (e is Map) {
            final id = e['id'] ?? e['name'] ?? e['model'];
            if (id is String) list.add(id);
          }
        }
      }
    }
    return _clean(list);
  }

  Future<List<String>> _fetchClaude(String base, String key) async {
    final uri = Uri.parse('$base/models');
    final res = await _get(uri, {
      'x-api-key': key,
      'anthropic-version': '2023-06-01',
      'Accept': 'application/json',
    });

    final m = _decodeNullable(res.body);
    final list = <String>[];
    if (m != null) {
      final data = m['data'];
      if (data is List) {
        for (final e in data) {
          if (e is Map) {
            final id = e['id'] ?? e['name'];
            if (id is String) list.add(id);
          }
        }
      }
    }
    return _clean(list);
  }

  Future<List<String>> _fetchGemini(String base, String key) async {
    final uri = Uri.parse('$base/models?key=$key');
    // Gemini 也支持 header 传 key，两种都带上，兼容性最好
    final res = await _get(uri, {
      'x-goog-api-key': key,
      'Accept': 'application/json',
    });

    final m = _decodeNullable(res.body);
    final list = <String>[];
    if (m != null) {
      final models = m['models'];
      if (models is List) {
        for (final e in models) {
          if (e is Map && e['name'] is String) {
            var n = e['name'] as String;
            // "models/gemini-2.0-flash" → "gemini-2.0-flash"
            if (n.startsWith('models/')) n = n.substring(7);
            // 只留能对话的，embedding 之类不要
            final methods = e['supportedGenerationMethods'];
            if (methods is List && methods.isNotEmpty) {
              if (!methods.contains('generateContent')) continue;
            }
            list.add(n);
          }
        }
      }
    }
    return _clean(list);
  }

  Future<http.Response> _get(Uri uri, Map<String, String> headers) async {
    http.Response res;
    try {
      res = await _http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw ModelListException('请求超时（25s），检查网络或 Base URL 是否可达');
    } catch (e) {
      throw ModelListException(_netMessage(e));
    }

    if (res.statusCode != 200) {
      throw ModelListException(
        _httpErrorMessage(res.statusCode, res.body),
        statusCode: res.statusCode,
      );
    }
    return res;
  }

  Map<String, dynamic>? _decodeNullable(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
    return null;
  }

  List<String> _clean(List<String> raw) {
    final set = <String>{};
    for (final s in raw) {
      final t = s.trim();
      if (t.isNotEmpty) set.add(t);
    }
    final list = set.toList()..sort();
    if (list.isEmpty) {
      throw ModelListException('接口返回成功，但没解析到任何模型名');
    }
    return list;
  }

  /// 从错误响应体里尽力挖出可读消息（和 AiHttpException 同款逻辑）。
  String _httpErrorMessage(int code, String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map) {
        final err = d['error'];
        if (err is Map) {
          final msg = err['message'] ?? err['msg'] ?? err['type'];
          if (msg != null) return '[$code] $msg';
        }
        final msg = d['message'] ?? d['msg'];
        if (msg != null) return '[$code] $msg';
      }
    } catch (_) {}
    final s = body.length > 400 ? '${body.substring(0, 400)}…' : body;
    return '[$code] ${s.isEmpty ? "空响应" : s}';
  }

  /// 把 socket/handshake 异常翻译成人话，但保留原始类名，方便排查。
  String _netMessage(Object e) {
    final s = e.toString();
    if (s.contains('HandshakeException')) {
      return 'TLS 握手失败（代理证书 / 系统时间不对 / SNI 被拦）\n$s';
    }
    if (s.contains('SocketException')) {
      return 'TCP 连接失败（域名不通 / 端口被封 / 设备无网络）\n$s';
    }
    return s;
  }
}