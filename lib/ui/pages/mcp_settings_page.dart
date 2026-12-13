// MCP 插件页 —— 照一代 McpActivity.kt 的**视觉语言**重做。
//
// 【主人的原话（必须记住）】
//   「一代不只有服务端，一代明明有客户端，而且他 UI 要比你这个要好 1 万倍」
//   `「我不是要你添加服务端」`
//   → 所以：**不加服务端**，只把界面做成一代那个样子。
//   一代的客户端 UI 好在哪：它不是一个 QCard 里塞一行字 + Switch，
//   而是「图标盒子 + 主标题 + 说明副行 + 右侧开关」的完整卡片，
//   每条都带状态徽标（运行中/工具数）+ 一排文字 chip（测试刷新/编辑/删除），
//   空态是「大图标 + 标题 + 说明 + 居中的大按钮」。
//
// 【一代真源对照】
//   McpActivity.kt:304-347  RemoteCard —— 图标盒子 + 名称/URL + Switch
//                                        + StatusBadge（N 个工具 / 连接失败）
//                                        + MiniChip 三连（测试刷新/编辑/删除）
//   McpActivity.kt:350-361  MiniChip   —— 圆角胶囊，10% 底色
//   McpActivity.kt:241-244  EmptyState —— 图标 + 标题 + 说明 + 大按钮
//
// 【本版不做的】
//   · 一代的「本机作为 MCP 服务端」整段（主人明确不要）
//   · 五个空框的表单（改成三种入口，见 _pickAddMode）
import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/mcp_client.dart';
import '../../agent/mcp_market.dart';
import 'mcp_loading_session.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class McpSettingsPage extends StatefulWidget {
  const McpSettingsPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<McpSettingsPage> createState() => _McpSettingsPageState();
}

class _McpSettingsPageState extends State<McpSettingsPage> {
  bool _loading = true;
  List<McpServerConfig> _configs = const [];
  Map<String, Map<String, dynamic>> _status = const {};

  /// 【2026-12-13】发布令牌（用户自填，存本机；发布 MCP 到市场用，绝不硬编码）。
  String _publishToken = '';

  /// 正在探测的 id（一代 probingId）。
  String? _probing;

  @override
  void initState() {
    super.initState();
    McpMarketApi.loadPublishToken().then((t) {
      if (mounted) setState(() => _publishToken = t ?? '');
    });
    _load();
  }

  /// 【2026-12-13】填/改 MCP 市场发布令牌（存本机 SharedPreferences）。
  Future<void> _editPublishToken() async {
    final ctrl = TextEditingController(text: _publishToken);
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '发布令牌',
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '服务器 /etc/mcp-market.env 里 MCP_MARKET_TOKEN 的值',
          ),
        ),
        confirmText: '保存',
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    final v = ctrl.text.trim();
    ctrl.dispose();
    if (saved != true) return;
    await McpMarketApi.savePublishToken(v);
    if (mounted) setState(() => _publishToken = v);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(v.isEmpty ? '已清除发布令牌' : '发布令牌已保存到本机')),
      );
    }
  }

  Future<void> _load({bool reconnect = false}) async {
    // 【2026-12-12】先只加载配置（秒返回），页面立刻出列表，不再全量校验卡死。
    await McpManager.instance.loadConfigsOnly();
    if (!mounted) return;
    setState(() {
      _configs = McpManager.instance.configs;
      _status = {
        for (final s in McpManager.instance.serverStatuses()) '${s['id']}': s,
      };
      _loading = false;
    });

    // 后台并行连接（不 await 完成）：状态逐条刷新，页面不卡。
    McpManager.instance.connectLoadedAsync();
    _pollStatus();
  }

  /// 后台连接期间定时刷新状态徽标（连接中→已连接/失败）。
  int _pollTicks = 0;
  void _pollStatus() {
    _pollTicks = 0;
    Timer.periodic(const Duration(milliseconds: 800), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      _pollTicks++;
      if (mounted) {
        setState(() {
          _status = {
            for (final s in McpManager.instance.serverStatuses()) '${s['id']}': s,
          };
        });
      }
      // stdio 拉包最多 30s，轮询 40 次（32s）后停。
      if (_pollTicks >= 40) t.cancel();
    });
  }

  /// 一代「测试 & 刷新工具」：后台重连 + 轮询状态，不卡按钮。
  Future<void> _probe(McpServerConfig cfg) async {
    setState(() => _probing = cfg.id);
    // 后台重连，不阻塞 UI（setEnabled 内部会 connect，最多 30s）。
    McpManager.instance.setEnabled(cfg.id, true);
    _pollStatus();
    // 轮询到连接结束（status != connecting）后清探测态 + 报结果。
    var ticks = 0;
    Timer.periodic(const Duration(milliseconds: 800), (t) {
      ticks++;
      final st = McpManager.instance.serverStatuses()
          .firstWhere((s) => s['id'] == cfg.id, orElse: () => const {});
      final status = '${st['status'] ?? ''}';
      if (status != 'connecting' || ticks >= 45) {
        t.cancel();
        if (!mounted) return;
        setState(() => _probing = null);
        final tools = '${st['tools'] ?? 0}';
        final err = '${st['error'] ?? ''}';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(err.isNotEmpty && err != 'null'
                ? '连接失败：$err'
                : '已连接（$tools 个工具）'),
          ),
        );
      }
    });
  }

  Future<void> _toggle(McpServerConfig cfg) async {
    await McpManager.instance.setEnabled(cfg.id, !cfg.enabled);
    await _load();
  }

  Future<void> _remove(McpServerConfig cfg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除 MCP',
        message: '确定删除「${cfg.name}」？它的工具会立刻从 AI 工具列表消失。',
        danger: true,
        confirmText: '删除',
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    await McpManager.instance.removeServer(cfg.id);
    await _load();
  }

  /// 一代「编辑」：目前只做重命名（其它字段交给删除重装，比给一堆空框友好）。
  Future<void> _edit(McpServerConfig cfg) async {
    final ctrl = TextEditingController(text: cfg.name);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => QDialog(
        title: '重命名',
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '显示名称'),
        ),
        confirmText: '保存',
        onConfirm: () => Navigator.of(context).pop(ctrl.text.trim()),
        onCancel: () => Navigator.of(context).pop(),
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == cfg.name) return;
    await McpManager.instance.addServer(McpServerConfig(
      id: cfg.id,
      name: name,
      transport: cfg.transport,
      command: cfg.command,
      arguments: cfg.arguments,
      environment: cfg.environment,
      url: cfg.url,
      headers: cfg.headers,
      enabled: cfg.enabled,
    ));
    await _load();
  }

  Future<void> _openMarket() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const McpMarketPage()),
    );
    await _load();
  }

  /// 一行命令解析（stdio）。
  Future<void> _addStdio() async {
    final ctrls = [TextEditingController(), TextEditingController()];
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _AddDialog(
        title: '添加本地 MCP',
        hint: '填启动命令，形如\nnpx -y @modelcontextprotocol/server-filesystem /sdcard',
        labels: const ['名称', '启动命令'],
        required: const [true, true],
        hints: const ['如「本地文件」', '整行命令，空格分隔'],
        ctrls: ctrls,
        lastMaxLines: 2,
      ),
    );
    final name = ctrls[0].text.trim();
    final raw = ctrls[1].text.trim();
    for (final c in ctrls) {
      c.dispose();
    }
    if (ok != true || raw.isEmpty) return;
    final parts = raw.split(RegExp(r'\s+'));
    await McpManager.instance.addServer(McpServerConfig(
      id: 'mcp_${DateTime.now().millisecondsSinceEpoch}',
      name: name.isEmpty ? parts.first : name,
      transport: 'stdio',
      command: parts.first,
      arguments: parts.length > 1 ? parts.sublist(1) : const [],
    ));
    await _load();
  }

  /// 远程端点（一代 RemoteEditDialog：名称 / URL / Token / 是否暴露）。
  Future<void> _addRemote() async {
    final ctrls = [
      TextEditingController(),
      TextEditingController(),
      TextEditingController(),
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _AddDialog(
        title: '添加远程 MCP',
        hint: '填对方给你的 Streamable HTTP 端点，形如\nhttps://example.com/mcp',
        labels: const ['名称', '服务地址', '令牌（可选）'],
        required: const [true, true, false],
        hints: const ['如「高德地图」', 'https://…/mcp', '留空则不鉴权'],
        ctrls: ctrls,
      ),
    );
    final name = ctrls[0].text.trim();
    final url = ctrls[1].text.trim();
    final token = ctrls[2].text.trim();
    for (final c in ctrls) {
      c.dispose();
    }
    if (ok != true) return;
    if (!url.startsWith('http')) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('地址需以 http:// 或 https:// 开头')),
      );
      return;
    }
    await McpManager.instance.addServer(McpServerConfig(
      id: 'mcp_${DateTime.now().millisecondsSinceEpoch}',
      name: name.isEmpty ? url : name,
      transport: 'http',
      url: url,
      headers: token.isEmpty ? const {} : {'Authorization': 'Bearer $token'},
    ));
    await _load();
  }

  Future<void> _pickAddMode() async {
    final mode = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(QRadius.sheet)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: QSpace.sm),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AColors.lineSoft,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(height: QSpace.md),
            _modeTile(
              icon: Icons.storefront_outlined,
              title: '从市场安装',
              subtitle: '推荐。现成插件点一下装好，要 key 的会弹表单',
              color: AColors.accent,
              onTap: () => Navigator.of(context).pop('market'),
            ),
            _modeTile(
              icon: Icons.link,
              title: '添加远程服务',
              subtitle: '对方给了你一个 /mcp 地址',
              color: AColors.violet,
              onTap: () => Navigator.of(context).pop('remote'),
            ),
            _modeTile(
              icon: Icons.terminal,
              title: '添加本地命令',
              subtitle: '自己跑一个 MCP 进程（npx / uvx / python）',
              color: AColors.inkSoft,
              onTap: () => Navigator.of(context).pop('stdio'),
            ),
            const SizedBox(height: QSpace.md),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (mode) {
      case 'market':
        await _openMarket();
      case 'remote':
        await _addRemote();
      case 'stdio':
        await _addStdio();
    }
  }

  Widget _modeTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: QSpace.page,
          vertical: QSpace.sm,
        ),
        child: Row(
          children: [
            _IconBox(icon: icon, color: color),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink)),
                  Text(subtitle,
                      style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: AColors.faint),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: 'MCP 插件',
      subtitle: '逛市场装插件，或接入别人的 MCP 服务',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.key_outlined,
          tooltip: '发布令牌',
          background: Colors.transparent,
          onTap: _editPublishToken,
        ),
        QIconButton(
          icon: Icons.terminal,
          tooltip: '加载会话',
          background: Colors.transparent,
          onTap: () => McpLoadingSession.open(context),
        ),
        QIconButton(
          icon: Icons.add,
          tooltip: '添加',
          background: Colors.transparent,
          onTap: _pickAddMode,
        ),
      ],
      child: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                QSpace.page,
                0,
                QSpace.page,
                QSpace.xxl,
              ),
              children: [
                // ---- 市场入口（一代 EmptyState 那种「大块可点区」的写法）----
                QStaggeredIn(index: 0, child: _marketCard()),
                const SizedBox(height: 22),

                // ---- 已接入（一代 RemoteCard 列表）----
                _SectionLabel(
                  '已接入的 MCP Server',
                  trailing: _configs.isEmpty
                      ? null
                      : Text('${_configs.length} 个',
                          style: TextStyle(
                              fontSize: 11.5, color: AColors.faint)),
                ),
                const SizedBox(height: 10),
                if (_configs.isEmpty)
                  _EmptyState(
                    icon: Icons.extension_outlined,
                    title: '还没有接入任何 MCP',
                    subtitle: '先从上面的市场装一个，或点右上「+ 添加」',
                    buttonText: '逛逛市场',
                    onTap: _openMarket,
                  )
                else
                  for (var i = 0; i < _configs.length; i++) ...[
                    QStaggeredIn(
                        index: 1 + i, child: _remoteCard(_configs[i])),
                    const SizedBox(height: 10),
                  ],

                const SizedBox(height: 18),
                _helpCard(),
              ],
            ),
    );
  }

  // ---------------- 市场入口卡片 ----------------

  Widget _marketCard() {
    return QCard(
      onTap: _openMarket,
      padding: EdgeInsets.zero,
      child: Container(
        padding: const EdgeInsets.all(QSpace.lg),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(QRadius.card),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AColors.accent.withValues(alpha: 0.14),
              AColors.violet.withValues(alpha: 0.09),
            ],
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: AColors.accent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(13),
              ),
              child:
                  Icon(Icons.storefront, size: 24, color: AColors.accent),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('MCP 插件市场',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink)),
                  const SizedBox(height: 4),
                  Text('现成插件一键安装，需要 key 的会弹表单让你填',
                      style: TextStyle(
                          fontSize: 11.5,
                          height: 1.4,
                          color: AColors.muted)),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, size: 14, color: AColors.faint),
          ],
        ),
      ),
    );
  }

  // ---------------- 单个 MCP 卡片（一代 RemoteCard 1:1）----------------

  Widget _remoteCard(McpServerConfig cfg) {
    final st = _status[cfg.id];
    final connected = st?['status'] == 'connected';
    final toolCount = '${st?['tools'] ?? 0}';
    final err = '${st?['error'] ?? ''}';
    final hasErr = err.isNotEmpty && err != 'null';
    final probing = _probing == cfg.id;

    // 一代用「图标盒子颜色」表达状态：正常紫、失败红。
    final boxColor = hasErr ? AColors.danger : AColors.violet;

    return QCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---- 头部：图标盒子 + 名称/URL + 开关 ----
          Row(
            children: [
              _IconBox(icon: Icons.extension_outlined, color: boxColor),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      cfg.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      cfg.transport == 'stdio'
                          ? (cfg.command.isEmpty
                              ? 'stdio'
                              : '${cfg.command} ${cfg.arguments.join(' ')}')
                          : cfg.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: 11, color: AColors.muted),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: cfg.enabled,
                activeColor: AColors.accent,
                onChanged: (_) => _toggle(cfg),
              ),
            ],
          ),

          // ---- 状态徽标（一代 StatusBadge）----
          const SizedBox(height: 8),
          Row(
            children: [
              if (hasErr)
                _StatusBadge(
                    state: _BadgeState.fail, text: '连接失败')
              else if (connected)
                _StatusBadge(
                    state: _BadgeState.ok, text: '$toolCount 个工具')
              else
                _StatusBadge(
                    state: _BadgeState.idle, text: '未连接'),
              const Spacer(),
            ],
          ),

          if (hasErr)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('错误：$err',
                  style: TextStyle(
                      fontSize: 11,
                      height: 1.45,
                      color: AColors.danger)),
            ),

          // ---- 三个 chip（一代 MiniChip 三连）----
          const SizedBox(height: 12),
          Row(
            children: [
              _MiniChip(
                text: probing ? '探测中…' : '测试 & 刷新工具',
                color: AColors.accent,
                enabled: _probing == null,
                onTap: () => _probe(cfg),
              ),
              const SizedBox(width: 8),
              _MiniChip(
                text: '编辑',
                color: AColors.muted,
                onTap: () => _edit(cfg),
              ),
              const SizedBox(width: 8),
              _MiniChip(
                text: '删除',
                color: AColors.danger,
                onTap: () => _remove(cfg),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _helpCard() {
    return QCard(
      color: AColors.surfaceAlt,
      border: false,
      shadow: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('怎么用？',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AColors.ink)),
          for (final line in const [
            '· 装好的 MCP，其工具会以 mcp__<服务>__<工具名> 出现在 AI 工具列表里',
            '· 可以直接跟 AI 说「用 mcp_list 看看装了哪些插件」',
            '· 本地命令类需要手机能跑 npx / uvx / python',
            '· 删除只是解绑，不会动市场里的条目',
          ])
            Padding(
              padding: const EdgeInsets.only(top: 7),
              child: Text(line,
                  style: TextStyle(
                      fontSize: 12, height: 1.5, color: AColors.muted)),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// 一代的视觉组件（McpActivity.kt 里那几个 Composable 的 Dart 版）
// ============================================================

/// 段标题（一代 SectionLabel：13sp w600 + 可选右侧动作）。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(text,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AColors.ink)),
        const Spacer(),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// 图标盒子（一代 IconBox：圆角方形 + 12% 底色 + 居中图标）。
class _IconBox extends StatelessWidget {
  const _IconBox({required this.icon, required this.color, this.size = 40});
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(icon, size: size * 0.5, color: color),
    );
  }
}

/// 状态徽标（一代 StatusBadge：小圆点 + 文字，10% 底色胶囊）。
enum _BadgeState { ok, fail, idle }

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.state, required this.text});
  final _BadgeState state;
  final String text;

  @override
  Widget build(BuildContext context) {
    final color = switch (state) {
      _BadgeState.ok => AColors.success,
      _BadgeState.fail => AColors.danger,
      _BadgeState.idle => AColors.muted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(text,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: color)),
        ],
      ),
    );
  }
}

/// 文字 chip（一代 MiniChip：圆角胶囊 + 10% 底色 + 12sp w600）。
class _MiniChip extends StatelessWidget {
  const _MiniChip({
    required this.text,
    required this.color,
    required this.onTap,
    this.enabled = true,
  });

  final String text;
  final Color color;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: enabled ? 0.10 : 0.05),
          borderRadius: BorderRadius.circular(QRadius.pill),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: enabled ? color : color.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
  }
}

/// 空态（一代 EmptyState：大图标 + 标题 + 说明 + 居中大按钮）。
class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.buttonText,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String buttonText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(QRadius.card),
        border: Border.all(color: AColors.lineSoft.withValues(alpha: 0.6)),
      ),
      child: Column(
        children: [
          Icon(icon, size: 40, color: AColors.faint),
          const SizedBox(height: 12),
          Text(title,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AColors.ink)),
          const SizedBox(height: 6),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 11.5, height: 1.5, color: AColors.muted)),
          const SizedBox(height: 16),
          QButton(label: buttonText, pill: true, onTap: onTap),
        ],
      ),
    );
  }
}

/// 简化添加对话框（只问必要字段）。
class _AddDialog extends StatefulWidget {
  const _AddDialog({
    required this.title,
    required this.labels,
    required this.required,
    required this.ctrls,
    this.hints,
    this.hint,
    this.lastMaxLines = 1,
  });

  final String title;
  final String? hint;
  final List<String> labels;
  final List<bool> required;
  final List<TextEditingController> ctrls;
  final List<String>? hints;
  final int lastMaxLines;

  @override
  State<_AddDialog> createState() => _AddDialogState();
}

class _AddDialogState extends State<_AddDialog> {
  bool _missing = false;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(QRadius.sheet),
      ),
      insetPadding: const EdgeInsets.all(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title,
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AColors.ink)),
            if (widget.hint != null) ...[
              const SizedBox(height: 6),
              Text(widget.hint!,
                  style: TextStyle(
                      fontSize: 11.5, height: 1.5, color: AColors.muted)),
            ],
            const SizedBox(height: QSpace.md),
            for (var i = 0; i < widget.labels.length; i++) ...[
              Text(
                widget.labels[i] + (widget.required[i] ? ' *' : ''),
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: AColors.muted),
              ),
              const SizedBox(height: 5),
              Container(
                decoration: BoxDecoration(
                  color: AColors.surfaceAlt,
                  borderRadius: BorderRadius.circular(QRadius.input),
                  border: _missing &&
                          widget.required[i] &&
                          widget.ctrls[i].text.trim().isEmpty
                      ? Border.all(color: AColors.danger)
                      : null,
                ),
                child: TextField(
                  controller: widget.ctrls[i],
                  maxLines: i == widget.labels.length - 1
                      ? widget.lastMaxLines
                      : 1,
                  style: TextStyle(fontSize: 13.5, color: AColors.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: widget.hints != null ? widget.hints![i] : null,
                    hintStyle:
                        TextStyle(fontSize: 12.5, color: AColors.faint),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md, vertical: 12),
                  ),
                ),
              ),
              const SizedBox(height: QSpace.md),
            ],
            if (_missing)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('带 * 的项不能为空',
                    style: TextStyle(fontSize: 11, color: AColors.danger)),
              ),
            Row(
              children: [
                Expanded(
                  child: QButton(
                    label: '取消',
                    style: QButtonStyle.outline,
                    pill: true,
                    expand: true,
                    onTap: () => Navigator.of(context).pop(false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: QButton(
                    label: '添加',
                    pill: true,
                    expand: true,
                    onTap: () {
                      var bad = false;
                      for (var i = 0; i < widget.labels.length; i++) {
                        if (widget.required[i] &&
                            widget.ctrls[i].text.trim().isEmpty) {
                          bad = true;
                        }
                      }
                      if (bad) {
                        setState(() => _missing = true);
                        return;
                      }
                      Navigator.of(context).pop(true);
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}