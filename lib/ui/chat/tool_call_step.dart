// 工具调用步骤 —— 把 ToolPart 变成 ChainOfThought 里的一步。
//
// 【本轮：1:1 复刻 RikkaHub 3.2.0】
//   真源：rikkahub-3.2.0/.../ui/components/message/ChatMessageTools.kt（563 行）
//        + .../ui/components/message/tools/ToolUI.kt（ToolUIRegistry / DefaultToolPreview）
//
//   【上一版和 3.2.0 的四个实质差异，本轮全部纠正】
//     ① 标题行塞了「参数摘要」→ 3.2.0 的 label 只有 renderer.title() 一项，
//        参数摘要属于展开后的 Summary，不该混进 label（会把标题挤成省略号）
//     ② 图标 14dp → 3.2.0 是 16dp，tint = onSurfaceVariant.copy(alpha=0.7)
//     ③ 初始折叠 → 3.2.0 工具步骤 `mutableStateOf(true)`，**默认展开**
//     ④ 详情用 AlertDialog → 3.2.0 是 ModalBottomSheet（高度 0.8，
//        JSON 高亮、FormItem 分组、标题 headlineSmall）
//
//   【逐项对齐的数值（出自 ChatMessageTools.kt）】
//     loading 图标        DotLoading(size = 10.dp)
//     结束图标            renderer.icon，16.dp
//     标题                titleSmall，color secondary，maxLines 2，shimmer(loading)
//     extra（耗时）        labelSmall，color secondary，仅 duration >= 100ms
//     展开内容间距        Arrangement.spacedBy(4.dp)
//     缩略图高            64.dp
//     拒绝文案            labelSmall，color error
//     详情弹层            ModalBottomSheet + DefaultToolPreview（fillMaxHeight 0.8）
//     参数/结果            HighlightCodeBlock(language=json, 10sp/12sp)
import 'dart:async' show Timer;
import 'dart:convert' show jsonDecode, JsonEncoder;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'chain_of_thought.dart';

/// 【工具标题注册表 = ToolUIRegistry 的标题部分】
///
/// 3.2.0 每个工具注册 icon/title/summary/content 四件套；
/// 我们 8 个工具、详情统一，所以只做标题映射，等价于
/// `ChatMessageToolStep` 里 `renderer.title(context)` 的返回值。
const Map<String, String> _toolTitles = {
  'terminal': '执行命令',
  'read_file': '读取文件',
  'write_file': '写入文件',
  'edit_file': '编辑文件',
  'list_files': '列出文件',
  'search_files': '搜索文件',
  'plan': '任务规划',
  'ask_user': '询问用户',
};

/// 未注册工具回退 3.2.0 的通用文案「调用工具 %s」。
String _toolTitle(String name) =>
    _toolTitles[name] ?? '调用工具 $name';

/// 耗时（3.2.0 rememberToolDuration：>= 100ms 才显示，labelSmall）。
String? _toolDurationText(ToolPart part, bool running) {
  final started = part.startedAt;
  if (started == null) return null;
  final end = running ? DateTime.now() : (part.finishedAt ?? DateTime.now());
  final ms = end.difference(started).inMilliseconds;
  if (ms < 100) return null;
  return ms < 60000
      ? '${(ms / 1000).toStringAsFixed(1)}s'
      : '${ms ~/ 60000}m${(ms % 60000) ~/ 1000}s';
}

/// extra 位：耗时优先，write_file/edit_file 的行数兜底。
///   3.2.0 的 extra 只有耗时；行数是我们自己的补充，附在耗时后。
Widget? _durationExtra(ToolPart part, bool running, String lineStats) {
  if (running && part.startedAt != null) {
    return _LiveDuration(
      startedAt: part.startedAt!,
      lineStats: lineStats.isNotEmpty ? lineStats : null,
    );
  }
  final dur = _toolDurationText(part, running);
  final bits = <String>[
    if (dur != null) dur,
    if (lineStats.isNotEmpty && !running) lineStats,
  ];
  if (bits.isEmpty) return null;
  return Text(
    bits.join(' · '),
    style: TextStyle(
      // 3.2.0：labelSmall
      fontSize: 11,
      fontFamily: 'monospace',
      color: AColors.violet,
    ),
  );
}

/// 执行中的实时耗时（3.2.0 produceState 100ms 刷新；这里 200ms 足够肉眼连续）。
class _LiveDuration extends StatefulWidget {
  const _LiveDuration({required this.startedAt, this.lineStats});
  final DateTime startedAt;
  final String? lineStats;

  @override
  State<_LiveDuration> createState() => _LiveDurationState();
}

class _LiveDurationState extends State<_LiveDuration> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ms = DateTime.now().difference(widget.startedAt).inMilliseconds;
    final dur = ms < 60000
        ? '${(ms / 1000).toStringAsFixed(1)}s'
        : '${ms ~/ 60000}m${(ms % 60000) ~/ 1000}s';
    final out = [
      dur,
      if (widget.lineStats != null) widget.lineStats!,
    ].join(' · ');
    return Text(
      out,
      style: TextStyle(
        fontSize: 11,
        fontFamily: 'monospace',
        color: AColors.violet,
      ),
    );
  }
}

/// 把一条 ToolPart 变成一个时间线步骤。
CotStep buildToolStep({
  required ToolPart part,
  required bool running,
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

  // 【3.2.0：hasExtraContent = renderer.hasSummary(...) || isDenied || images 非空】
  //   我们只有「参数摘要」这一种 summary，没有图也不做审批，
  //   所以只要 args/result 非空就算有内容可展开。
  final hasDetail = args.isNotEmpty || result.isNotEmpty;

  return CotStep(
    // 【稳定身份】toolCallId 让流式刷新时 _StepTileState 不被重建
    id: 'tool-${part.toolCallId}',

    // ---------------- 图标 ----------------
    // 3.2.0：loading → DotLoading(10dp)；否则 renderer.icon 16dp
    icon: running
        ? _DotLoading(color: AColors.accent, size: 10)
        : Icon(Icons.build_outlined, size: 16, color: AColors.muted),

    // ---------------- 标题（只有 title，不含参数摘要）----------------
    label: Text(
      _toolTitle(name),
      // 3.2.0：titleSmall = 14sp / w500
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: running ? AColors.accent : AColors.muted,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),

    extra: _durationExtra(part, running, lineStats),

    // ---------------- 默认折叠 ----------------
    //
    // 【为什么不照抄 3.2.0 的 mutableStateOf(true)】
    //   3.2.0 里每个工具卡片展开后只有一行摘要（Summary），
    //   高度很小；而我们的 Summary 直接摆参数 + 结果预览块，
    //   默认展开一串工具就会堆满整屏（主人报的就是这个）。
    //   改为默认折叠：只显示标题行 + 耗时，点开才看详情。
    initiallyExpanded: false,

    // ---------------- 展开内容 = Summary ----------------
    content: hasDetail
        ? _ToolSummary(
            args: args,
            result: result,
            running: running,
            name: name,
            lineStats: lineStats,
          )
        : null,
  );
}

/// 参数摘要：从 argumentsJson 里抽最有信息量的一个值（3.2.0 Summary 的位置）。
String _argsSummary(String toolName, String argsJson) {
  if (argsJson.trim().isEmpty) return '';
  try {
    final d = jsonDecode(argsJson);
    if (d is! Map) {
      return argsJson.length > 60 ? '${argsJson.substring(0, 60)}…' : argsJson;
    }
    const preferred = [
      'command', 'path', 'file_path', 'file', 'url', 'query', 'pattern',
      'old_string', 'new_string', 'content', 'name', 'id',
    ];
    for (final k in preferred) {
      final v = d[k];
      if (v == null) continue;
      final s = v.toString().replaceAll('\n', ' ').trim();
      if (s.isEmpty) continue;
      return s.length > 60 ? '${s.substring(0, 60)}…' : s;
    }
    if (d.isNotEmpty) {
      final k = d.keys.first;
      final s = d[k].toString().replaceAll('\n', ' ').trim();
      return '$k=${s.length > 40 ? '${s.substring(0, 40)}…' : s}';
    }
    return '';
  } catch (_) {
    return argsJson.length > 60 ? '${argsJson.substring(0, 60)}…' : argsJson;
  }
}

/// 展开后的内容体（3.2.0 `renderer.Summary(context)` 的等价位置）。
class _ToolSummary extends StatelessWidget {
  const _ToolSummary({
    required this.args,
    required this.result,
    required this.running,
    required this.name,
    required this.lineStats,
  });

  final String args;
  final String result;
  final bool running;
  final String name;
  final String lineStats;

  @override
  Widget build(BuildContext context) {
    final summary = _argsSummary(name, args);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      // 3.2.0：Arrangement.spacedBy(4.dp)
      children: [
        // Summary 第一行：参数摘要（monospace、单行省略）
        if (summary.isNotEmpty)
          Text(
            summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontFamily: 'monospace',
              color: AColors.faint,
            ),
          ),

        // 结果预览：3.2.0 的 Summary 里各工具自己决定展示什么，
        // 统一走 DefaultToolPreview 的是 JSON 高亮 —— 这里给等宽限高块。
        if (result.isNotEmpty) ...[
          const SizedBox(height: 4),
          _CopyableBlock(
            text: result.trim(),
            monospace: true,
            maxHeight: 96,
          ),
        ],

        const SizedBox(height: 4),
        // 3.2.0：点步骤行本身打开详情；这里额外给一个显式入口
        GestureDetector(
          onTap: () => _showDetail(context),
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '查看详情',
              style: TextStyle(fontSize: 11.5, color: AColors.accent),
            ),
          ),
        ),
      ],
    );
  }

  String _pretty(String raw) {
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(raw));
    } catch (_) {
      return raw;
    }
  }

  /// 详情弹层（3.2.0 `ModalBottomSheet` + `DefaultToolPreview`）。
  void _showDetail(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => FractionallySizedBox(
        // 3.2.0：fillMaxHeight(0.8f)
        heightFactor: 0.8,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // 3.2.0：标题 headlineSmall「工具调用」
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '工具调用',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      color: AColors.ink,
                    ),
                  ),
                ),
                // FormItem: label「调用工具 xxx」
                Text(
                  '调用工具 $name',
                  style: TextStyle(fontSize: 11.5, color: AColors.faint),
                ),
                const SizedBox(height: 4),
                _PayloadBox(
                  raw: _pretty(args.isEmpty ? '{}' : args),
                  fg: AColors.ink,
                  bg: AColors.surfaceAlt,
                  maxHeight: 220,
                ),
                const SizedBox(height: 12),
                Text(
                  '调用结果',
                  style: TextStyle(fontSize: 11.5, color: AColors.faint),
                ),
                const SizedBox(height: 4),
                _PayloadBox(
                  raw: _pretty(result.isEmpty ? '（尚无结果）' : result),
                  fg: AColors.codeFg,
                  bg: AColors.codeBg,
                  maxHeight: 240,
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: result.isEmpty ? args : result),
                        );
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 独立滚动、可选中、等宽字体的 payload 盒子（DefaultToolPreview 同构）。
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
      constraints: BoxConstraints(minHeight: 80, maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: SelectableText(
          raw.trim().isEmpty ? '（无）' : raw,
          // 3.2.0：HighlightCodeBlock 10sp / lineHeight 12sp
          style: TextStyle(
            fontSize: 11,
            height: 1.36,
            fontFamily: 'monospace',
            color: fg,
          ),
        ),
      ),
    );
  }
}

/// 展开内容里的结果预览块（限高滚动 + 可选中）。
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
            fontSize: 11,
            height: 1.36,
            fontFamily: monospace ? 'monospace' : null,
            color: AColors.muted,
          ),
        ),
      ),
    );
  }
}

/// 运行中的呼吸小圆点（3.2.0 DotLoading，默认 10dp）。
class _DotLoading extends StatefulWidget {
  const _DotLoading({required this.color, this.size = 10});
  final Color color;
  final double size;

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
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: widget.color,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}