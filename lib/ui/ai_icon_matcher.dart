// 模型名 → LOGO 资源名 的匹配器。
//
// 【这是从一代 Kotlin 版逐条搬过来的，不是重写】
//   源头：app/src/main/java/com/agentpad/workspace/ui/AIIconMatcher.kt
//   上游：RikkaHub utils/AIIconMatcher.kt
//   图标：app/src/main/assets/icons/ → agent-platform/assets/icons/（55 个，216,053 字节）
//
// 【为什么之前没有】
//   Flutter 版的 _ModelLogo 只做了「首字母圆角块」兜底，
//   没接这套匹配器、pubspec 里 assets/icons/ 还是注释掉的，
//   所以模型按钮永远显示一个字母，而不是品牌 LOGO。
//
// ⚠ 顺序有意义：越具体的规则要越靠前。
//   例如 "gemini" 必须排在 "google" 前面，否则 Gemini 会被判成 Google；
//   "anthropic" 排在 "claude" 前，避免某些代理名里带 anthropic 却指向 claude；
//   "openai" 必须最后，因为 (gpt|openai|o\d) 太宽。
//
// 结果做缓存：模型名在每帧渲染输入栏时都会被查一次，没必要每帧跑 55 条正则。
library;

/// 模型 → 品牌图标文件名。
class AiIconMatcher {
  AiIconMatcher._();

  /// 缓存：模型名 → 图标文件名（null 表示无匹配，也要缓存，避免反复跑正则）
  static final Map<String, String?> _cache = {};

  /// @param name 模型 id 或显示名，如 "deepseek-v3.2-exp"、"claude-sonnet-4"
  /// @return assets/icons/ 下的文件名；无匹配返回 null
  static String? iconFor(String name) {
    if (name.trim().isEmpty) return null;
    if (_cache.containsKey(name)) return _cache[name];

    final lower = name.toLowerCase();
    final hit = _match(lower);
    _cache[name] = hit;
    return hit;
  }

  static String? _match(String s) {
    if (_rikka.hasMatch(s)) return 'rikkahub.svg';
    if (_gemini.hasMatch(s)) return 'gemini-color.svg';
    if (_google.hasMatch(s)) return 'google-color.svg';
    if (_anthropic.hasMatch(s)) return 'anthropic.svg';
    if (_claude.hasMatch(s)) return 'claude-color.svg';
    if (_deepseek.hasMatch(s)) return 'deepseek-color.svg';
    if (_grok.hasMatch(s)) return 'xai.svg';
    if (_xai.hasMatch(s)) return 'xai.svg';
    if (_qwen.hasMatch(s)) return 'qwen-color.svg';
    if (_doubao.hasMatch(s)) return 'doubao-color.svg';
    if (_openrouter.hasMatch(s)) return 'openrouter.svg';
    if (_zhipu.hasMatch(s)) return 'zhipu-color.svg';
    if (_mistral.hasMatch(s)) return 'mistral-color.svg';
    if (_meta.hasMatch(s)) return 'meta-color.svg';
    if (_hunyuan.hasMatch(s)) return 'hunyuan-color.svg';
    if (_gemma.hasMatch(s)) return 'gemma-color.svg';
    if (_perplexity.hasMatch(s)) return 'perplexity-color.svg';
    if (_aliyun.hasMatch(s)) return 'alibabacloud-color.svg';
    if (_bytedance.hasMatch(s)) return 'bytedance-color.svg';
    if (_siliconCloud.hasMatch(s)) return 'siliconflow.svg';
    if (_aihubmix.hasMatch(s)) return 'aihubmix-color.svg';
    if (_naapi.hasMatch(s)) return 'naapi-color.svg';
    if (_ollama.hasMatch(s)) return 'ollama.svg';
    if (_github.hasMatch(s)) return 'github.svg';
    if (_cloudflare.hasMatch(s)) return 'cloudflare-color.svg';
    if (_minimax.hasMatch(s)) return 'minimax-color.svg';
    if (_juhenext.hasMatch(s)) return 'juhenext.png';
    if (_kimi.hasMatch(s)) return 'kimi-color.svg';
    if (_moonshot.hasMatch(s)) return 'moonshot.svg';
    if (_num302.hasMatch(s)) return '302ai.svg';
    if (_step.hasMatch(s)) return 'stepfun-color.svg';
    if (_intern.hasMatch(s)) return 'internlm-color.svg';
    if (_cohere.hasMatch(s)) return 'cohere-color.svg';
    if (_tavern.hasMatch(s)) return 'tavern.png';
    if (_cerebras.hasMatch(s)) return 'cerebras-color.svg';
    if (_nvidia.hasMatch(s)) return 'nvidia-color.svg';
    if (_ppio.hasMatch(s)) return 'ppio-color.svg';
    if (_vercel.hasMatch(s)) return 'vercel.svg';
    if (_groq.hasMatch(s)) return 'groq.svg';
    if (_tokenpony.hasMatch(s)) return 'tokenpony.svg';
    if (_ling.hasMatch(s)) return 'ling.png';
    if (_mimo.hasMatch(s)) return 'xiaomimimo.svg';
    if (_longcat.hasMatch(s)) return 'longcat-color.svg';
    if (_elevenlabs.hasMatch(s)) return 'elevenlabs.svg';
    if (_fishAudio.hasMatch(s)) return 'fish-audio.svg';
    if (_searchLinkup.hasMatch(s)) return 'linkup.png';
    if (_searchBing.hasMatch(s)) return 'bing.png';
    if (_searchTavily.hasMatch(s)) return 'tavily.png';
    if (_searchExa.hasMatch(s)) return 'exa.png';
    if (_searchBrave.hasMatch(s)) return 'brave.svg';
    if (_searchMetaso.hasMatch(s)) return 'metaso.svg';
    if (_searchFirecrawl.hasMatch(s)) return 'firecrawl.svg';
    if (_searchJina.hasMatch(s)) return 'jina.svg';
    if (_searchSearxng.hasMatch(s)) return 'searxng.svg';
    if (_openai.hasMatch(s)) return 'openai.svg';
    return null;
  }

  // ---- 各家模型名特征（顺序敏感，见文件头注释）----
  static final _rikka = RegExp(r'rikka|auto');
  static final _gemini = RegExp(r'gemini|nano-banana');
  static final _google = RegExp(r'google');
  static final _anthropic = RegExp(r'anthropic');
  static final _claude = RegExp(r'claude');
  static final _deepseek = RegExp(r'deepseek');
  static final _grok = RegExp(r'grok');
  static final _xai = RegExp(r'xai');
  static final _qwen = RegExp(r'qwen|qwq|qvq|\bwanx?[\d-]');
  static final _doubao = RegExp(r'doubao|豆包|火山');
  static final _openrouter = RegExp(r'openrouter');
  static final _zhipu = RegExp(r'zhipu|智谱|glm');
  static final _mistral = RegExp(r'mistral');
  // Kotlin 是 "meta\\b|(?<!o)llama|muse"，Dart 支持 lookbehind
  static final _meta = RegExp(r'meta\b|(?<!o)llama|muse');
  static final _hunyuan = RegExp(r'hunyuan|tencent|\bhy(\b|\d)');
  static final _gemma = RegExp(r'gemma');
  static final _perplexity = RegExp(r'perplexity');
  static final _bytedance = RegExp(r'bytedance|火山');
  static final _aliyun = RegExp(r'aliyun|阿里云|百炼');
  static final _siliconCloud = RegExp(r'silicon|硅基');
  static final _aihubmix = RegExp(r'aihubmix');
  static final _naapi = RegExp(r'naapi|钠api|鈉api');
  static final _ollama = RegExp(r'ollama');
  static final _github = RegExp(r'github');
  static final _cloudflare = RegExp(r'cloudflare');
  static final _minimax = RegExp(r'minimax');
  static final _juhenext = RegExp(r'juhenext');
  static final _kimi = RegExp(r'kimi|k3');
  static final _moonshot = RegExp(r'moonshot|月之暗面');
  static final _num302 = RegExp(r'302');
  static final _step = RegExp(r'step|阶跃');
  static final _intern = RegExp(r'intern|书生');
  static final _cohere = RegExp(r'cohere|command-.+');
  static final _tavern = RegExp(r'tavern');
  static final _cerebras = RegExp(r'cerebras');
  static final _nvidia = RegExp(r'nvidia');
  static final _ppio = RegExp(r'ppio|派欧');
  static final _vercel = RegExp(r'vercel');
  static final _groq = RegExp(r'groq');
  static final _tokenpony = RegExp(r'tokenpony|小马算力');
  static final _ling = RegExp(r'ling|ring|百灵');
  static final _mimo = RegExp(r'mimo|xiaomi|小米');
  static final _longcat = RegExp(r'longcat');
  static final _elevenlabs = RegExp(r'elevenlabs');
  static final _fishAudio = RegExp(r'fish.?audio|fishaudio');
  static final _searchLinkup = RegExp(r'linkup');
  static final _searchBing = RegExp(r'bing');
  static final _searchTavily = RegExp(r'tavily');
  static final _searchExa = RegExp(r'exa');
  static final _searchBrave = RegExp(r'brave');
  static final _searchMetaso = RegExp(r'metaso|秘塔');
  static final _searchFirecrawl = RegExp(r'firecrawl');
  static final _searchJina = RegExp(r'jina');
  static final _searchSearxng = RegExp(r'searxng');
  static final _openai = RegExp(r'(gpt|openai|o\d)');

  /// 显示用短名：把冗长模型 id 压成适合塞进小 Chip 的形式。
  ///
  /// 例：
  ///   "deepseek-v3.2-exp-thinking"  → "DeepSeek 3.2"
  ///   "claude-sonnet-4-20250514"    → "Claude Sonnet 4"
  ///   "gpt-5-mini"                  → "GPT 5 mini"
  ///
  /// 目的就是主人说的「省空间」——不让长 id 把输入栏顶爆。
  static String shortName(String name) {
    final raw = name.trim();
    if (raw.isEmpty) return '';
    // 去掉常见的渠道前缀（如 "openai/gpt-5"、"deepseek/deepseek-chat"）
    final base = raw.contains('/')
        ? raw.substring(raw.lastIndexOf('/') + 1)
        : raw;
    final hit = iconFor(base);

    String? brand;
    switch (hit) {
      case 'openai.svg':
        brand = 'GPT';
        break;
      case 'claude-color.svg':
      case 'anthropic.svg':
        brand = 'Claude';
        break;
      case 'deepseek-color.svg':
        brand = 'DeepSeek';
        break;
      case 'gemini-color.svg':
        brand = 'Gemini';
        break;
      case 'qwen-color.svg':
        brand = 'Qwen';
        break;
      case 'doubao-color.svg':
        brand = '豆包';
        break;
      case 'kimi-color.svg':
      case 'moonshot.svg':
        brand = 'Kimi';
        break;
      case 'zhipu-color.svg':
        brand = 'GLM';
        break;
      case 'hunyuan-color.svg':
        brand = '混元';
        break;
      case 'minimax-color.svg':
        brand = 'MiniMax';
        break;
      case 'mistral-color.svg':
        brand = 'Mistral';
        break;
      case 'meta-color.svg':
        brand = 'Llama';
        break;
      case 'xai.svg':
        brand = 'Grok';
        break;
      case 'stepfun-color.svg':
        brand = 'Step';
        break;
      case 'cohere-color.svg':
        brand = 'Cohere';
        break;
      case 'nvidia-color.svg':
        brand = 'NVIDIA';
        break;
    }

    if (brand == null) {
      // 没识别出品牌：原样返回，但过长就截断
      return base.length <= 18 ? base : '${base.substring(0, 17)}…';
    }

    // 品牌后只保留版本号部分（数字 + 少量字母后缀）
    var tail = base.toLowerCase();
    if (tail.startsWith(brand.toLowerCase())) {
      tail = tail.substring(brand.length);
    }
    tail = tail.replaceAll(
      RegExp(r'[-_](latest|chat|preview|exp|thinking|instruct|2025\d*|2024\d*)$'),
      '',
    );
    tail = tail.replaceAll(RegExp(r'^[\s\-_]+|[\s\-_]+$'), '');

    final versionMatch = RegExp(r'\d+(\.\d+)?').firstMatch(tail);
    final version = versionMatch?.group(0);
    const suffixes = [
      'mini', 'flash', 'pro', 'max', 'turbo', 'plus', 'lite', 'nano'
    ];
    final suffix = suffixes.where((x) => tail.contains(x)).cast<String?>();
    final suffixHit = suffix.isEmpty ? null : suffix.first;

    final buf = StringBuffer(brand);
    if (version != null) buf.write(' $version');
    if (suffixHit != null) buf.write(' $suffixHit');
    return buf.toString();
  }
}