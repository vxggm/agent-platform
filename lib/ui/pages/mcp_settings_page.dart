// MCP 服务设置页 —— 管理本地/远程 MCP server（对应参考二代 settingsToolsMcp）。
//
// 【功能】列出已配置 MCP 服务（状态/工具数）、启用停用、删除、手动添加（stdio/http/sse）。
//   AI 自己管理走 ToolRegistry 的 mcp_list/mcp_add/mcp_remove/mcp_enable，这里是用户可视化入口。
import 'package:flutter/material.dart';

import '../../agent/mcp_client.dart';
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
        for (final s in McpManager.instance.serverStatuses())
          '${s['id']}': s,
      };
      _loading = false;
    });
  }

  Future<void> _toggle(McpServerConfig cfg) async {
    final enabled = !cfg.enabled;
    await McpManager.instance.setEnabled(cfg.id, enabled);
    await _load();
  }

  Future<void> _remove(McpServerConfig cfg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除 MCP 服务',
        content: Text('确定删除「${cfg.name}」？'),
        danger: true,
        confirmText: '删除',
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    );
    if (ok != true) return;
    await McpManager.instance.removeServer(cfg.id);
    await _load();
  }

  Future<void> _add() async {
    final idCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final transportCtrl = TextEditingController(text: 'stdio');
    final commandCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '添加 MCP 服务',
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: idCtrl, decoration: const InputDecoration(labelText: 'ID（唯一）')),
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '名称')),
              TextField(controller: transportCtrl, decoration: const InputDecoration(labelText: '传输：stdio / http / sse')),
              TextField(controller: commandCtrl, decoration: const InputDecoration(labelText: 'stdio 命令（如 python3 -u server.py）')),
              TextField(controller: urlCtrl, decoration: const InputDecoration(labelText: 'http/sse 的 URL')),
              const SizedBox(height: 8),
              Text('提示：AI 对话里说「用 mcp_add source=generate 生成一个 MCP 服务」可自动创建本地脚本。',
                  style: TextStyle(fontSize: 11, color: AColors.muted)),
            ],
          ),
        ),
        confirmText: '添加',
        onConfirm: () {
          if (idCtrl.text.trim().isEmpty) return;
          Navigator.of(context).pop(true);
        },
      ),
    );
    if (ok != true || !mounted) return;
    final transport = transportCtrl.text.trim().toLowerCase();
    final args = commandCtrl.text.trim().isEmpty
        ? <String>[]
        : commandCtrl.text.trim().split(RegExp(r'\s+'));
    await McpManager.instance.addServer(McpServerConfig(
      id: idCtrl.text.trim(),
      name: nameCtrl.text.trim().isEmpty
          ? idCtrl.text.trim()
          : nameCtrl.text.trim(),
      transport: transport == 'http' || transport == 'sse' ? transport : 'stdio',
      command: args.isEmpty ? '' : args.first,
      arguments: args.length > 1 ? args.sublist(1) : const [],
      url: urlCtrl.text.trim(),
    ));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: 'MCP 服务',
      subtitle: '本地与远程 Model Context Protocol 插件',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.add,
          tooltip: '添加 MCP 服务',
          background: Colors.transparent,
          onTap: _add,
        ),
      ],
      child: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _configs.isEmpty
              ? QEmpty(
                  icon: Icons.cable_outlined,
                  text: '还没有 MCP 服务\n点右上角 + 添加，或让 AI 用 mcp_add 自动创建',
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(
                    QSpace.page, 0, QSpace.page, QSpace.xxl,
                  ),
                  itemCount: _configs.length,
                  itemBuilder: (_, i) => _row(_configs[i]),
                ),
    );
  }

  Widget _row(McpServerConfig cfg) {
    final st = _status[cfg.id];
    final connected = st?['status'] == 'connected';
    final toolCount = st?['tools'] ?? 0;
    return QCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cable_outlined,
                  size: 22,
                  color: connected ? AColors.success : AColors.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(cfg.name,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink)),
                    Text(
                      '${cfg.id} · ${cfg.transport.toUpperCase()} · $toolCount 个工具 · ${st?['status'] ?? 'off'}',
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
          if (st?['error'] != null && '${st!['error']}'.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('错误：${st['error']}',
                  style: TextStyle(fontSize: 11, color: AColors.danger)),
            ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _remove(cfg),
              child: Text('删除', style: TextStyle(color: AColors.danger, fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }
}