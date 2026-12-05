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
import 'dart:convert' show jsonDecode;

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
    // 【稳定身份】toolCallId 让流式刷新时 _StepTileState 不被重建，
    //   用户点开的详情不会自动收起。
    id: 'tool-${part.toolCallId}',

    // ---------------------------------------------------------------
    // 图标：运行中呼吸圆点，结束后扳手
    // ---------------------------------------------------------------
    icon: running
        ? _DotLoading(color: AColors.accent)
        : Icon(Icons.build_outlined, size: 14, color: AColors.muted),

    // ---------------------------------------------------------------
    // 标题行：胶囊摘要「工具名 · 参数摘要」（流水线风格）
    // ---------------------------------------------------------------
    label: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: name,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              fontFamily: 'monospace',
              color: running ? AColors.accent : AColors.muted,
            ),
          ),
          if (_argsSummary(name, args).isNotEmpty) ...[
            const WidgetSpan(child: SizedBox(width: 6)),
            TextSpan(
              text: _argsSummary(name, args),
              maxLines: 1,
              style: TextStyle(
                fontSize: 11.5,
                fontFamily: 'monospace',
                color: AColors.faint,
              ),
            ),
          ],
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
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

/// 参数摘要：从 argumentsJson 里抽最有信息量的一个值做单行展示。
///
/// 【为什么只抽一个】胶囊行高度受限（maxLines:1），塞满 JSON 毫无
///   可读性。按工具名挑「那个字段」：
///     terminal/read_file/write_file/edit_file → path/command/file_path
///     其余 → 第一个字符串值或 key=value 截断
String _argsSummary(String toolName, String argsJson) {
  if (argsJson.trim().isEmpty) return '';
  try {
    final d = jsonDecode(argsJson);
    if (d is! Map) return argsJson.length > 40 ? '${argsJson.substring(0, 40)}…' : argsJson;
    const preferred = [
      'command', 'path', 'file_path', 'file', 'url', 'query', 'pattern',
      'old_string', 'new_string', 'content', 'name', 'id',
    ];
    for (final k in preferred) {
      final v = d[k];
      if (v == null) continue;
      final s = v.toString().replaceAll('\n', ' ').trim();
      if (s.isEmpty) continue;
      return s.length > 48 ? '${s.substring(0, 48)}…' : s;
    }
    // 兜底：第一个键值对
    if (d.isNotEmpty) {
      final k = d.keys.first;
      final s = d[k].toString().replaceAll('\n', ' ').trim();
      return '${k}=${s.length > 32 ? '${s.substring(0, 32)}…' : s}';
    }
    return '';
  } catch (_) {
    return argsJson.length > 40 ? '${argsJson.substring(0, 40)}…' : argsJson;
  }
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
          _CopyableBlock(
            text: args,
            monospace: true,
            maxHeight: 96,
          ),
        ],
        if (result.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Text(running ? '运行中…' : '结果',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AColors.faint)),
              const Spacer(),
              // 【一键复制结果】长输出时用户最常用的动作
              GestureDetector(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: result.trim()));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('结果已复制'),
                      duration: Duration(milliseconds: 800),
                    ),
                  );
                },
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Icon(Icons.copy_rounded,
                      size: 13, color: AColors.faint),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          _CopyableBlock(
            text: result.trim(),
            monospace: false,
            maxHeight: 200,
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
/// 【限高滚动 + 可选中 + 单独复制的文本块】
///
/// 【为什么不用旧版裸 Text（maxLines:4）】
///   4 行截断意味着长输出（编译日志、find 结果）用户永远看不全，
///   只能点「查看完整结果」进弹窗——多一层跳转。流水线风格的原则：
///   展开即读，限高滚动，复制按钮就近。
class _CopyableBlock extends StatelessWidget {
  const _CopyableBlock({
    required this.text,
    required this.monospace,
    required this.maxHeight,
  });

  final String text;
  final bool monospace;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(6),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: SelectableText(
          text.isEmpty ? '（无）' : text,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.45,
            fontFamily: monospace ? 'monospace' : null,
            color: AColors.muted,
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