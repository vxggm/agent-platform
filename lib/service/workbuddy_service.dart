// WorkBuddy 内置服务 —— 纯 Dart，全平台零子进程、零外部二进制。
// 照 workbuddy2api-hub v2.2.0 源码移植：签到 / 余额 / 最近使用 / 倍率。
// token 由用户在设置页填入，存 SharedPreferences，绝不硬编码进代码或 git。
library;

import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class WbResult {
  const WbResult({required this.ok, required this.message, this.data});
  final bool ok;
  final String message;
  final Map<String, dynamic>? data;
}

class WbRealmConfig {
  const WbRealmConfig({
    required this.billingUpstream, required this.origin,
    required this.domain, required this.locale,
  });
  final String billingUpstream;
  final String origin;
  final String domain;
  final String locale;
  static const cn = WbRealmConfig(
    billingUpstream: 'https://www.codebuddy.cn',
    origin: 'https://www.codebuddy.cn', domain: 'copilot.tencent.com', locale: 'zh-CN');
  static const intl = WbRealmConfig(
    billingUpstream: 'https://www.workbuddy.ai',
    origin: 'https://www.workbuddy.ai', domain: 'www.workbuddy.ai', locale: 'en-US');
}

class WbUsageEntry {
  const WbUsageEntry({
    required this.time, required this.model, required this.promptTokens,
    required this.completionTokens, required this.cachedTokens,
    required this.credit, this.success = true,
  });
  final DateTime time;
  final String model;
  final int promptTokens;
  final int completionTokens;
  final int cachedTokens;
  final double credit;
  final bool success;
  double get multiplierPerK {
    final total = promptTokens + completionTokens;
    return (total <= 0 || credit <= 0) ? 0 : credit * 1000 / total;
  }
  Map<String, dynamic> toJson() => {
    'time': time.toIso8601String(), 'model': model,
    'promptTokens': promptTokens, 'completionTokens': completionTokens,
    'cachedTokens': cachedTokens, 'credit': credit, 'success': success,
  };
  factory WbUsageEntry.fromJson(Map<String, dynamic> m) => WbUsageEntry(
    time: DateTime.tryParse('${m['time'] ?? ''}') ?? DateTime.now(),
    model: '${m['model'] ?? ''}',
    promptTokens: (m['promptTokens'] as num?)?.toInt() ?? 0,
    completionTokens: (m['completionTokens'] as num?)?.toInt() ?? 0,
    cachedTokens: (m['cachedTokens'] as num?)?.toInt() ?? 0,
    credit: (m['credit'] as num?)?.toDouble() ?? 0,
    success: m['success'] as bool? ?? true,
  );
}

class WorkbuddyService {
  WorkbuddyService._();
  static final WorkbuddyService instance = WorkbuddyService._();

  static const _kToken = 'wb_service_token';
  static const _kRealm = 'wb_service_realm';
  static const _kUsage = 'wb_service_usage_recent';
  static const _kLastCheckin = 'wb_service_last_checkin';

  SharedPreferences? _sp;
  Future<SharedPreferences> get _prefs async =>
      _sp ??= await SharedPreferences.getInstance();

  Future<String> getToken() async => (await _prefs).getString(_kToken) ?? '';
  Future<void> setToken(String t) async =>
      (await _prefs).setString(_kToken, t.trim());
  Future<bool> isIntl() async =>
      (await _prefs).getString(_kRealm) == 'intl';
  Future<void> setIntl(bool v) async =>
      (await _prefs).setString(_kRealm, v ? 'intl' : 'cn');
  Future<bool> isConfigured() async => (await getToken()).isNotEmpty;
  Future<String?> lastCheckin() async =>
      (await _prefs).getString(_kLastCheckin);
  Future<WbRealmConfig> _realm() async =>
      await isIntl() ? WbRealmConfig.intl : WbRealmConfig.cn;

  Map<String, dynamic> _claims(String token) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) return {};
      var p = parts[1];
      p = p.padRight(p.length + (4 - p.length % 4) % 4, '=');
      return jsonDecode(utf8.decode(const Base64Codec.urlSafe().decode(p)))
          as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  Future<Map<String, String>> _headers(String token) async {
    final cfg = await _realm();
    final c = _claims(token);
    final uid = '${c['sub'] ?? ''}';
    final host = (c['ctx'] as Map?)?['client_host'] ?? '';
    final h = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/plain, */*',
      'X-Requested-With': 'XMLHttpRequest',
      'User-Agent': 'WorkBuddy/5.8.4',
      'Origin': cfg.origin,
      'Referer': '${cfg.origin}/',
      'Authorization': 'Bearer $token',
      'X-User-Id': uid,
      'X-Domain': cfg.domain,
      'X-CodeBuddy-Request': '1',
      'Accept-Language': cfg.locale,
      'X-Request-ID': _uuid(),
      'X-Machine-ID': _deriveId(uid, 'machine'),
      'X-Session-ID': _deriveId(uid, 'session'),
      'X-No-Enterprise-Id': '1',
    };
    if (cfg.domain == 'copilot.tencent.com') {
      h['X-Product'] = 'SaaS';
      if ('$host'.isNotEmpty) h['X-Client-Host'] = '$host';
    }
    return h;
  }

  Future<WbResult> checkin() async {
    final token = await getToken();
    if (token.isEmpty) {
      return const WbResult(ok: false, message: '未配置 WorkBuddy token');
    }
    final cfg = await _realm();
    final url = '${cfg.billingUpstream}/v2/billing/meter/daily-checkin';
    try {
      final r = await http.post(Uri.parse(url),
          headers: await _headers(token), body: '{}')
          .timeout(const Duration(seconds: 20));
      final body = _tryJson(r.body);
      final code = (body['code'] as num?)?.toInt() ?? -1;
      final msg = '${body['msg'] ?? r.reasonPhrase ?? ''}';
      final ok = r.statusCode == 200
          ? (code == 0 || code == 10001)
          : (r.statusCode == 400 && (code == 10001 || msg.contains('签到')));
      if (ok) {
        await (await _prefs).setString(
            _kLastCheckin, DateTime.now().toIso8601String());
      }
      return WbResult(
        ok: ok,
        message: ok
            ? (code == 10001 ? '今天已签到（$msg）'
                : '签到成功${msg.isEmpty ? '' : '：$msg'}')
            : '签到失败：HTTP ${r.statusCode} $msg',
        data: body.isNotEmpty ? body : null,
      );
    } catch (e) {
      return WbResult(ok: false, message: '签到请求失败：$e');
    }
  }

  Future<WbResult> balance() async {
    final token = await getToken();
    if (token.isEmpty) {
      return const WbResult(ok: false, message: '未配置 WorkBuddy token');
    }
    final cfg = await _realm();
    final url = '${cfg.billingUpstream}/v2/billing/meter/resource-summary';
    try {
      final r = await http.get(Uri.parse(url), headers: await _headers(token))
          .timeout(const Duration(seconds: 20));
      final body = _tryJson(r.body);
      if (r.statusCode != 200) {
        return WbResult(ok: false,
            message: '查询失败：HTTP ${r.statusCode} ${r.reasonPhrase ?? ''}');
      }
      return WbResult(ok: true, message: '查询成功', data: body);
    } catch (e) {
      return WbResult(ok: false, message: '余额查询失败：$e');
    }
  }

  Future<void> recordUsage(WbUsageEntry entry) async {
    final list = await loadRecentUsage();
    list.insert(0, entry);
    if (list.length > 500) list.removeRange(500, list.length);
    await (await _prefs).setString(
        _kUsage, jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  Future<List<WbUsageEntry>> loadRecentUsage() async {
    final raw = (await _prefs).getString(_kUsage);
    if (raw == null) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is! List) return const [];
      return d.whereType<Map>()
          .map((e) => WbUsageEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> recentWithMultiplier() async {
    final list = await loadRecentUsage();
    final byModel = <String, List<WbUsageEntry>>{};
    for (final e in list) {
      byModel.putIfAbsent(e.model, () => []).add(e);
    }
    final out = <Map<String, dynamic>>[];
    byModel.forEach((model, entries) {
      final credit = entries.fold<double>(0, (s, e) => s + e.credit);
      final tokens = entries.fold<int>(
          0, (s, e) => s + e.promptTokens + e.completionTokens);
      out.add({
        'model': model,
        'calls': entries.length,
        'tokens': tokens,
        'credit': credit,
        'multiplierPerK':
            tokens > 0 && credit > 0 ? credit * 1000 / tokens : 0.0,
        'lastTime': entries.first.time.toIso8601String(),
      });
    });
    out.sort((a, b) =>
        (b['lastTime'] as String).compareTo(a['lastTime'] as String));
    return out;
  }

  Map<String, dynamic> _tryJson(String s) {
    try {
      final d = jsonDecode(s);
      return d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  String _deriveId(String uid, String salt) {
    var h = 0x811c9dc5;
    for (final b in utf8.encode('$uid|$salt|workspace2')) {
      h ^= b;
      h = (h * 0x01000193) & 0xffffffff;
    }
    final sb = StringBuffer();
    for (var i = 0; i < 8; i++) {
      h = (h * 0x01000193 + i) & 0xffffffff;
      sb.write(h.toRadixString(16).padLeft(8, '0'));
    }
    final d = sb.toString().substring(0, 32);
    return '${d.substring(0, 8)}-${d.substring(8, 12)}-'
        '${d.substring(12, 16)}-${d.substring(16, 20)}-${d.substring(20, 32)}';
  }

  String _uuid() {
    final ms = DateTime.now().microsecondsSinceEpoch;
    return '${ms.toRadixString(16)}-workspace2-$ms';
  }
}
