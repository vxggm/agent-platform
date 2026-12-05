// ChainOfThought —— 时间线步骤容器（照**一代** ui/ChainOfThought.kt 逐条移植）。
//
// 【一代真源】app/src/main/java/com/agentpad/workspace/ui/ChainOfThought.kt
//   （上游 RikkaHub 2.4.17 ChatMessageReasoning / ChatMessageTools）
//
// 【上一版为什么是错的】
//   我给每个工具调用做一个独立小卡片，一个个方块堆在一起，
//   突兀、没关联、没有整体折叠。一代根本不是这样：
//   **所有步骤（思考 / 工具 / …）在同一个 Card 里，由一条竖线串成时间线。**
//
// 【一代的六个关键机制，这里一一对应】
//   ① 统一容器：一个 Card(圆角 16) 包住全部步骤，不是每步一张卡
//   ② 竖线时间线：在 x=12dp 画 1dp 竖线，上下各留 18dp
//   ③ 图标遮线：图标外层 Box(20dp, 卡片底色填充) 把竖线遮断 ——
//      这是时间线看起来「干净」的核心，不做就是一条线穿过所有图标
//   ④ 整体折叠：步骤数 > 2 时顶部出现「展开其余 N 步 / 收起步骤」，
//      折叠态只显示最后 2 步
//   ⑤ 弹性动画：AnimatedSize + easeOutBack 让展开/收起有回弹感
//   ⑥ 内容缩进：start 32dp / top 4 / bottom 8，与 label 文字对齐
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 一个步骤的声明式描述。
class CotStep {
  const CotStep({
    required this.label,
    this.id,
    this.icon,
    this.extra,
    this.content,
    this.initiallyExpanded = false,
    this.isPreview = false,
    this.onTap,
    this.tintCardColor,
  });

  /// 【稳定身份标识（2026-12-05 修复流式打断展开态）】
  ///
  /// 【为什么必须有】
  ///   时间线容器用 ValueKey(s) 给每个步骤建 State。CotStep 每次流式
  ///   刷新都是**新建的实例**且没重写 ==，ValueKey 相等性走 identity →
  ///   每个 chunk 到达时 _StepTileState 整棵重建：
  ///     · 你刚点开的工具详情自动收起（_open 归 false）
  ///     · 思考三态机的用户手势（_userTouched）被重置
  ///     · 长任务时整条时间线闪一下
  ///   给 id（工具用 toolCallId、思考用时间戳/序号）后 key 稳定，
  ///   State 跨重建保留，展开态和手势不再丢。
  ///
  /// 【为什么不用 == 重写代替】
  ///   == 要连 label/content 等 Widget 字段一起比，而 Widget 每次重建
  ///   也是新实例，比不出稳定结果。id 是数据层的身份，最可靠。
  final String? id;

  /// 标题行（通常是一个 Text）。
  final Widget label;

  /// 左侧图标；为 null 时画一个小圆点（一代同款）。
  final Widget? icon;

  /// 标题右侧的附加信息（如 +12 行数统计）。
  final Widget? extra;

  /// 展开后的内容；为 null 表示该步骤不可展开。
  final Widget? content;

  /// 初始是否展开（思考步骤在流式时用 true 进「预览态」）。
  final bool initiallyExpanded;

  /// 【预览态（2026-12-04 照一代 ReasoningCardState.Preview）】
  ///
  /// 【为什么需要第三态】
  ///   一代是**三态**，不是两态（ChatSteps.kt:57-61）：
  ///     Collapsed(false)  只有标题行，内容完全隐藏
  ///     Preview(true)     内容可见但**限高 100dp + 上下渐隐 + 可滚动**
  ///     Expanded(true)    完整显示
  ///
  ///   流式思考时进 Preview：用户能看到"正在想什么"，但卡片不会
  ///   随思考长度无限长高（限高 100dp，超出滚动）。思考结束后自动
  ///   收回 Collapsed，只留「深度思考 X.X 秒」一行。
  ///
  ///   二代之前只有 initiallyExpanded（true = 全量展开），
  ///   所以流式时思考越长卡片越高，一屏全被思考占满 —— 这就是
  ///   主人说的「怎么还默认展开完整了」。
  final bool isPreview;

  /// 自定义点击行为（设置后优先于展开/折叠）。
  final VoidCallback? onTap;

  /// 覆盖图标遮线的底色（默认用卡片底色）。
  final Color? tintCardColor;
}

/// 时间线容器。
class ChainOfThought extends StatefulWidget {
  const ChainOfThought({
    super.key,
    required this.steps,
    this.collapsedVisibleCount = 2,
    this.collapsedAdaptiveWidth = false,
    this.onExpansionChanged,
    this.cardColor,
  });

  final List<CotStep> steps;

  /// 折叠时保留可见的尾部步骤数（一代默认 2）。
  final int collapsedVisibleCount;

  /// 折叠态是否用内容自适应宽度（气泡小胶囊用 true）。
  final bool collapsedAdaptiveWidth;

  final ValueChanged<bool>? onExpansionChanged;

  /// 容器底色（默认 AColors.surfaceAlt）。
  final Color? cardColor;

  @override
  State<ChainOfThought> createState() => _ChainOfThoughtState();
}

class _ChainOfThoughtState extends State<ChainOfThought> {
  bool _expanded = false;

  bool get _canCollapse => widget.steps.length > widget.collapsedVisibleCount;

  void _toggle() {
    setState(() => _expanded = !_expanded);
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = widget.cardColor ?? AColors.surfaceAlt;
    final lineColor = AColors.line;

    final visible = (_expanded || !_canCollapse)
        ? widget.steps
        : widget.steps
            .sublist(widget.steps.length - widget.collapsedVisibleCount);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: AnimatedSize(
        // ⑤ 弹性动画：一代用 spring(stiffness = 400)，这里用 easeOutBack 近似
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // ④ 顶部统一折叠条
            if (_canCollapse)
              InkWell(
                onTap: _toggle,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: Center(
                          child: Icon(
                            _expanded ? Icons.expand_less : Icons.expand_more,
                            size: 16,
                            color: AColors.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _expanded
                            ? '收起步骤'
                            : '展开其余 ${widget.steps.length - widget.collapsedVisibleCount} 步',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AColors.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // ② 竖线时间线
            Stack(
              children: [
                Positioned(
                  left: 11.5, // 12dp 中心，线宽 1
                  top: 18,
                  bottom: 18,
                  child: Container(width: 1, color: lineColor),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < visible.length; i++)
                      _StepTile(
                        // 【稳定 key】优先用 step.id（toolCallId 等），
                        //   没有 id 才退回下标。下标在「折叠态只显示尾部」
                        //   场景下也稳定（尾部切片的下标不随头部增删变化）。
                        key: ValueKey(visible[i].id ?? 'idx$i'),
                        step: visible[i],
                        cardColor: visible[i].tintCardColor ?? cardColor,
                        adaptiveWidth: widget.collapsedAdaptiveWidth,
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 单个步骤（对应一代 ChainOfThoughtStepContent）。
class _StepTile extends StatefulWidget {
  const _StepTile({
    super.key,
    required this.step,
    required this.cardColor,
    required this.adaptiveWidth,
  });

  final CotStep step;
  final Color cardColor;
  final bool adaptiveWidth;

  @override
  State<_StepTile> createState() => _StepTileState();
}

class _StepTileState extends State<_StepTile> {
  late bool _open = widget.step.initiallyExpanded;
  bool _userTouched = false;

  bool get _hasContent => widget.step.content != null;

  @override
  void didUpdateWidget(covariant _StepTile old) {
    super.didUpdateWidget(old);

    // 【isPreview 变化时同步 _open（2026-12-04 三态机）】
    //
    //   流式开始：isPreview false → true
    //     自动展开，让用户看到「正在想什么」（一代 Preview 语义）
    //   流式结束：isPreview true → false
    //     自动收起（一代 ChatSteps.kt:159 `state == Preview → Collapsed`）
    //
    //   ⚠ 一代这个收起**不看用户是否点过**：
    //     ChatSteps.kt:159 的条件只有 `state == Preview`，没有 _userTouched。
    //     主人反馈过「展开之后不会自动缩小」，就是当初多加了这层判断。
    //     这里照一代：只要从 preview 变成非 preview，就收起。
    if (old.step.isPreview != widget.step.isPreview) {
      if (widget.step.isPreview) {
        _open = true; // 开始流式 → 自动展开进 preview
      } else {
        _open = false; // 流式结束 → 自动收起
      }
      _userTouched = false; // 新一轮可以重新自动展开
      return;
    }

    // 旧的 initiallyExpanded 逻辑（保留给非 preview 场景）
    if (!_userTouched &&
        widget.step.initiallyExpanded != old.step.initiallyExpanded) {
      _open = widget.step.initiallyExpanded;
    }
  }

  void _toggle() {
    _userTouched = true;
    setState(() => _open = !_open);
  }

  @override
  Widget build(BuildContext context) {
    final fillMax = !widget.adaptiveWidth || _open;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // ---------- Label 行 ----------
        InkWell(
          onTap: widget.step.onTap ?? (_hasContent ? _toggle : null),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisSize: fillMax ? MainAxisSize.max : MainAxisSize.min,
              children: [
                // ③ 图标遮线：24 宽居中 → 20dp 底色块盖住竖线 → 14dp 图标
                SizedBox(
                  width: 24,
                  child: Center(
                    child: Container(
                      width: 20,
                      height: 20,
                      color: widget.cardColor, // ← 关键：遮住背后的竖线
                      alignment: Alignment.center,
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: widget.step.icon ??
                            Center(
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: AColors.muted,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),

                // Label
                if (fillMax)
                  Expanded(child: widget.step.label)
                else
                  Flexible(fit: FlexFit.loose, child: widget.step.label),

                // Extra
                if (widget.step.extra != null) ...[
                  const SizedBox(width: 6),
                  widget.step.extra!,
                ],

                // 指示器
                if (widget.step.onTap != null)
                  Icon(Icons.chevron_right, size: 16, color: AColors.faint)
                else if (_hasContent)
                  Icon(
                    _open ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: AColors.faint,
                  ),
              ],
            ),
          ),
        ),

        // ---------- 展开内容（⑥ 缩进对齐 label）----------
        //
        // 【preview 态处理（2026-12-04 照一代三态机）】
        //   step.isPreview=true 表示「流式思考中」，此时：
        //     · 内容区默认可见（不等用户点开）
        //     · 高度由 content 自己限（_ReasoningBody 的 100dp 上限）
        //   step.isPreview=false 且用户点开 → 完整摊平。
        //
        //   为什么用 _open || step.isPreview 而不是只 _open：
        //     流式中用户没点，也要能看见「正在想什么」（一代 Preview 语义）。
        //     一旦流式结束，isPreview 变 false，_open 若为 false 就自动收起
        //     —— 正好是一代「结束即收 collapsed」的行为。
        if ((_open || widget.step.isPreview) && _hasContent)
          Padding(
            padding: const EdgeInsets.only(left: 32, top: 4, bottom: 8),
            child: widget.step.content,
          ),
      ],
    );
  }
}