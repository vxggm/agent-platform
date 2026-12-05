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

import 'package:flutter/material.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'chain_of_thought.dart';
import 'tool_activity_row.dart';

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
///
/// 【2026-12-05 换成 Operit2 的工具 UI】
///   旧实现是本文件自绘「标题行 + 参数块 + 结果块」，
///   现在统一走 tool_activity_row.dart 的 ToolCallRow：
///     · 标题行带图标 + 工具名 + 目标摘要 + 状态图标/流式光标
///     · 参数、结果各自独立折叠 + 独立复制 + 各自限高 240
///   本文件退化为「ToolPart → CotStep」的适配层。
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

  // 成功/失败判定：
  //   · 仍在执行 → isSuccess = null（显示流式光标）
  //   · 执行完 → 看结果里有没有明显错误标记
  //     工具层把错误写进 content（如「错误：command 为空」），
  //     所以用前缀匹配判断，比解析 JSON 更稳。
  final bool? isSuccess = running
      ? null
      : !(result.startsWith('错误：') || result.startsWith('Error'));

  final presentation = ToolPresentation.fromCall(
    toolName: name,
    rawParams: part.input,
    result: result,
    isSuccess: isSuccess,
  );

  return CotStep(
    // 稳定身份：toolCallId 让流式刷新时 State 不被重建
    id: 'tool-${part.toolCallId}',

    // 图标由 ToolCallRow 自己画（按工具名映射），
    // 这里给 null 让它用默认圆点占位，避免时间线出现两个图标。
    icon: null,

    // 标题直接交给 ToolCallRow（它自带完整标题行布局）
    label: const SizedBox.shrink(),

    // 整个工具卡片作为「内容」渲染，
    // 让它能享受完整的三层结构和折叠动画。
    content: ToolCallRow(
      presentation: presentation,
      isStreaming: running,
    ),

    // 【为什么 initiallyExpanded = true 但不会堆屏】
    //   ToolCallRow 内部默认 _expanded = false（只显示标题行），
    //   而它的「参数/结果」子块也各自默认收起。
    //   所以这里 true 只是让 CotStep 别把整个卡片折叠掉，
    //   实际视觉高度就是一行标题 —— 不会堆屏。
    initiallyExpanded: true,

    // extra 放耗时（薄薄一位，不占额外行）
    extra: _durationExtra(part, running, ''),
  );
}
