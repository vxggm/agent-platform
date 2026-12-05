// 工具分组器 —— 1:1 移植 Operit2 preview.49 的 ThinkToolsXmlNodeGrouper.group()。
//
// 【真源】
//   reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/ui/features/chat/
//     components/part/ThinkToolsXmlNodeGrouper.dart:49-121
//
// 【49 版靠 XML tag 分组，我们靠 PartKind】
//   49 版：node.type == xmlBlock && xmlTagName ∈ {tool, tool_result, search, think}
//   我们：part.kind ∈ {tool, reasoning}（文档 §6 步骤 2 明确用 kind 判断）
//   四份数据一一对应：
//     xmlTagName 'tool'        → PartKind.tool 且 toolName 非空
//     xmlTagName 'tool_result' → PartKind.tool（同一 ToolPart 的 output）
//     xmlTagName 'think'       → PartKind.reasoning
//     xmlTagName 'search'      → PartKind.tool（toolName 含 search，见下）
//
// 【分组边界】
//   · text / image / document → 硬边界，单独成项（正文把活动切开）
//   · 连续 tool/reasoning     → 归一组（一轮工具活动）
//   · showThinkingProcess=false 时 reasoning 不算活动（对应 49 版
//     _isGroupActivityTag 里 think 受 showThinkingProcess 控制）
import '../../ai/models.dart';

/// 分组后的一项（对应 49 版 MarkdownGroupedItem）。
sealed class PartGroupItem {
  const PartGroupItem();
}

/// 单个部件（正文/图片/文档，或被拆散的活动）。
class PartSingleItem extends PartGroupItem {
  const PartSingleItem(this.index);
  final int index;
}

/// 一段连续活动区间（对应 49 版 MarkdownGroupItem）。
class PartGroupRange extends PartGroupItem {
  const PartGroupRange({
    required this.start,
    required this.endInclusive,
    required this.stableKey,
  });

  final int start;
  final int endInclusive;
  final String stableKey;

  int get length => endInclusive - start + 1;
}

/// 连续 tool/reasoning 分组策略。
class ThinkToolsPartGrouper {
  const ThinkToolsPartGrouper({this.showThinkingProcess = true});

  /// 是否把思考计入活动分组（对应 49 版 showThinkingProcess）。
  final bool showThinkingProcess;

  /// 把一个消息里的 parts 切成「单项 + 活动组」。
  ///
  /// 【稳定 key】用起始下标 'think-tools-$start'。同一条消息里
  /// 起始下标在流式追加时不变 → group 的 State 不会被重建 → 秒表不断。
  List<PartGroupItem> group(List<UIMessagePart> parts) {
    final out = <PartGroupItem>[];
    var i = 0;
    while (i < parts.length) {
      if (!_isActivity(parts[i])) {
        out.add(PartSingleItem(i));
        i++;
        continue;
      }
      var j = i;
      while (j < parts.length && _isActivity(parts[j])) {
        j++;
      }
      // 49 版：只有含 tool/search 的活动区间才成组（hasCallOrSearch）。
      // 纯思考区间拆回单项，走原来的富渲染（思考标题/时长/限高预览）。
      final hasTool = parts.sublist(i, j).any((p) => p.kind == PartKind.tool);
      if (hasTool) {
        out.add(PartGroupRange(
          start: i,
          endInclusive: j - 1,
          stableKey: 'think-tools-$i',
        ));
      } else {
        for (var k = i; k < j; k++) {
          out.add(PartSingleItem(k));
        }
      }
      i = j;
    }
    return out;
  }

  /// 是否为活动部件（对应 49 版 _isGroupActivityTag）。
  bool _isActivity(UIMessagePart part) {
    return switch (part.kind) {
      PartKind.tool => true,
      PartKind.reasoning => showThinkingProcess,
      _ => false,
    };
  }

  /// 组里是否含真实工具调用（对应 49 版 hasCallOrSearch）。
  ///
  /// 49 版用它决定「纯思考不折叠，有工具才成组」。我们保留这个语义：
  /// reasoning 段若单独成组但无工具，UI 层可以不折叠。
  bool hasToolCall(List<UIMessagePart> parts, PartGroupRange range) {
    for (var i = range.start; i <= range.endInclusive && i < parts.length; i++) {
      if (parts[i].kind == PartKind.tool) return true;
    }
    return false;
  }
}
