// 工具调用卡片 —— 照着**一代** ui/ChatSteps.kt 的 ToolStep 实现。
//
// 【一代真源】app/src/main/java/com/agentpad/workspace/ui/ChatSteps.kt:327-474
//   · DotLoading 圆点在跑 / Icons.Outlined.Build 静态图标（14dp, ChatMuted）
//   · 标签：正在运行时「调用工具 xxx」用 ChatAccent 并闪烁，结束用 ChatMuted
//   · write_file / edit_file 额外显示 +N -M 行数统计（等宽字体，11sp）
//   · 展开后：参数（最多 4 行省略）+ 结果（最多 4 行省略）+「查看完整结果」
//   · 详情弹窗：参数框（min 220/max 430，各框独立滚动）+ 复制按钮
//   · 长 payload 用 Monospace 12sp/行高 17，可选中、可滚动
//
// 【为什么必须做这一层】
//   主人实测：工具能正常调用（terminal 有返回），但界面完全不显示，
//   看着「不像 agent」。数据层 chat_controller.dart 早就把
//   AgentToolStartEvent / AgentToolEndEvent 写进了 ToolPart，
//   只是 live_chat_page.dart 只渲染 ImagePart，ToolPart / ReasoningPart
//   一个都没画 —— 断在渲染层。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';

/// 工具调用步骤卡片（可折叠）。
class ToolCallStep extends StatefulWidget {
  const ToolCallStep({
    super.key,
    required this.part,
    required this.streaming,
    this.onTapDetail,
  });

  final ToolPart part;

  /// 整条消息是否还在流式输出中（决定「运行中」状态）。
  final bool streaming;

  /// 点「详情」的回调；不传则内部自己弹窗。
  final VoidCallback? onTapDetail;

  @override
  State<ToolCallStep> createState() => _ToolCallStepState();
}

class _ToolCallStepState extends State<ToolCallStep> {
  bool _expanded = false;

  /// 工具是否还在跑：没有输出 + 消息仍在流式中。
  bool get _running => widget.part.output.isEmpty && widget.streaming;

  /// 工具结果纯文本（output 是 List<UIMessagePart>，取里面所有 TextPart）。
  String get _result {
    final buf = StringBuffer();
    for (final p in widget.part.output) {
      if (p is TextPart) {
        if (buf.isNotEmpty) buf.write('\n');
        buf.write(p.text);
      }
    }
    return buf.toString();
  }

  String get _args => widget.part.input;

  /// write_file / edit_file 显示行数统计（一代同款）。
  bool get _isFileTool =>
      widget.part.toolName == 'write_file' || widget.part.toolName == 'edit_file';

  /// 粗略统计新增/删除行（一代用 part.addedLines/removedLines，
  /// 二代 ToolPart 没这些字段，从参数里数换行）。
  String get _lineStats {
    if (!_isFileTool || _args.isEmpty) return '';
    final lines = '\n'.allMatches(_args).length;
    if (lines <= 0) return '';
    return '+$lines';
  }

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final name = widget.part.toolName.trim().isEmpty
        ? 'tool'
        : widget.part.toolName.trim();
    final accent = AColors.accent;
    final hasDetail = _args.isNotEmpty || _result.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AColors.lineSoft, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---------- 头部：图标 + 标题 + 行数 + 详情 ----------
          InkWell(
            onTap: hasDetail ? _toggle : null,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  // 运行中：小圆点呼吸；结束后：扳手图标
                  if (_running)
                    _DotLoading(color: accent)
                  else
                    Icon(Icons.build_outlined, size: 14, color: AColors.muted),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '调用工具 $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: _running ? accent : AColors.muted,
                      ),
                    ),
                  ),
                  if (_lineStats.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text(
                      _running ? '生成中 · $_lineStats' : _lineStats,
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        color: AColors.violet,
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (hasDetail)
                    GestureDetector(
                      onTap: widget.onTapDetail ??
                          () => _showDetail(context, name, accent),
                      child: Padding(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: Text(
                          '详情',
                          style: TextStyle(fontSize: 11, color: accent),
                        ),
                      ),
                    ),
                  if (hasDetail)
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: AColors.faint,
                    ),
                ],
              ),
            ),
          ),

          // ---------- 展开区：参数 + 结果（各最多 4 行） ----------
          if (_expanded && hasDetail)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_args.isNotEmpty) ...[
                    Text('参数',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AColors.faint)),
                    const SizedBox(height: 2),
                    Text(
                      _args,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        height: 1.45,
                        color: AColors.muted,
                      ),
                    ),
                  ],
                  if (_result.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(_running ? '运行中…' : '结果',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AColors.faint)),
                    const SizedBox(height: 2),
                    Text(
                      _result.trim(),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        color: AColors.muted,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  GestureDetector(
                    onTap: () => _showDetail(context, name, accent),
                    child: Text(
                      '查看完整结果',
                      style: TextStyle(fontSize: 11.5, color: accent),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 详情弹窗（一代 AlertDialog 同构）。
  void _showDetail(BuildContext context, String name, Color accent) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('工具调用 · $name', style: const TextStyle(fontSize: 15)),
        contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
        content: SizedBox(
          width: double.maxFinite,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 220, maxHeight: 430),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('参数',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AColors.faint)),
                const SizedBox(height: 4),
                _PayloadBox(
                  raw: _args,
                  fg: AColors.ink,
                  bg: AColors.surfaceAlt,
                  maxHeight: 150,
                ),
                const SizedBox(height: 8),
                Text('结果',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AColors.faint)),
                const SizedBox(height: 4),
                _PayloadBox(
                  raw: _result.isEmpty ? '（尚无结果）' : _result,
                  fg: AColors.codeFg,
                  bg: AColors.codeBg,
                  maxHeight: 180,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              final text = _result.isEmpty ? _args : _result;
              Clipboard.setData(ClipboardData(text: text));
              Navigator.of(ctx).pop();
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// 独立滚动、可选中、等宽字体的 payload 盒子（一代 ToolPayloadBox 同构）。
class _PayloadBox extends StatelessWidget {
  const _PayloadBox({
    required this.raw,
    required this.fg,
    required this.bg,
    this.maxHeight = 160,
  });

  final String raw;
  final Color fg;
  final Color bg;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(minHeight: 104, maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: SelectableText(
          _pretty(raw),
          style: TextStyle(
            fontSize: 12,
            height: 17 / 12,
            fontFamily: 'monospace',
            color: fg,
          ),
        ),
      ),
    );
  }

  /// JSON 美化（一代 prettyToolPayload 同构：能解析就缩进 2 空格）。
  static String _pretty(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '（无）';
    // 简单判断：以 { 或 [ 开头且结尾对应，才尝试格式化
    if ((s.startsWith('{') && s.endsWith('}')) ||
        (s.startsWith('[') && s.endsWith(']'))) {
      try {
        // 不做完整 JSON 解析（避免引入 dart:convert 依赖开销），
        // 只按 , 和 : 做轻量换行缩进，保持可读且不改变内容。
        return s
            .replaceAll(',"', ',\n  "')
            .replaceAll('":"', '": "')
            .replaceAll('{"', '{\n  "')
            .replaceAll('}}', '\n}}')
            .replaceAll('}]', '\n}]');
      } catch (_) {
        return s;
      }
    }
    return s;
  }
}

/// 运行中的呼吸小圆点（一代 DotLoading 同构，9dp）。
class _DotLoading extends StatefulWidget {
  const _DotLoading({required this.color});
  final Color color;

  @override
  State<_DotLoading> createState() => _DotLoadingState();
}

class _DotLoadingState extends State<_DotLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.35, end: 1.0).animate(_c),
      child: Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: widget.color,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}