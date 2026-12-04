// 工具调用步骤 —— 把 ToolPart 变成 ChainOfThought 里的一步。
//
// 【一代真源】app/src/main/java/com/agentpad/workspace/ui/ChatSteps.kt:327-474
//   的 ChainOfThoughtScope.ToolStep。
//
// 【上一版错在哪（主人指出的）】
//   我做成了「每个工具一张独立卡片」，一个个方块横向堆叠，中间没有关联。
//   一代是：**一条竖线时间线，思考/工具/…全串在同一个 Card 里**，
//   顶部一个「展开其余 N 步」统一折叠，各步骤自己的展开也有动画。
//   → 容器在 chain_of_thought.dart；本文件只负责产出一个 CotStep。
//
// 【一代 ToolStep 的视觉要素】
//   · 运行中：DotLoading 呼吸圆点（9dp）；结束：Icons.Outlined.Build 14dp
//   · 标签「调用工具 xxx」，运行中用 accent，结束用 muted
//   · write_file / edit_file 额外显示 +N 行数（monospace 11sp）
//   · 展开后：参数（4 行）+ 结果（4 行）+「查看完整结果」
//   · 详情弹窗：两框独立滚动、可选中、monospace，带复制
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'chain_of_thought.dart';

/// 把一条 ToolPart 变成一个时间线步骤。
CotStep buildToolStep({
  required ToolPart part,
  required bool running,
  required String cardColorHexHint,
}) {
  final name = part.toolName.trim().isEmpty ? 'tool' : part.toolName.trim();

  // 结果纯文本：output 是 List<UIMessagePart>，取里面所有 TextPart
  final buf = StringBuffer();
  for (final p in part.output) {
    if (p is TextPart) {
      if (buf.isNotEmpty) buf.write('\n');
      buf.write(p.text);
    }
  }
  final result = buf.toString();
  final args = part.input;

  // write_file / edit_file 的行数统计（一代 part.addedLines 的近似）
  final isFileTool = name == 'write_file' || name == 'edit_file';
  String lineStats = '';
  if (isFileTool && args.isNotEmpty) {
    final n = '\n'.allMatches(args).length;
    if (n > 0) lineStats = '+$n';
  }

  final hasDetail = args.isNotEmpty || result.isNotEmpty;

  return CotStep(
    // ---------------------------------------------------------------
    // 图标：运行中呼吸圆点，结束后扳手
    // ---------------------------------------------------------------
    icon: running
        ? _DotLoading(color: AColors.accent)
        : Icon(Icons.build_outlined, size: 14, color: AColors.muted),

    // ---------------------------------------------------------------
    // 标题行
    // ---------------------------------------------------------------
    label: Text(
      '调用工具 $name',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: running ? AColors.accent : AColors.muted,
      ),
    ),

    extra: lineStats.isEmpty
        ? null
        : Text(
            running ? '生成中 · $lineStats' : lineStats,
            style: TextStyle(
              fontSize: 11,
              fontFamily: 'monospace',
              color: AColors.violet,
            ),
          ),

    // ---------------------------------------------------------------
    // 展开内容：参数 + 结果 + 查看完整结果
    // ---------------------------------------------------------------
    content: hasDetail
        ? _ToolDetailBody(
            args: args,
            result: result,
            running: running,
            name: name,
          )
        : null,
  );
}

/// 展开后的内容体。
class _ToolDetailBody extends StatelessWidget {
  const _ToolDetailBody({
    required this.args,
    required this.result,
    required this.running,
    required this.name,
  });

  final String args;
  final String result;
  final bool running;
  final String name;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (args.isNotEmpty) ...[
          Text('参数',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AColors.faint)),
          const SizedBox(height: 2),
          Text(
            args,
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
        if (result.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(running ? '运行中…' : '结果',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AColors.faint)),
          const SizedBox(height: 2),
          Text(
            result.trim(),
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
          onTap: () => _showDetail(context),
          behavior: HitTestBehavior.opaque,
          child: Text(
            '查看完整结果',
            style: TextStyle(fontSize: 11.5, color: AColors.accent),
          ),
        ),
      ],
    );
  }

  /// 详情弹窗（一代 AlertDialog 同构）。
  void _showDetail(BuildContext context) {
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
                  raw: args,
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
                  raw: result.isEmpty ? '（尚无结果）' : result,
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
              Clipboard.setData(
                  ClipboardData(text: result.isEmpty ? args : result));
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
          raw.trim().isEmpty ? '（无）' : raw,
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