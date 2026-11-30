// AI 渠道配置的本地持久化。
//
// 【为什么必须持久化】
//   6.0.0 的 _RootHostState 里 _config 是个内存字段，进程一退就清零。
//   主人反馈「每次进入还要重新配置 API」就是它导致的：
//   冷启动 → _config == null → 撞到「先配置 AI 渠道」占位页 → 必须重填。
//
// 【存哪】
//   shared_preferences（Android 走 SharedPreferences，Web 走 localStorage，
//   桌面走文件），全平台一套 API。键名与一代对齐，方便将来迁移。
//
// 【格式】
//   一个 JSON 字符串，字段与 ProviderConfig 一一对应。
//   ⚠ apiKey 是敏感数据，只写本机 prefs，绝不上传、绝不进 git、绝不硬编码。
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../ai/ai_client.dart';

/// 官方模型（kami apihub 付费转发）网关地址。
///
/// 与一代 ChatStore.HUB_BASE 保持一致：
///   https://agentpad.ddns.ge/kami/api/hub/v1
/// key 用登录用户的 token（这里不内置任何 key，仍然要用户自己填）。
const String kHubBaseUrl = 'https://agentpad.ddns.ge/kami/api/hub/v1';

/// 配置存储。所有方法都是静态的，调用方无需持有实例。
class ConfigStore {
  static const _key = 'ai_provider_config_v1';
  static const _keyHub = 'ai_use_hub_v1';

  /// 读取上次保存的配置；没有则返回 null。
  static Future<ProviderConfig?> load() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_key);
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      return fromJson(Map<String, dynamic>.from(m));
    } catch (_) {
      // 存的东西坏了就当没存过，不要让启动卡死
      return null;
    }
  }

  /// 保存配置。
  static Future<void> save(ProviderConfig cfg) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_key, jsonEncode(toJson(cfg)));
  }

  /// 清空（「跳过」或「重置」时用）。
  static Future<void> clear() async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_key);
  }

  /// 是否「用户主动跳过配置」——跳过后仍进对话页，但顶部提示去配置。
  static Future<bool> loadSkipped() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_keyHub) ?? false;
  }

  static Future<void> setSkipped(bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_keyHub, v);
  }

  // ---------------- 序列化 ----------------

  static Map<String, dynamic> toJson(ProviderConfig c) => {
        'kind': c.kind.name,
        'baseUrl': c.baseUrl,
        'apiKey': c.apiKey,
        'model': c.model,
        if (c.maxTokens != null) 'maxTokens': c.maxTokens,
        if (c.temperature != null) 'temperature': c.temperature,
        if (c.systemPrompt != null) 'systemPrompt': c.systemPrompt,
        if (c.reasoningEffort != null) 'reasoningEffort': c.reasoningEffort,
      };

  static ProviderConfig fromJson(Map<String, dynamic> m) {
    final kindName = (m['kind'] as String?) ?? 'openaiChat';
    final kind = ProviderKind.values.firstWhere(
      (k) => k.name == kindName,
      orElse: () => ProviderKind.openaiChat,
    );
    return ProviderConfig(
      kind: kind,
      baseUrl: (m['baseUrl'] as String?) ?? '',
      apiKey: (m['apiKey'] as String?) ?? '',
      model: (m['model'] as String?) ?? '',
      maxTokens: m['maxTokens'] is int ? m['maxTokens'] as int : null,
      temperature:
          m['temperature'] is num ? (m['temperature'] as num).toDouble() : null,
      systemPrompt: m['systemPrompt'] as String?,
      reasoningEffort: m['reasoningEffort'] as String?,
    );
  }
}
