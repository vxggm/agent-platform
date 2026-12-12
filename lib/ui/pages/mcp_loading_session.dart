// MCP 加载会话浮层（2026-12-12 主人定，照二代真源 MCPStarter/PackageLoadingProgress）。
//
// 【真源机制】
//   二代 Operit2 装 MCP 插件时有一个「插件加载会话」窗口：
//     reportMcpPluginQueued / Starting / Success / Failure
//     appendPluginLoadingItemLog（逐条显示每个 MCP 的启动日志）
//   不是每个 MCP 一个终端窗口，而是一个集中窗口显示所有 MCP 的启动过程。
//   主人说"要能交互的"——这个窗口就是：实时看到 uvx/npx 在干嘛、成功/失败。
//
// 【本组件】
//   从 MCP 设置页顶部「加载会话」按钮打开，列出所有 MCP 连接：
//   状态徽标 + 工具数 + 展开看实时 stderr/状态日志。
//   轮询 McpManager.serverStatuses() + serverLogs(id) 刷新（800ms）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/mcp_client.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class McpLoadingSession extends StatefulWidget {
  const McpLoadingSession({super.key});

  /// 以底部 sheet 打开（独立窗口）。
  static Future<void> open(BuildContext context) => showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (_) => const McpLoadingSession(),
      );

  @override
  State<McpLoadingSession> createState() => _McpLoadingSessionState();
}

class _McpLoadingSessionState extends State<McpLoadingSession> {
  Timer? _timer;
  List<Map<String, dynamic>> _statuses = const [];
  final Set<String> _expanded = {};

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(milliseconds: 800), (_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      _statuses = McpManager.instance.serverStatuses();
    });
  }

  @override
  Widget build(BuildContext context) {
    final connecting = _statuses
        .where((s) => s['status'] == 'connecting')
        .length;
    final connected = _statuses
        .where((s) => s['status'] == 'connected')
        .length;
    final failed = _statuses.where((s) => s['status'] == 'error').length;

    return Container(
      height: MediaQuery.of(context).size.height * 0.78,
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius:
            const BorderRadius.vertical(top: Radius.circular(QRadius.sheet)),
      ),
      child: Column(
        children: [
          // 把手
          Container(
            width: 36,
            height: 4,
            margin: const EdgeInsets.only(top: 10),
            decoration: BoxDecoration(
              color: AColors.line,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
            child: Row(
              children: [
                Icon(Icons.terminal, size: 18, color: AColors.accent),
                const SizedBox(width: 8),
                Text('MCP 加载会话',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AColors.ink)),
                const Spacer(),
                _miniBadge('连接中', connecting, AColors.violet),
                const SizedBox(width: 6),
                _miniBadge('已连接', connected, AColors.success),
                const SizedBox(width: 6),
                _miniBadge('失败', failed, AColors.danger),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Text(
              '实时显示每个 MCP 服务的启动日志（uvx/npx 拉包、握手、工具加载）。'
              '点一条展开看完整日志。',
              style: TextStyle(fontSize: 11, color: AColors.muted, height: 1.4),
            ),
          ),
          const SizedBox(height: 10),
          Divider(height: 1, color: AColors.lineSoft),
          Expanded(
            child: _statuses.isEmpty
                ? Center(
                    child: Text('还没有 MCP 连接记录',
                        style:
                            TextStyle(fontSize: 13, color: AColors.muted)))
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                    itemCount: _statuses.length,
                    separatorBuilder: (_, __) =>
                        Container(height: 1, color: AColors.lineSoft),
                    itemBuilder: (_, i) => _serverTile(_statuses[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _miniBadge(String label, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text('$label $count',
          style: TextStyle(
              fontSize: 10, fontWeight: FontWeight.w600, color: color)),
    );
  }

  Widget _serverTile(Map<String, dynamic> st) {
    final id = '${st['id'] ?? ''}';
    final name = '${st['name'] ?? id}';
    final status = '${st['status'] ?? ''}';
    final tools = '${st['tools'] ?? 0}';
    final error = '${st['error'] ?? ''}';
    final expanded = _expanded.contains(id);

    final (Color color, String label) = switch (status) {
      'connected' => (AColors.success, '✓ 已连接 · $tools 个工具'),
      'connecting' => (AColors.violet, '连接中…'),
      'error' => (AColors.danger, '✗ 失败'),
      _ => (AColors.muted, '未连接'),
    };
    final logs = McpManager.instance.serverLogs(id);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() {
            if (expanded) {
              _expanded.remove(id);
            } else {
              _expanded.add(id);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AColors.ink)),
                      Text(label,
                          style: TextStyle(fontSize: 11, color: color)),
                    ],
                  ),
                ),
                Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: AColors.muted),
              ],
            ),
          ),
        ),
        if (expanded) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AColors.surfaceAlt,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              logs.isEmpty
                  ? (error.isNotEmpty && error != 'null' ? error : '（暂无日志）')
                  : logs.join('\n'),
              style: TextStyle(
                fontSize: 10.5,
                height: 1.5,
                color: status == 'error' ? AColors.danger : AColors.inkSoft,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ],
    );
  }
}