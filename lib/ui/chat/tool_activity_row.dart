// 工具调用 UI —— 移植自 Operit2（Flutter）ToolDisplayComponents。
//
// 【真源】
//   Operit2-2.0.0-preview.44/apps/flutter/app/lib/ui/features/chat/components/part/
//     ToolDisplayComponents.dart（964 行）
//     ChatActivityRowStyle.dart（16 行）
//     ChatActivityDisclosure.dart（37 行）
//
// 【为什么这套比我们原来的好】
//   我们原来（tool_call_step.dart）是「一行标题 + 展开后塞参数/结果」，
//   三个问题：
//     ① 参数和结果都在展开区，长的会一屏，短的又显空
//     ② 没有「运行中 / 成功 / 失败」的显式状态图标
//     ③ 没有独立的「参数」「结果」分块（各自可折叠 + 各自复制）
//
//   Operit2 的三层结构：
//     ① 标题行：图标 + 工具名 + 目标（路径/命令摘要）+ 状态图标 + 展开箭头
//     ② 参数块（ToolInlineDetailSurface 可独立折叠 + 复制）
//     ③ 结果块（同上，失败时文字变红）
//   每块限高 240dp + 独立滚动，长输出不撑爆气泡。
//
// 【移植改动（配色全部换 AColors）】
//   Theme.colorScheme.onSurfaceVariant  → AColors.muted
//   Theme.colorScheme.error             → AColors.danger
//   Theme.colorScheme.surfaceContainerLow → AColors.surfaceAlt
//   Theme.colorScheme.outlineVariant    → AColors.lineSoft
//   Theme.textTheme.bodySmall           → 自算字号（markdownBodyFontSize - 3）
//
// 【砍掉的部分】
//   · ToolDisplayDeclaration（Operit2 的插件式工具元数据）
//   · FileDiffDisplay / DirectoryListingDisplay（文件 diff / 目录结构化结果）
//   · normalizeToolDisplayForStrictProxy（Operit2 的 package_proxy 协议）
//     我们工具走 OpenAI function call，没有这层 XML 包封
//   · operitDesignBridgeEnabled（Operit2 的设计桥）
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme_store.dart';
import 'scroll/chained_scroll.dart';

/// 工具活动行的共用度量（对应 ChatActivityRowStyle）。
abstract final class ToolRowStyle {
  static const double iconSize = 16;
  static const double iconGap = 8;
  static const double contentInset = iconSize + iconGap;
  static const EdgeInsets headerPadding = EdgeInsets.symmetric(vertical: 5);

  /// 工具行文字样式（比正文小一号，弱化存在感）。
  static TextStyle textStyle(BuildContext context) {
    final base = DefaultTextStyle.of(context).style.fontSize ?? 15;
    return TextStyle(
      fontSize: base - 1.5,
      fontWeight: FontWeight.w400,
      height: 1.35,
      color: AColors.muted,
    );
  }
}

/// 工具活动行的展开/收起动画（对应 ChatActivityDisclosure）。
class ToolDisclosure extends StatelessWidget {
  const ToolDisclosure({super.key, this.child});

  static const duration = Duration(milliseconds: 220);
  static const curve = Curves.easeOutCubic;

  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: duration,
        reverseDuration: duration,
        switchInCurve: curve,
        switchOutCurve: curve,
        transitionBuilder: (child, animation) => SizeTransition(
          sizeFactor: animation,
          axisAlignment: -1,
          child: FadeTransition(opacity: animation, child: child),
        ),
        child: child ?? const SizedBox.shrink(key: ValueKey('empty')),
      );
}

/// 工具调用的展示模型（对应 ToolPresentation，去掉插件元数据）。
class ToolPresentation {
  const ToolPresentation({
    required this.toolName,
    required this.icon,
    required this.rawParams,
    required this.result,
    required this.isSuccess,
    this.summary,
  });

  /// 从一次工具调用构造。
  ///
  /// [rawParams] 是 OpenAI function call 的 argumentsJson（可能为空字符串）。
  /// [result] 是工具输出文本。
  /// [isSuccess] null = 仍在执行；false = 失败。
  factory ToolPresentation.fromCall({
    required String toolName,
    required String rawParams,
    String result = '',
    bool? isSuccess,
  }) {
    return ToolPresentation(
      toolName: toolName,
      icon: _iconFor(toolName),
      rawParams: rawParams,
      result: result,
      isSuccess: isSuccess,
      summary: _summaryFor(toolName, rawParams),
    );
  }

  final String toolName;
  final IconData icon;
  final String rawParams;
  final String result;

  /// null = 执行中；true = 成功；false = 失败。
  final bool? isSuccess;

  /// 标题行右侧的单行摘要（命令 / 路径 / 查询词）。
  final String? summary;

  /// 是否有可展开的详情。
  bool get hasDetails =>
      rawParams.trim().isNotEmpty || result.trim().isNotEmpty;

  /// 目标摘要（等价于真源的 `presentation.target`）。
  String get target => summary ?? '';

  /// 参数展示文本（把 JSON 展开成 key: value 多行）。
  String get parameterSummary => _formatParams(rawParams);

  /// 工具名 → 图标。
  ///
  /// 【为什么要按工具名映射而不是让模型传 icon】
  ///   我们的工具集是固定的（terminal / read_file / write_file ...），
  ///   直接按名字映射最可靠。未知工具退回扳手，不会画错。
  static IconData _iconFor(String name) {
    switch (name) {
      case 'terminal':
        return Icons.terminal;
      case 'read_file':
        return Icons.description_outlined;
      case 'write_file':
        return Icons.save_outlined;
      case 'edit_file':
        return Icons.edit_outlined;
      case 'list_files':
        return Icons.folder_outlined;
      case 'search_files':
        return Icons.search;
      case 'plan':
        return Icons.checklist_outlined;
      case 'ask_user':
        return Icons.help_outline;
      case 'get_terminal_session_screen':
      case 'terminal_observe':
        return Icons.screenshot_outlined;
      case 'create_terminal_session':
      case 'close_terminal_session':
      case 'input_in_terminal_session':
      case 'execute_hidden_terminal_command':
        return Icons.terminal;
      case 'grep_code':
        return Icons.search;
      case 'toast':
      case 'send_notification':
        return Icons.notifications_outlined;
      case 'set_clipboard_text':
        return Icons.copy;
      case 'capture_screenshot':
        return Icons.screenshot_outlined;
      case 'device_info':
        return Icons.phone_android;
      case 'start_app':
      case 'stop_app':
      case 'uninstall_app':
      case 'list_installed_apps':
        return Icons.apps;
      default:
        return Icons.build_outlined;
    }
  }

  /// 【2026-12-07】工具名中文化：模型侧仍用英文 tool name（协议需要），
  ///   UI 显示给主人时翻译成中文，未知工具原样显示。
  static const _zhNames = <String, String>{
    'terminal': '终端',
    'create_terminal_session': '新建终端会话',
    'close_terminal_session': '关闭终端会话',
    'get_terminal_session_screen': '读取终端',
    'terminal_observe': '观察终端',
    'input_in_terminal_session': '终端输入',
    'execute_hidden_terminal_command': '终端命令',
    'get_terminal_info': '终端信息',
    'grep_code': '搜索代码',
    'toast': '提示',
    'set_clipboard_text': '复制到剪贴板',
    'send_notification': '发通知',
    'modify_system_setting': '改系统设置',
    'get_system_setting': '读系统设置',
    'uninstall_app': '卸载应用',
    'list_installed_apps': '应用列表',
    'start_app': '启动应用',
    'stop_app': '停止应用',
    'get_notifications': '读取通知',
    'get_app_usage_time': '应用使用时长',
    'get_device_location': '设备定位',
    'device_info': '设备信息',
    'capture_screenshot': '截图',
    'create_new_chat': '新建对话',
    'switch_chat': '切换对话',
    'delete_chat': '删除对话',
    'update_chat_title': '重命名对话',
    'list_chats': '对话列表',
    'find_chat': '查找对话',
    'get_chat_messages': '读对话消息',
    'get_chat_messages_range': '读对话消息区间',
    'chat_send_message': '发对话消息',
    'agent_status': '助手状态',
    'read_file': '读取文件',
    'write_file': '写入文件',
    'edit_file': '编辑文件',
    'list_files': '列出文件',
    'search_files': '搜索文件',
    'plan': '任务规划',
    'ask_user': '询问用户',
    'install_apk': '安装应用',
    'screen_control': '屏幕控制',
    'generate_image': '生成图片',
    'mcp_list': 'MCP 服务列表',
    'mcp_add': '添加 MCP 服务',
    'mcp_remove': '删除 MCP 服务',
    'mcp_enable': '启停 MCP 服务',
    'publish_plugin': '发布插件',
    'manage_market_app': '管理市场应用',
  };

  /// UI 显示用的中文工具名。
  String get displayName => _zhNames[toolName] ?? toolName;

  /// 从参数 JSON 抽一行摘要（对标真源的 targetParameter）。
  static String? _summaryFor(String toolName, String rawParams) {
    if (rawParams.trim().isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(rawParams);
    } catch (_) {
      // 不是合法 JSON：按原文截断当摘要
      final s = rawParams.replaceAll('\n', ' ').trim();
      return s.isEmpty ? null : (s.length > 60 ? '${s.substring(0, 60)}…' : s);
    }
    if (decoded is! Map) return null;

    // 按工具类型优先取「最能代表这次调用」的字段
    const preferred = <String, List<String>>{
      'terminal': ['command'],
      'read_file': ['path', 'file_path'],
      'write_file': ['path', 'file_path'],
      'edit_file': ['path', 'file_path'],
      'list_files': ['path'],
      'search_files': ['pattern', 'query'],
      'ask_user': ['question'],
    };
    final keys = preferred[toolName] ??
        const ['command', 'path', 'query', 'question', 'name'];
    for (final k in keys) {
      final v = decoded[k];
      if (v == null) continue;
      final s = v.toString().replaceAll('\n', ' ').trim();
      if (s.isEmpty) continue;
      return s.length > 60 ? '${s.substring(0, 60)}…' : s;
    }
    return null;
  }

  /// 把 JSON 参数格式化成 `key: value` 多行（对标 formatToolParameters）。
  static String _formatParams(String rawParams) {
    if (rawParams.trim().isEmpty) return '';
    Object? decoded;
    try {
      decoded = jsonDecode(rawParams);
    } catch (_) {
      return rawParams;
    }
    if (decoded is! Map) return rawParams;
    if (decoded.isEmpty) return rawParams;
    final buf = StringBuffer();
    for (final e in decoded.entries) {
      if (buf.isNotEmpty) buf.write('\n');
      final v = e.value;
      // 多行值（代码内容）保持原样，不压成一行
      buf.write('${e.key}: $v');
    }
    return buf.toString();
  }
}

/// 一次工具调用的完整行（对应 ToolCallRow）。
class ToolCallRow extends StatefulWidget {
  const ToolCallRow({
    super.key,
    required this.presentation,
    required this.isStreaming,
  });

  final ToolPresentation presentation;

  /// 是否仍在执行（true → 显示流式光标而不是状态图标）。
  final bool isStreaming;

  @override
  State<ToolCallRow> createState() => _ToolCallRowState();
}

class _ToolCallRowState extends State<ToolCallRow> {
  bool _expanded = false;
  bool _userToggled = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.presentation;
    final failed = p.isSuccess == false;
    final color = failed ? AColors.danger : AColors.muted;
    final style = ToolRowStyle.textStyle(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ---------------- 标题行 ----------------
        InkWell(
          onTap: p.hasDetails
              ? () => setState(() {
                    _expanded = !_expanded;
                    _userToggled = true;
                  })
              : null,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: ToolRowStyle.headerPadding,
            child: Row(
              children: [
                Icon(p.icon, size: ToolRowStyle.iconSize, color: color),
                const SizedBox(width: ToolRowStyle.iconGap),
                Text(p.displayName, style: style),
                if (p.target.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      p.target,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                  ),
                ] else
                  const Spacer(),
                // 执行中显示流式光标，结束显示成功/失败图标
                if (widget.isStreaming)
                  _InlineCursor(color: color)
                else
                  Tooltip(
                    message: failed ? '失败' : '完成',
                    child: Icon(
                      failed ? Icons.error_outline : Icons.check,
                      size: 14,
                      color: color,
                    ),
                  ),
                if (p.hasDetails)
                  AnimatedRotation(
                    turns: _expanded ? 0.25 : 0,
                    duration: ToolDisclosure.duration,
                    curve: ToolDisclosure.curve,
                    child: Icon(
                      Icons.chevron_right,
                      size: 16,
                      color: color,
                    ),
                  ),
              ],
            ),
          ),
        ),

        // ---------------- 展开详情 ----------------
        ToolDisclosure(
          child: _expanded && p.hasDetails
              ? Padding(
                  key: const ValueKey('tool-details'),
                  padding: const EdgeInsets.only(
                    left: ToolRowStyle.contentInset,
                    bottom: 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (p.parameterSummary.isNotEmpty)
                        ToolDetailSurface(
                          title: '参数',
                          text: p.parameterSummary,
                          initiallyCollapsed: true,
                        ),
                      if (p.result.isNotEmpty)
                        ToolDetailSurface(
                          title: '结果',
                          text: p.result,
                          isSuccess: p.isSuccess,
                          // 【49 版真机制】结果块默认展开（真源
                          // ToolDisplayComponents.dart:93-98：initiallyCollapsed
                          // 只有 fileDiffs/目录列表才 true）。主人指出「工具一旦
                          // 展开，结果是默认展开的」——不再因有参数就折叠结果。
                          initiallyCollapsed: false,
                        ),
                    ],
                  ),
                )
              : null,
        ),
      ],
    );
  }
}

/// 独立可折叠 + 可复制的载荷块（对应 ToolInlineDetailSurface）。
///
/// 【为什么要独立折叠】
///   参数的 JSON 和结果输出都可能是几百行。都展开会直接顶出屏幕，
///   用户只能看到最后一行。分开折叠后：
///     · 默认收起 → 一眼看到有几个块、各自多大
///     · 点开某个块 → 只看那一块，高度限 240 内部滚动
class ToolDetailSurface extends StatefulWidget {
  const ToolDetailSurface({
    super.key,
    required this.title,
    required this.text,
    this.isSuccess,
    this.initiallyCollapsed = false,
  });

  final String title;
  final String text;

  /// 失败时文字变红（用于「结果」块）。
  final bool? isSuccess;
  final bool initiallyCollapsed;

  @override
  State<ToolDetailSurface> createState() => _ToolDetailSurfaceState();
}

class _ToolDetailSurfaceState extends State<ToolDetailSurface> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = !widget.initiallyCollapsed;
  }

  @override
  Widget build(BuildContext context) {
    final failed = widget.isSuccess == false;
    final color = failed ? AColors.danger : AColors.muted;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 块头：箭头 + 标题 + 复制按钮
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      AnimatedRotation(
                        turns: _expanded ? 0.25 : 0,
                        duration: ToolDisclosure.duration,
                        curve: ToolDisclosure.curve,
                        child: Icon(
                          Icons.chevron_right,
                          size: 14,
                          color: color,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          widget.title,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: color,
                          ),
                        ),
                      ),
                      Text(
                        // 字节数让用户对输出体量有预期
                        '${utf8.encode(widget.text).length} B',
                        style: TextStyle(fontSize: 10, color: AColors.faint),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: '复制',
              constraints:
                  const BoxConstraints.tightFor(width: 28, height: 28),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: Icon(Icons.copy, size: 14, color: color),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: widget.text));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('${widget.title}已复制'),
                    duration: const Duration(milliseconds: 800),
                  ),
                );
              },
            ),
          ],
        ),
        ToolDisclosure(
          child: _expanded
              ? Container(
                  key: const ValueKey('tool-payload'),
                  margin: const EdgeInsets.only(top: 2, bottom: 6),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: AColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: AColors.lineSoft,
                      width: 1,
                    ),
                  ),
                  child: ConstrainedBox(
                    // 限高 240 + 内部滚动（对标真源）
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: ChainedSingleChildScrollView(
                      child: SelectableText(
                        widget.text,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.45,
                          fontFamily: 'monospace',
                          color: failed ? AColors.danger : AColors.ink,
                        ),
                      ),
                    ),
                  ),
                )
              : null,
        ),
      ],
    );
  }
}

/// 执行中的小光标（比全局 StreamCursor 更小，适配工具行高度）。
class _InlineCursor extends StatefulWidget {
  const _InlineCursor({required this.color});

  final Color color;

  @override
  State<_InlineCursor> createState() => _InlineCursorState();
}

class _InlineCursorState extends State<_InlineCursor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
    lowerBound: 0.35,
    upperBound: 1.0,
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _c,
      child: Container(
        width: 6,
        height: 12,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: widget.color,
          borderRadius: BorderRadius.circular(1.5),
        ),
      ),
    );
  }
}