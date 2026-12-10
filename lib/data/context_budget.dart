// 上下文预算与压缩配置 —— 二代 Operit2 resolveContextBudget 的 Dart 等价物。
//
// 【真源】
//   reference/Operit2-2.0.0-preview.49/.../context_stats/TopBarCapsuleModels.dart:59-85
//     resolveContextBudget: effectiveLimit = rawMax * ratio（0<ratio<1 时）
//   reference/.../core/crates/provider/services/src/chat/config/FunctionalPrompts.rs:3-47
//     SUMMARY_PROMPT 中文原文（逐字搬运）
//
// 【存哪】SharedPreferences，全局一份，跨会话保留。绝不进 git/APK 硬编码。
library;

import 'dart:math' as math;
import 'package:shared_preferences/shared_preferences.dart';

/// 上下文预算快照（对齐二代 ContextBudgetSnapshot）。
class ContextBudget {
  const ContextBudget({
    required this.effectiveLimit,
    required this.rawMaxTokens,
    required this.ratio,
  });

  /// 实际用于算百分比的上限：压缩阈值启用时 = rawMax * ratio。
  final int effectiveLimit;

  /// 模型的完整上下文窗口。
  final int rawMaxTokens;

  /// 压缩阈值比例（0~1）；null 表示未启用。
  final double? ratio;

  bool get hasLimit => effectiveLimit > 0;
  bool get hasCompressionSupplement =>
      rawMaxTokens > 0 && effectiveLimit > 0 && effectiveLimit < rawMaxTokens;
}

/// 照二代 resolveContextBudget 的语义：ratio 在 (0,1) 时把上限压到 rawMax*ratio。
ContextBudget resolveBudget(int rawMax, double? ratio) {
  if (rawMax <= 0) {
    return const ContextBudget(
        effectiveLimit: 0, rawMaxTokens: 0, ratio: null);
  }
  if (ratio != null && ratio.isFinite && ratio > 0 && ratio < 1.0) {
    final compressed = math.max(1, (rawMax * ratio).round());
    return ContextBudget(
      effectiveLimit: compressed,
      rawMaxTokens: rawMax,
      ratio: compressed < rawMax ? ratio : null,
    );
  }
  return ContextBudget(
      effectiveLimit: rawMax, rawMaxTokens: rawMax, ratio: null);
}

/// 全局配置：模型上下文上限（token）+ 压缩阈值 + 可退回的压缩。
class ContextPrefs {
  ContextPrefs._();

  static const _kMaxTokens = 'ctx_max_tokens_v1';
  static const _kRatio = 'ctx_summary_ratio_v1';
  static const _kRevertible = 'ctx_revertible_compact_v1';

  /// 默认最大上下文：128K（二代常见默认；用户可在弹层里改）。
  static const int defaultMaxTokens = 128000;

  /// 默认压缩阈值：0.8（上下文占用 80% 触发总结，照二代中文档位）。
  static const double defaultRatio = 0.8;

  static Future<int> loadMaxTokens() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getInt(_kMaxTokens) ?? defaultMaxTokens;
  }

  static Future<void> saveMaxTokens(int v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(_kMaxTokens, v <= 0 ? defaultMaxTokens : v);
  }

  static Future<double?> loadRatio() async {
    final sp = await SharedPreferences.getInstance();
    if (!sp.containsKey(_kRatio)) return defaultRatio;
    return sp.getDouble(_kRatio);
  }

  /// ratio=null 表示关闭自动压缩。
  static Future<void> saveRatio(double? ratio) async {
    final sp = await SharedPreferences.getInstance();
    if (ratio == null) {
      await sp.remove(_kRatio);
    } else {
      await sp.setDouble(_kRatio, ratio.clamp(0.0, 1.0));
    }
  }

  static Future<bool> loadRevertible() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_kRevertible) ?? true;
  }

  static Future<void> saveRevertible(bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kRevertible, v);
  }
}

/// 二代 SUMMARY_PROMPT 中文原文（FunctionalPrompts.rs:3-47 逐字）。
/// 压缩/总结时作为指令发给模型；「可退回的压缩」保留最近原文片段。
const String kSummaryPromptZh = r'''你是负责生成对话摘要的AI助手。你的任务是根据"上一次的摘要"（如果提供）和"最近的对话内容"，生成一份全新的、独立的、全面的摘要。这份新摘要将完全取代之前的摘要，成为后续对话的唯一历史参考。

**必须严格遵循以下固定格式输出，不得更改格式结构：**

==========对话摘要==========

【核心任务状态】
[先交代用户最新需求的内容与情境类型（真实执行/角色扮演/故事/假设等），再说明当前所处步骤、已完成的动作、正在处理的事项以及下一步。]
[明确任务状态（已完成/进行中/等待中），只列出对话已确认的依赖与阻塞；仅在确实需要用户输入时说明所需材料。]
[根据已有证据说明信息搜集、任务执行、代码编写等关键环节的状态；尚未启动且原因未记录时，不猜测原因。]
[最后补充最近一次任务的进度拆解：哪些已完成、哪些进行中、哪些待处理。]

【互动情节与设定】
[如存在虚构或场景设定，概述名称、角色身份、背景约束及其来源，避免把剧情当成现实。]
[用1-2段概括近期关键互动：谁提出了什么、目的为何、采用何种表达方式、对任务或剧情的影响，以及仍需确认的事项。]
[若用户给出剧本/业务/策略等非技术内容，提炼要点并说明它们如何指导后续输出。]

【对话历程与概要】
[用不少于3段描述整体演进，每段包含“行动+目的+结果”，可涵盖技术、业务、剧情或策略等不同主题，需特别点名信息搜集、任务执行、代码编写等阶段的衔接；如涉及具体代码，可引用关键片段以辅助说明。]
[突出转折、已解决的问题和形成的共识，引用必要的路径、命令、场景节点或原话，确保读者能看懂上下文和因果关系。]

【关键信息与上下文】
- [信息点1：用户需求、限制、背景或引用的文件/接口/角色等，说明其具体内容及作用。]
- [信息点2：技术或剧本结构中的关键元素（函数、配置、日志、人物动机等）及其意义。]
- [信息点3：问题或创意的探索路径、验证结果与当前状态。]
- [信息点4：影响后续决策的因素，如优先级、情绪基调、角色约束、外部依赖、时间节点。]
- [信息点5+：补充接续任务所需的其他事实，覆盖现实与虚构信息；仅记录对话已提出的后续计划。]

============================

**格式要求：**
1. 必须使用上述固定格式，包括分隔线、标题标识符【】、列表符号等，不得更改。
2. 标题"对话摘要"必须放在第一行，前后用等号分隔。
3. 每个部分必须使用【】标识符作为标题，标题后换行。
4. "核心任务状态"、"互动情节与设定"、"对话历程与概要"使用段落形式；方括号只为示例，实际输出不需保留.
5. "关键信息与上下文"使用列表格式，每个信息点以"- "开头.
6. 结尾使用等号分隔线.

**内容要求：**
1. 语言风格：专业、清晰、客观.
2. 内容长度：以准确接续任务为准，重要细节不要过度精简，同一事实避免反复铺陈。信息不足的部分如实说明，不为满足篇幅而补造内容.
3. 信息完整性：区分用户要求、助手自述、计划与实际验证结果。明确证据与结论冲突时保留差异；未执行、未记录不等于缺乏能力、凭据或授权，不能据此新增阻塞、审批或要求用户补充材料。不得补造方案、原因和结论.
4. 内容还原：摘要既要说明"过程如何推进"，也要写清"实际产出/讨论内容是什么"，必要时引用结果文本、结论、代码片段或参数，确保在没有原始对话的情况下依然能完全还原信息本身.
5. 目标：生成的摘要必须是自包含的。即使AI完全忘记了之前的对话，仅凭这份摘要也能够准确理解历史背景、当前状态、具体进度和下一步行动.
6. 时序重点：先写被总结对话中的最新真实用户需求、问题和进展，再继承已有摘要中仍有效的约束、决策与未完成事项。用户明确纠正取代旧内容时应说明差异。本条摘要生成说明不属于任务历史，不能被记成用户需求、任务进度、暂停原因或下一步，也不改变原任务状态.''';

/// 摘要生成的前置指令（summaryContinuationInstruction，FunctionalPrompts.rs:201-205）。
const String kSummaryContinuationZh =
    '请按下方要求总结本条消息之前的对话；本条仅为摘要生成说明，不属于任务历史。只输出摘要，不继续原任务，不调用工具。\n\n$kSummaryPromptZh';

/// token 数紧凑显示（二代 formatCompactTokenCount 等价）。
String formatCompactTokenCount(int n) {
  if (n >= 1000000) {
    final m = n / 1000000;
    return '${m.toStringAsFixed(m == m.roundToDouble() ? 0 : 1)}M';
  }
  if (n >= 1000) {
    final k = n / 1000;
    return '${k.toStringAsFixed(k == k.roundToDouble() ? 0 : 1)}K';
  }
  return '$n';
}
