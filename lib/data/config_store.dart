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

// 【已移除：内置官方网关】
//
//   原来这里有一个 kHubBaseUrl 常量指向
//   https://agentpad.ddns.ge/kami/api/hub/v1，并在配置页给一个
//   「一键填入官方网关」的按钮。
//
//   主人明确要求：「并不是增加我那个官方API，官方API删掉吧」。
//   所以现在 App 里**不再内置任何渠道地址**，全部由用户自己填
//   中转站 / 官方 key。这也符合一贯的铁律：不硬编码任何凭据与端点。

/// 一个具名渠道方案。
///
/// 【设计取舍：为什么用 name 当主键而不是 id】
///   用户看得懂、能改。用 UUID 当主键的话，改名就得改所有引用，
///   而且调试时看日志全是乱码。约定同名即同一条，重名会覆盖 ——
///   UI 上保存前会查重。
///
/// 【2026-12-07 对齐 49 版模型选择】
///   49 版数据模型是「provider（渠道）→ 多个 model」两级树。
///   我们把一条方案视作一个 provider：config.model 是当前模型，
///   [models] 是该渠道下可选的全部模型（家族分组在 UI 层按 id 前缀算）。
///   向后兼容：旧 JSON 没有 models 字段 → 自动退化成 [config.model]。
class ProviderProfile {
  ProviderProfile({
    required this.name,
    required this.config,
    List<String>? models,
  }) : models = (models == null || models.isEmpty)
            ? const []
            : List<String>.unmodifiable(models);

  final String name;
  final ProviderConfig config;

  /// 该渠道下可选的模型 id 列表（49 版 provider.models）。
  /// 空 = 用 config.model 单条（旧数据兼容）。
  final List<String> models;

  /// 有效模型列表：models 非空用它，否则退化成 [config.model]。
  List<String> get effectiveModels =>
      models.isEmpty ? (config.model.isEmpty ? const [] : [config.model]) : models;

  Map<String, dynamic> toJson() => {
        'name': name,
        ...ConfigStore.toJson(config),
        if (models.isNotEmpty) 'models': models,
      };

  ProviderProfile copyWith({
    String? name,
    ProviderConfig? config,
    List<String>? models,
  }) =>
      ProviderProfile(
        name: name ?? this.name,
        config: config ?? this.config,
        models: models ?? this.models,
      );

  /// 切换该方案的当前模型（写回 config.model），不动 models 列表。
  ProviderProfile withCurrentModel(String modelId) => copyWith(
        config: config.copyWith(model: modelId),
      );

  static ProviderProfile fromJson(Map<String, dynamic> m) {
    final rawModels = m['models'];
    final models = <String>[];
    if (rawModels is List) {
      for (final e in rawModels) {
        final s = '$e';
        if (s.isNotEmpty) models.add(s);
      }
    }
    return ProviderProfile(
      name: (m['name'] as String?) ?? '未命名',
      config: ConfigStore.fromJson(m),
      models: models,
    );
  }

  /// 列表里显示的一行摘要，例如「openai · gpt-4o · 中转站」。
  String get subtitle {
    final model = config.model.isEmpty ? '未选模型' : config.model;
    final count = effectiveModels.length;
    return count > 1
        ? '${config.kind.label} · $model（共 $count 模型）'
        : '${config.kind.label} · $model';
  }
}

/// 配置存储。所有方法都是静态的，调用方无需持有实例。
class ConfigStore {
  static const _key = 'ai_provider_config_v1';
  static const _keyHub = 'ai_use_hub_v1';

  /// 多方案列表（v2）。每条是一个 {name, ...ProviderConfig} 的 JSON。
  ///
  /// 【为什么要多方案】
  ///   主人反馈「切换模型列表没有多方案保存」。
  ///   之前只有一个 _key，每次保存都覆盖上一条 ——
  ///   配了中转站 A 再配官方 B，A 就没了，只能反复手填。
  ///   现在改成列表：可以存任意多个渠道方案，随时切换。
  static const _keyProfiles = 'ai_provider_profiles_v2';

  /// 当前选中的方案名（或 id）。
  static const _keyActiveProfile = 'ai_active_profile_v2';

  // ---------------- 多方案 ----------------

  /// 读全部方案。
  ///
  /// 【兼容策略】
  ///   · 有 v2 列表 → 直接用
  ///   · 只有 v1 单配置 → 自动升级成一条名为「默认」的方案并写回 v2，
  ///     用户无感，不会因为换版本丢配置
  static Future<List<ProviderProfile>> loadProfiles() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_keyProfiles);
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw);
        if (list is List) {
          final out = <ProviderProfile>[];
          for (final e in list) {
            if (e is Map) {
              out.add(ProviderProfile.fromJson(Map<String, dynamic>.from(e)));
            }
          }
          if (out.isNotEmpty) return out;
        }
      } catch (_) {
        // 坏了走下面的升级路径
      }
    }

    // 从 v1 升级
    final legacy = sp.getString(_key);
    if (legacy != null && legacy.isNotEmpty) {
      try {
        final m = jsonDecode(legacy);
        if (m is Map) {
          final one = ProviderProfile(
            name: '默认',
            config: fromJson(Map<String, dynamic>.from(m)),
          );
          await saveProfiles([one]);
          await setActiveProfile('默认');
          return [one];
        }
      } catch (_) {}
    }
    return const [];
  }

  static Future<void> saveProfiles(List<ProviderProfile> list) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(
      _keyProfiles,
      jsonEncode(list.map((p) => p.toJson()).toList()),
    );
  }

  /// 插入或更新一个方案（按 name 匹配）。
  static Future<List<ProviderProfile>> upsertProfile(
    ProviderProfile p,
  ) async {
    final all = [...await loadProfiles()];
    final i = all.indexWhere((e) => e.name == p.name);
    if (i >= 0) {
      all[i] = p;
    } else {
      all.add(p);
    }
    await saveProfiles(all);
    return all;
  }

  static Future<List<ProviderProfile>> removeProfile(String name) async {
    final all = [...await loadProfiles()]..removeWhere((e) => e.name == name);
    await saveProfiles(all);
    // 删掉的正好是当前选中项 → 回退到第一条（或清空）
    final active = await loadActiveProfileName();
    if (active == name) {
      await setActiveProfile(all.isEmpty ? null : all.first.name);
    }
    return all;
  }

  static Future<String?> loadActiveProfileName() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getString(_keyActiveProfile);
  }

  static Future<void> setActiveProfile(String? name) async {
    final sp = await SharedPreferences.getInstance();
    if (name == null) {
      await sp.remove(_keyActiveProfile);
    } else {
      await sp.setString(_keyActiveProfile, name);
    }
  }

  /// 读当前生效的配置：优先按 active 名字找，找不到就用第一条。
  static Future<ProviderConfig?> loadActiveProfile() async {
    final all = await loadProfiles();
    if (all.isEmpty) return null;
    final name = await loadActiveProfileName();
    for (final p in all) {
      if (p.name == name) return p.config;
    }
    return all.first.config;
  }

  // ---------------- 旧单配置 API（保留，内部转发到多方案） ----------------

  /// 读取上次保存的配置；没有则返回 null。
  static Future<ProviderConfig?> load() => loadActiveProfile();

  /// 保存配置。写进「当前选中方案」，没有则新建「默认」。
  static Future<void> save(ProviderConfig cfg) async {
    final sp = await SharedPreferences.getInstance();
    // 仍然维护 v1 单配置，方便回退旧版本时不丢
    await sp.setString(_key, jsonEncode(toJson(cfg)));

    var name = await loadActiveProfileName();
    if (name == null) {
      final all = await loadProfiles();
      name = all.isEmpty ? '默认' : all.first.name;
      await setActiveProfile(name);
    }
    // 【2026-12-07】必须保留该方案已有的 models 列表 —— 否则
    //   ai_config_page._save() 先 upsertProfile(models) 再 save(cfg)，
    //   这里会用空 models 覆盖掉刚写进去的多模型数据。
    final all = await loadProfiles();
    ProviderProfile? existing;
    for (final p in all) {
      if (p.name == name) {
        existing = p;
        break;
      }
    }
    await upsertProfile(ProviderProfile(
      name: name,
      config: cfg,
      models: existing?.models ?? const [],
    ));
  }

  /// 清空（「跳过」或「重置」时用）。
  static Future<void> clear() async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_key);
    await sp.remove(_keyProfiles);
    await sp.remove(_keyActiveProfile);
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
