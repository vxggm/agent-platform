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

// 【内置官方模型配置（2026-12-12 彻底换代：kami → miaoda）】
//
//   二代官方模型 = miaoda AI 开放平台（一套密钥 / 一份余额 / 多模型）：
//     URL = https://backend.miaoda.online/projects/supabase362557839824171008/functions/v1/openai-compatible/v1
//     key = sk-miaoda-jm2n26r5vqs9vi0ywu（官方公共渠道，非用户私有凭据）
//     账户接口（余额/兑换/充值）= .../functions/v1/account-api
//   旧的 kami apihub（agentpad.ddns.ge/kami/api/hub/v1 + @@USER_TOKEN@@）
//   整套废弃：不再是单模型/单密钥/单网址，设置里的「显示一代官方模型」开关也删除。
//
//   官方模型不做成「开关注入」，而是常驻为一条名为「官方模型」的方案：
//   打开模型选择列表 / 方案管理就能看到，受统一 URL + key 机制约束。

/// 二代官方 OpenAI 兼容网关（miaoda）。
const String kOfficialBaseUrl =
    'https://backend.miaoda.online/projects/supabase362557839824171008/functions/v1/openai-compatible/v1';

/// 二代官方账户接口（余额 / 兑换 / 充值指引）。
const String kOfficialAccountBase =
    'https://backend.miaoda.online/projects/supabase362557839824171008/functions/v1/account-api';

/// 二代官方统一密钥（公用渠道 key，按真实账号扣费）。
const String kOfficialApiKey = 'sk-miaoda-jm2n26r5vqs9vi0ywu';

/// 官方充值页（来自 account-api /v1/balance 的 recharge_url）。
const String kOfficialRechargeUrl = 'https://shop.luadec.com/links/40991A36';

/// 官方方案预置的常用模型（真实 id，取自 /v1/models 实时返回）。
/// 仅用于「打开列表即可看到」；完整 75 款可在配置页「获取模型列表」实时拉。
const List<String> kOfficialModelIds = <String>[
  'deepseek-v4-pro-0813', 'deepseek-v4.1-flash', 'deepseek-chat',
  'deepseek-reasoner', 'deepseek-r1', 'deepseek-v3.2',
  'gpt-6', 'gpt-5', 'gpt-5-mini', 'gpt-4.1', 'gpt-4o',
  'o1', 'o3', 'o3-mini', 'o4-mini',
  'claude-4-sonnet', 'claude-4-opus', 'claude-3-5-sonnet',
  'gemini-2.5-pro', 'gemini-2.5-flash', 'gemini-2.0-flash',
  'qwen-max', 'qwen3-72b', 'qwen-plus',
  'glm-4-plus', 'moonshot-v1-128k',
  'minimax-m4', 'minimax-m2.5', 'hunyuan-pro', 'llama-4-70b',
];

/// 一个模型档案（照二代 core_proxy.ModelProfile）。
///
/// 【为什么不再是裸 String】
///   二代 provider.models 是 **对象数组**，每条带自己的 id / 展示名 /
///   上下文长度等元数据；模型选择列表里的「上下文 128K」小胶囊、
///   按 listedName 显示都是从这里读的。我们原来只存 id 字符串，
///   UI 只能显示 id、也没法承载元数据。
///
/// 【JSON 兼容】
///   旧版本存的是 `["gpt-4o","claude-..."]` 纯字符串数组，
///   [fromJson] 见到 String 就升格成 `ModelProfile(id: s)`，
///   老用户数据不会丢。
class ModelProfile {
  const ModelProfile({
    required this.id,
    this.listedName,
    this.contextWindow,
  });

  /// 真正发给接口的模型 id。
  final String id;

  /// 服务商给出的展示名（没有就用 id）。
  final String? listedName;

  /// 上下文窗口 token 数（拿不到就是 null，UI 不显示该胶囊）。
  final int? contextWindow;

  /// 列表里显示的名字。
  String get displayName =>
      (listedName == null || listedName!.isEmpty) ? id : listedName!;

  /// 上下文长度的可读写法：128K / 1M。
  String? get contextLabel {
    final c = contextWindow;
    if (c == null || c <= 0) return null;
    if (c >= 1000000) {
      final m = c / 1000000;
      return '${m.toStringAsFixed(m == m.roundToDouble() ? 0 : 1)}M';
    }
    if (c >= 1000) {
      final k = c / 1000;
      return '${k.toStringAsFixed(k == k.roundToDouble() ? 0 : 0)}K';
    }
    return '$c';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (listedName != null && listedName!.isNotEmpty)
          'listedName': listedName,
        if (contextWindow != null && contextWindow! > 0)
          'contextWindow': contextWindow,
      };

  static ModelProfile? fromJson(Object? raw) {
    if (raw is String) {
      final s = raw.trim();
      return s.isEmpty ? null : ModelProfile(id: s);
    }
    if (raw is Map) {
      final m = Map<String, dynamic>.from(raw);
      final id = '${m['id'] ?? m['modelId'] ?? ''}'.trim();
      if (id.isEmpty) return null;
      final listed = '${m['listedName'] ?? m['name'] ?? ''}'.trim();
      final ctx = m['contextWindow'];
      return ModelProfile(
        id: id,
        listedName: listed.isEmpty ? null : listed,
        contextWindow: ctx is int ? ctx : null,
      );
    }
    return null;
  }

  static List<ModelProfile> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <ModelProfile>[];
    final seen = <String>{};
    for (final e in raw) {
      final p = fromJson(e);
      if (p == null) continue;
      if (!seen.add(p.id)) continue;
      out.add(p);
    }
    return out;
  }

  @override
  bool operator ==(Object other) => other is ModelProfile && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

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
    List<ModelProfile>? models,
  }) : models = (models == null || models.isEmpty)
            ? const []
            : List<ModelProfile>.unmodifiable(models);

  final String name;
  final ProviderConfig config;

  /// 该渠道下可选的模型档案列表（二代 provider.models）。
  /// 空 = 用 config.model 单条（旧数据兼容）。
  final List<ModelProfile> models;

  /// 有效模型列表：models 非空用它，否则退化成 [config.model]。
  List<ModelProfile> get effectiveModels => models.isNotEmpty
      ? models
      : (config.model.isEmpty
          ? const []
          : [ModelProfile(id: config.model)]);

  /// 已配置模型的 id 集合（多选弹层用来去重）。
  Set<String> get modelIds => {for (final m in effectiveModels) m.id};

  Map<String, dynamic> toJson() => {
        'name': name,
        ...ConfigStore.toJson(config),
        if (models.isNotEmpty)
          'models': [for (final m in models) m.toJson()],
      };

  ProviderProfile copyWith({
    String? name,
    ProviderConfig? config,
    List<ModelProfile>? models,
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

  /// 覆盖本方案的模型列表（多选保存用）。
  ProviderProfile withModels(List<ModelProfile> list) =>
      copyWith(models: list);

  static ProviderProfile fromJson(Map<String, dynamic> m) {
    return ProviderProfile(
      name: (m['name'] as String?) ?? '未命名',
      config: ConfigStore.fromJson(m),
      models: ModelProfile.listFromJson(m['models']),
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

  /// 官方方案名（常驻方案，打开模型列表即可见）。
  static const officialProfileName = '官方模型';

  /// 二代官方方案（miaoda：统一 URL + 统一 key + 多模型）。
  static ProviderProfile officialProfile() => ProviderProfile(
        name: officialProfileName,
        config: ProviderConfig(
          kind: ProviderKind.openaiChat,
          baseUrl: kOfficialBaseUrl,
          apiKey: kOfficialApiKey,
          model: 'deepseek-v4.1-flash',
        ),
        models: [for (final id in kOfficialModelIds) ModelProfile(id: id)],
      );

  /// 官方方案是否为旧版（kami / @@USER_TOKEN@@）——存量用户要升级。
  static bool _isStaleOfficial(ProviderProfile p) =>
      p.name == officialProfileName &&
      (p.config.baseUrl != kOfficialBaseUrl ||
          p.config.apiKey == '@@USER_TOKEN@@');

  // ---------------- 多方案 ----------------

  /// 读全部方案时，保证「官方模型」常驻第一条。
  ///
  /// 【2026-12-12 换代】
  ///   · 不再有「显示官方模型」开关 —— 官方模型永远在列表里。
  ///   · 存量旧 kami 官方方案（旧 URL / @@USER_TOKEN@@）自动替换成 miaoda 新版。
  ///   · 用户自建方案不受影响；用户改过官方方案的模型列表会保留。
  static List<ProviderProfile> _withOfficial(List<ProviderProfile> list) {
    final fresh = officialProfile();
    final i = list.indexWhere((p) => p.name == officialProfileName);
    if (i < 0) return [fresh, ...list];
    final out = [...list];
    if (_isStaleOfficial(out[i])) {
      // 旧官方方案：整条换成新版（保留用户选过的当前模型，若仍在新列表里）。
      final oldModel = out[i].config.model;
      final keepModel = fresh.modelIds.contains(oldModel);
      out[i] = fresh.copyWith(
        config: keepModel ? fresh.config.copyWith(model: oldModel) : fresh.config,
      );
    }
    // 官方方案永远排第一。
    final official = out.removeAt(i);
    return [official, ...out];
  }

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
          if (out.isNotEmpty) return _withOfficial(out);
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
          return _withOfficial([one]);
        }
      } catch (_) {}
    }
    return _withOfficial(const []);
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
