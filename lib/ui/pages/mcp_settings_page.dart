// MCP 设置页 —— 照一代 McpActivity.kt 的结构重做（不再是五个空框）。
//
// 【为什么推倒重做】
//   上一版是「一行 QCard + 一个全字段添加对话框」：ID / 名称 /
//   transport / command / url 五个空框平铺给用户填。主人原话
//   「UI 太难看了，而且压根不是给人用的，复杂要死」——原话没错，
//   那是给开发者看的 JSON 表单，不是给人用的。
//
// 【一代真源 McpActivity.kt:86-266 的形态】
//   ① 服务端段：开关 + 运行状态卡（端点可一键复制）+ 端口/令牌/工具白名单
//   ② 客户端段：卡片列表（名称/地址/工具数/状态）+ 三个 chip
//      （测试刷新 / 编辑 / 删除）+ 空态引导
//   ③ 底部「怎么用？」帮助卡
//
// 【本版差异（二代独有）】
//   一代的「本机作为服务端」我们还没实现 Dart 版 McpServer，
//   所以第一段换成 **MCP 插件市场**（见 agent/mcp_market.dart），
//   这是二代相对一代多出来的能力。第二段完整保留一代的卡片+chip。
//   添加方式从「五个必填框」压缩成三种入口：
//     · 从市场安装（推荐，用户一个 JSON 都不用抄）
//     · 添加远程服务（名称 + 地址 + 可选 token）
//     · 添加本地命令（名称 + 一行命令）
import 'package:flutter/material.dart';

import '../../agent/mcp_client.dart';
import '../../agent/mcp_market.dart';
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await McpManager.instance.loadAndConnect();
    if (!mounted) return;
    setState(() {
      _configs = McpManager.instance.configs;
      _status = {
        for (final s in McpManager.instance.serverStatuses()) '${s['id']}': s,
      };
      _loading = false;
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
        title: '删除 MCP 服务',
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

  /// 打开 MCP 插件市场。
  ///
  /// 【为什么要忽略返回值】
  ///   市场页安装完直接写进 McpManager，返回后只要重新拉一次列表就同步了，
  ///   不需要回传具体装了哪一条。所以这里用 void 路由。
  Future<void> _openMarket() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const McpMarketPage()),
    );
    await _load();
  }

  /// 添加远程服务（一代 RemoteEditDialog 的简化版）。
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

  /// 添加本地命令（stdio）。只问「名称 + 一行命令」。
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

  /// 添加入口三选一（而不是一堆空框）。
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
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(QRadius.icon),
              ),
              child: Icon(icon, size: 18, color: color),
            ),
            const SizedBox(width: QSpace.md),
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
      title: '插件',
      subtitle: 'MCP 插件市场 + 已接入的服务',
      onBack: widget.onBack,
      actions: [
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
                QStaggeredIn(index: 0, child: _marketEntry()),
                const SizedBox(height: QSpace.lg),
                Row(
                  children: [
                    Text('已接入',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AColors.muted)),
                    const SizedBox(width: 6),
                    Text('${_configs.length}',
                        style:
                            TextStyle(fontSize: 12, color: AColors.faint)),
                  ],
                ),
                const SizedBox(height: QSpace.sm),
                if (_configs.isEmpty)
                  QEmpty(
                    icon: Icons.extension_outlined,
                    text: '还没有接入任何 MCP\n先从上面的市场装一个试试',
                    action: QButton(
                      label: '逛逛市场',
                      pill: true,
                      onTap: _openMarket,
                    ),
                  )
                else
                  for (var i = 0; i < _configs.length; i++) ...[
                    QStaggeredIn(index: 1 + i, child: _row(_configs[i])),
                    const SizedBox(height: 10),
                  ],
                const SizedBox(height: QSpace.md),
                _helpCard(),
              ],
            ),
    );
  }

  Widget _marketEntry() {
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
              AColors.accent.withValues(alpha: 0.16),
              AColors.violet.withValues(alpha: 0.10),
            ],
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: AColors.accent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(QRadius.icon),
              ),
              child: Icon(Icons.storefront, size: 22, color: AColors.accent),
            ),
            const SizedBox(width: QSpace.md),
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
                  const SizedBox(height: 2),
                  Text('现成插件一键安装，需要 key 的会弹表单让你填',
                      style:
                          TextStyle(fontSize: 11.5, color: AColors.muted)),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, size: 14, color: AColors.faint),
          ],
        ),
      ),
    );
  }

  Widget _row(McpServerConfig cfg) {
    final st = _status[cfg.id];
    final connected = st?['status'] == 'connected';
    final toolCount = '${st?['tools'] ?? 0}';
    final err = '${st?['error'] ?? ''}';
    return QCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: (connected ? AColors.success : AColors.muted)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(QRadius.icon),
                ),
                child: Icon(Icons.extension_outlined,
                    size: 18,
                    color: connected ? AColors.success : AColors.muted),
              ),
              const SizedBox(width: QSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(cfg.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink)),
                    Text(
                      _subtitleOf(cfg, toolCount, connected),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: AColors.muted),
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
          if (err.isNotEmpty && err != 'null')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('连接失败：$err',
                  style: TextStyle(fontSize: 11, color: AColors.danger)),
            ),
          const SizedBox(height: QSpace.sm),
          Row(
            children: [
              _chip('测试刷新', AColors.accent, () async {
                await McpManager.instance.setEnabled(cfg.id, true);
                await _load();
              }),
              const SizedBox(width: 6),
              _chip('删除', AColors.danger, () => _remove(cfg)),
            ],
          ),
        ],
      ),
    );
  }

  String _subtitleOf(McpServerConfig cfg, String toolCount, bool connected) {
    final t = cfg.transport == 'stdio'
        ? (cfg.command.isEmpty ? 'stdio' : '${cfg.command} …')
        : cfg.url;
    final state = connected ? '$toolCount 个工具' : '未连接';
    return '$t · $state';
  }

  Widget _chip(String label, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(QRadius.pill),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: color)),
      ),
    );
  }

  Widget _helpCard() {
    return QCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('怎么用？',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AColors.ink)),
          const SizedBox(height: QSpace.sm),
          for (final line in const [
            '· 装好的 MCP，其工具会以 mcp__<服务>__<工具名> 出现在 AI 工具列表里',
            '· 可以直接跟 AI 说「用 mcp_list 看看装了哪些插件」',
            '· 本地命令类需要手机能跑 npx / uvx / python',
            '· 删除只是解绑，不会动市场里的条目',
          ])
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(line,
                  style: TextStyle(
                      fontSize: 11.5, height: 1.5, color: AColors.muted)),
            ),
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
                    hintText:
                        widget.hints != null ? widget.hints![i] : null,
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