// MCP 插件市场客户端 + 市场页 —— 二代独有（一代没有这个）。
//
// 【为什么单独建市场】
//   主人定论：「应用市场是一代的，插件才是二代的」。一代的插件市场
//   （/api/plugins，kind='plugin' 复用 apps 表）卖的是 JS 技能包；
//   二代彻底转 MCP，插件的最小单位变成「一个 MCP 服务配置」——
//   它不是 zip 包，而是一段 JSON：transport / command / url / env 字段。
//   形态完全不同，硬塞进一代的表里会很脏，所以单独起一个服务：
//     https://agentpad.ddns.ge/mcp-market/api/…
//
// 【一键安装的关键：env 表单】
//   市场条目里声明 `env: [{key, label, required, secret}]`。
//   安装时 App 按这些声明弹表单让用户填 key，填完自动拼成
//   environment / headers —— 用户不需要手抄 JSON、不需要查文档。
//   这是一代「插件市场」没有的能力（JS 插件不需要每用户填 key）。
//
// 【服务端】工作区 `mcp-market/`（纯 Go 标准库，静态二进制），
//   systemd `mcp-market` 监听 127.0.0.1:8102，
//   Apache 反代 `ProxyPass /mcp-market http://127.0.0.1:8102`（不带尾斜杠）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'mcp_client.dart';
import '../theme/theme_store.dart';
import '../ui/design/q_design.dart';

/// 市场服务基址。可用 `--dart-define=MCP_MARKET_BASE=…` 覆盖（自建时用）。
const String kMcpMarketBase = String.fromEnvironment(
  'MCP_MARKET_BASE',
  defaultValue: 'https://agentpad.ddns.ge/mcp-market',
);

/// 市场里一条 MCP 服务。
class MarketServer {
  MarketServer({
    required this.slug,
    required this.name,
    required this.description,
    required this.author,
    required this.transport,
    required this.url,
    required this.command,
    required this.arguments,
    required this.env,
    required this.headers,
    required this.tools,
    required this.tags,
    required this.version,
    required this.homepage,
    required this.installs,
  });

  final String slug;
  final String name;
  final String description;
  final String author;
  final String transport;
  final String url;
  final String command;
  final List<String> arguments;
  final List<MarketEnv> env;
  final List<MarketEnv> headers;
  final List<MarketTool> tools;
  final List<String> tags;
  final String version;
  final String homepage;
  final int installs;

  /// 这个条目需要用户填几个 key。
  int get requiredCount => env.where((e) => e.required).length;

  static MarketServer fromJson(Map<String, dynamic> m) => MarketServer(
        slug: '${m['slug'] ?? ''}',
        name: '${m['name'] ?? ''}',
        description: '${m['description'] ?? ''}',
        author: '${m['author'] ?? ''}',
        transport: '${m['transport'] ?? 'stdio'}',
        url: '${m['url'] ?? ''}',
        command: '${m['command'] ?? ''}',
        arguments:
            (m['arguments'] as List?)?.map((e) => '$e').toList() ?? const [],
        env: (m['env'] as List?)
                ?.whereType<Map>()
                .map((e) => MarketEnv.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        headers: (m['headers'] as List?)
                ?.whereType<Map>()
                .map((e) => MarketEnv.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        tools: (m['tools'] as List?)
                ?.whereType<Map>()
                .map((e) => MarketTool.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        tags: (m['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
        version: '${m['version'] ?? ''}',
        homepage: '${m['homepage'] ?? ''}',
        installs: (m['installs'] as num?)?.toInt() ?? 0,
      );
}

/// 安装时需要用户填写的一项。
class MarketEnv {
  MarketEnv({
    required this.key,
    required this.label,
    required this.required,
    required this.secret,
    required this.placeholder,
  });

  final String key;
  final String label;
  final bool required;
  final bool secret;
  final String placeholder;

  static MarketEnv fromJson(Map<String, dynamic> m) => MarketEnv(
        key: '${m['key'] ?? ''}',
        label: '${m['label'] ?? m['key'] ?? ''}',
        required: m['required'] == true,
        secret: m['secret'] == true,
        placeholder: '${m['placeholder'] ?? ''}',
      );
}

/// 市场条目声称提供的工具。
class MarketTool {
  MarketTool({required this.name, required this.description});

  final String name;
  final String description;

  static MarketTool fromJson(Map<String, dynamic> m) => MarketTool(
        name: '${m['name'] ?? ''}',
        description: '${m['description'] ?? ''}',
      );
}

/// 市场 API。
class McpMarketApi {
  McpMarketApi({http.Client? client, String? base})
      : _http = client ?? http.Client(),
        _base = base ?? kMcpMarketBase;

  final http.Client _http;
  final String _base;

  void close() => _http.close();

  Future<List<MarketServer>> list({String q = '', String sort = 'newest'}) async {
    final uri = Uri.parse('$_base/api/servers').replace(queryParameters: {
      if (q.isNotEmpty) 'q': q,
      'sort': sort,
    });
    final res = await _http.get(uri).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('市场接口 ${res.statusCode}');
    }
    final m = jsonDecode(utf8.decode(res.bodyBytes));
    if (m is! Map) throw Exception('返回格式不对');
    final list = m['list'];
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((e) => MarketServer.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 上架/更新一条（需要服务端 token，一般只在你自己机器上用）。
  Future<void> publish(MarketServer s, {required String token, Map<String, dynamic>? extra}) async {
    final body = <String, dynamic>{
      'slug': s.slug,
      'name': s.name,
      'description': s.description,
      'author': s.author,
      'transport': s.transport,
      'url': s.url,
      'command': s.command,
      'arguments': s.arguments,
      'version': s.version,
      'homepage': s.homepage,
      if (extra != null) ...extra,
    };
    final res = await _http
        .post(
          Uri.parse('$_base/api/publish'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('发布失败 ${res.statusCode}: ${res.body}');
    }
  }

  /// 安装计数 +1（失败静默，不影响安装本身）。
  Future<void> bumpInstall(String slug) async {
    try {
      await _http
          .post(Uri.parse('$_base/api/servers/$slug/install'))
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }
}

// ============================================================
// 市场页
// ============================================================

class McpMarketPage extends StatefulWidget {
  const McpMarketPage({super.key, this.api, this.onBack});
  final McpMarketApi? api;

  /// 【2026-12-11】内嵌 route 页面的返回必须走 AppShell 栈，不能 Navigator.pop（会黑屏）。
  final VoidCallback? onBack;

  @override
  State<McpMarketPage> createState() => _McpMarketPageState();
}

class _McpMarketPageState extends State<McpMarketPage> {
  late final McpMarketApi _api = widget.api ?? McpMarketApi();
  final _searchCtrl = TextEditingController();

  List<MarketServer> _items = const [];
  bool _loading = true;
  String? _error;
  int _sort = 0;
  static const _sortValues = ['newest', 'hot', 'name'];
  static const _sortLabels = ['最新', '热门', '名称'];

  /// 正在安装的 slug（显示转圈 + 防重复点）。
  String? _installing;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _api.close();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _api.list(
        q: _searchCtrl.text.trim(),
        sort: _sortValues[_sort],
      );
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 一键安装：声明了 env 就先弹表单，填完写进 environment/headers。
  Future<void> _install(MarketServer s) async {
    if (_installing != null) return;

    // 已装过同名 slug → 提示覆盖
    final exists = McpManager.instance.configs.any((c) => c.id == 'mkt_${s.slug}');
    if (exists) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => QDialog(
          title: '已安装过',
          message: '「${s.name}」已经装过了，要重新安装（覆盖原配置）吗？',
          confirmText: '覆盖',
          onConfirm: () => Navigator.of(context).pop(true),
          onCancel: () => Navigator.of(context).pop(false),
        ),
      );
      if (ok != true) return;
    }

    // 需要填 key → 弹表单
    Map<String, String> envValues = const {};
    Map<String, String> headerValues = const {};
    final needEnv = s.env.isNotEmpty || s.headers.isNotEmpty;
    if (needEnv) {
      final r = await showDialog<Map<String, String>>(
        context: context,
        builder: (_) => _EnvFormDialog(server: s),
      );
      if (r == null) return;
      // env 与 headers 用同一张表，键名不同不会冲突
      envValues = {
        for (final e in s.env)
          if ((r[e.key] ?? '').isNotEmpty) e.key: r[e.key]!,
      };
      headerValues = {
        for (final h in s.headers)
          if ((r[h.key] ?? '').isNotEmpty) h.key: r[h.key]!,
      };
    }

    setState(() => _installing = s.slug);
    try {
      final args = [...s.arguments];
      // 市场条目里用 {KEY} 占位的地方，替换成用户填的值
      for (var i = 0; i < args.length; i++) {
        for (final e in s.env) {
          final v = envValues[e.key];
          if (v != null) args[i] = args[i].replaceAll('{${e.key}}', v);
        }
      }

      await McpManager.instance.addServer(McpServerConfig(
        // 用 mkt_<slug> 作为本地 id，安装/卸载可识别来源
        id: 'mkt_${s.slug}',
        name: s.name,
        transport: s.transport,
        command: s.command,
        arguments: args,
        environment: envValues,
        url: s.url,
        headers: headerValues,
      ));
      await _api.bumpInstall(s.slug);
      if (!mounted) return;
      setState(() => _installing = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('✅ 已安装「${s.name}」，工具已挂进对话')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _installing = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('安装失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: 'MCP 市场',
      subtitle: '${_items.length} 个插件 · 点安装即用',
      onBack: widget.onBack ?? () => Navigator.of(context).pop(),
      actions: [
        QIconButton(
          icon: Icons.refresh,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
          onTap: _load,
        ),
      ],
      child: Column(
        children: [
          _searchBar(),
          const SizedBox(height: QSpace.md),
          _sortRow(),
          const SizedBox(height: QSpace.md),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
      child: Container(
        decoration: BoxDecoration(
          color: AColors.surface,
          borderRadius: BorderRadius.circular(QRadius.input),
          border: Border.all(color: AColors.lineSoft),
        ),
        child: Row(
          children: [
            const SizedBox(width: QSpace.md),
            Icon(Icons.search, size: 18, color: AColors.muted),
            const SizedBox(width: QSpace.sm),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                style: TextStyle(fontSize: 14, color: AColors.ink),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '搜插件名、能力或作者',
                  hintStyle: TextStyle(fontSize: 14, color: AColors.faint),
                  contentPadding: const EdgeInsets.symmetric(vertical: 13),
                ),
                onSubmitted: (_) => _load(),
              ),
            ),
            if (_searchCtrl.text.isNotEmpty)
              GestureDetector(
                onTap: () {
                  _searchCtrl.clear();
                  _load();
                },
                child: Padding(
                  padding: const EdgeInsets.only(right: QSpace.md),
                  child: Icon(Icons.close, size: 16, color: AColors.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sortRow() {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
        itemCount: _sortLabels.length,
        separatorBuilder: (_, __) => const SizedBox(width: QSpace.sm),
        itemBuilder: (_, i) {
          final selected = i == _sort;
          return GestureDetector(
            onTap: () {
              if (i == _sort) return;
              setState(() => _sort = i);
              _load();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(
                  horizontal: QSpace.lg, vertical: QSpace.sm),
              decoration: BoxDecoration(
                color: selected ? AColors.accent : AColors.surface,
                borderRadius: BorderRadius.circular(QRadius.pill),
                border: Border.all(
                    color: selected ? AColors.accent : AColors.lineSoft),
              ),
              child: Text(
                _sortLabels[i],
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? Colors.white : AColors.muted,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _body() {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null && _items.isEmpty) {
      return QEmpty(
        icon: Icons.cloud_off_outlined,
        text: '市场连不上\n$_error',
        action: QButton(label: '重试', style: QButtonStyle.tonal, onTap: _load),
      );
    }
    if (_items.isEmpty) {
      return const QEmpty(
        icon: Icons.search_off_outlined,
        text: '还没有上架的 MCP 插件',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
          QSpace.page, 0, QSpace.page, QSpace.xxl),
      itemCount: _items.length,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.only(bottom: QSpace.md),
        child: QStaggeredIn(index: i, child: _card(_items[i])),
      ),
    );
  }

  Widget _card(MarketServer s) {
    final busy = _installing == s.slug;
    return QCard(
      padding: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(QSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AColors.accentSoft,
                    borderRadius: BorderRadius.circular(QRadius.icon),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    s.name.isEmpty ? 'M' : s.name.characters.first,
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AColors.accent),
                  ),
                ),
                const SizedBox(width: QSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AColors.ink)),
                      Text(
                        '@${s.author.isEmpty ? '匿名' : s.author}'
                        '${s.version.isEmpty ? '' : ' · v${s.version}'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 10.5, color: AColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: QSpace.sm),
            Text(
              s.description.isEmpty ? '（无简介）' : s.description,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5, height: 1.4, color: AColors.muted),
            ),
            // 标签 + 需要填几个 key
            if (s.tags.isNotEmpty || s.requiredCount > 0) ...[
              const SizedBox(height: QSpace.sm),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final t in s.tags.take(4))
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: AColors.surfaceAlt,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(t,
                          style: TextStyle(
                              fontSize: 10, color: AColors.inkSoft)),
                    ),
                  if (s.requiredCount > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: AColors.violet.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text('需填 ${s.requiredCount} 项',
                          style: TextStyle(
                              fontSize: 10, color: AColors.violet)),
                    ),
                ],
              ),
            ],
            const SizedBox(height: QSpace.sm),
            Row(
              children: [
                Icon(Icons.download_outlined, size: 12, color: AColors.faint),
                const SizedBox(width: 2),
                Text(_fmt(s.installs),
                    style: TextStyle(fontSize: 10.5, color: AColors.faint)),
                const SizedBox(width: QSpace.sm),
                Text(s.transport.toUpperCase(),
                    style: TextStyle(fontSize: 10.5, color: AColors.faint)),
                const Spacer(),
                GestureDetector(
                  onTap: busy ? null : () => _install(s),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md, vertical: 5),
                    decoration: BoxDecoration(
                      color: busy ? AColors.surfaceAlt : AColors.accent,
                      borderRadius: BorderRadius.circular(QRadius.pill),
                    ),
                    child: busy
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 1.5),
                          )
                        : const Text('安装',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.white)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _fmt(int n) {
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}w';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }
}

// ============================================================
// 安装时填 key 的表单
// ============================================================

class _EnvFormDialog extends StatefulWidget {
  const _EnvFormDialog({required this.server});
  final MarketServer server;

  @override
  State<_EnvFormDialog> createState() => _EnvFormDialogState();
}

class _EnvFormDialogState extends State<_EnvFormDialog> {
  late final Map<String, TextEditingController> _ctrls = {
    for (final e in [...widget.server.env, ...widget.server.headers])
      e.key: TextEditingController(),
  };
  bool _obscure = true;

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final all = [...widget.server.env, ...widget.server.headers];
    return Dialog(
      backgroundColor: AColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(QRadius.sheet),
      ),
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('配置「${widget.server.name}」',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink)),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                      size: 16,
                      color: AColors.muted,
                    ),
                    tooltip: _obscure ? '显示密钥' : '隐藏密钥',
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '这个插件要你填 ${all.length} 项配置。密钥只存本机，不会上传。',
                style: TextStyle(
                    fontSize: 11.5, height: 1.5, color: AColors.muted),
              ),
              const SizedBox(height: QSpace.md),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in all) ...[
                      Text(e.label + (e.required ? ' *' : ''),
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: AColors.muted)),
                      const SizedBox(height: 5),
                      Container(
                        decoration: BoxDecoration(
                          color: AColors.surfaceAlt,
                          borderRadius:
                              BorderRadius.circular(QRadius.input),
                        ),
                        child: TextField(
                          controller: _ctrls[e.key],
                          obscureText: e.secret && _obscure,
                          style: TextStyle(
                              fontSize: 13, color: AColors.ink),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: e.placeholder,
                            hintStyle: TextStyle(
                                fontSize: 12, color: AColors.faint),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: QSpace.md, vertical: 12),
                          ),
                        ),
                      ),
                      const SizedBox(height: QSpace.md),
                    ],
                  ],
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: QButton(
                      label: '取消',
                      style: QButtonStyle.outline,
                      pill: true,
                      expand: true,
                      onTap: () => Navigator.of(context).pop(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: QButton(
                      label: '安装',
                      pill: true,
                      expand: true,
                      onTap: () {
                        final bad = all.any((e) =>
                            e.required &&
                            (_ctrls[e.key]?.text.trim().isEmpty ?? true));
                        if (bad) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('带 * 的项都要填')),
                          );
                          return;
                        }
                        Navigator.of(context).pop({
                          for (final e in all)
                            e.key: _ctrls[e.key]!.text.trim(),
                        });
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}