// ChainOfThought —— 时间线步骤容器。
//
// 【本轮：1:1 复刻 RikkaHub 3.2.0】
//   真源：rikkahub-3.2.0/.../ui/components/ui/ChainOfThought.kt（567 行）
//
//   【上一版错在哪】
//     一代是「一条贯穿整卡的竖线 + 用卡片底色块把线遮断」。
//     3.2.0 已经改掉这套：**每个步骤自己画上下分段，在节点处留空**。
//     原注释写得很明确：
//       「每个步骤只绘制自己的连线分段并在节点处留空，避免使用离屏合成 +
//        BlendMode.Clear（离屏层过大时部分设备会退化，节点区域被清成黑块）」
//     所以这里照 3.2.0：不用 Stack 贯穿线、不用底色块遮线，
//     改 CustomPaint 画两段（上段到 centerY-gap，下段从 centerY+gap）。
//
//   【逐项对齐的数值（全部出自 ChainOfThought.kt）】
//     卡片圆角              RoundedCornerShape(20.dp)   ← 旧版 16
//     卡片内边距            horizontal 12dp / vertical 4dp
//     折叠条图标            16dp，tint primary
//     折叠条文字            labelMedium（12sp / w500），color primary
//     折叠条文案            「收起」/「再显示 %d 步」
//     折叠条点击区          clip small + padding vertical 4dp
//     折叠条宽度            expanded || !collapsedAdaptiveWidth → fillMaxWidth
//     折叠条图标槽          宽 24dp（与步骤图标对齐）
//     步骤行 padding        vertical 8dp
//     图标本体              Box(20dp) 居中 → 内部 14dp
//     无图标时的点          8dp 圆点，onSurfaceVariant
//     连线                  x = 12dp，1dp 宽，节点上下各留 gap = 10dp
//     展开内容缩进          start 32 / top 4 / bottom 8
//     展开内容的连线        if (!isLast) 一条全长线
//     箭头                  16dp，onSurfaceVariant
//     onClick 指示器        arrow_right（不是展开箭头）
//     动画                  animateContentSize(defaultSpatialSpec())
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 一个步骤的声明式描述（对应 3.2.0 的 ChainOfThoughtScope 抽象）。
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
  });

  /// 【稳定身份标识】
  ///
  /// 【为什么必须有】
  ///   时间线容器用 ValueKey 给每个步骤建 State。CotStep 每次流式刷新
  ///   都是新建实例且没重写 ==，ValueKey 相等性走 identity →
  ///   每个 chunk 到达时 _StepTileState 整棵重建：
  ///     · 你刚点开的工具详情自动收起
  ///     · 思考三态机的用户手势被重置
  ///     · 长任务时整条时间线闪一下
  ///   给 id（工具用 toolCallId、思考用时间戳）后 key 稳定。
  final String? id;

  /// 标题行（3.2.0 里各步骤自己给 titleSmall 样式）。
  final Widget label;

  /// 左侧图标；为 null 时画 8dp 小圆点（3.2.0 同款）。
  final Widget? icon;

  /// 标题右侧的附加信息（耗时、审批按钮）。
  final Widget? extra;

  /// 展开后的内容；为 null 表示该步骤不可展开。
  final Widget? content;

  /// 初始是否展开。
  final bool initiallyExpanded;

  /// 预览态（3.2.0 ReasoningCardState.Preview）：
  ///   内容可见但限高 100dp + 上下渐隐 + 可滚。
  final bool isPreview;

  /// 自定义点击行为（设置后优先于展开/折叠，指示器换成右箭头）。
  final VoidCallback? onTap;

}

/// 时间线容器（对应 3.2.0 `ChainOfThought`）。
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

  /// 折叠时保留可见的尾部步骤数（3.2.0：COLLAPSED_VISIBLE_STEPS = 2）。
  final int collapsedVisibleCount;

  /// 折叠态是否用内容自适应宽度（只含思考的块用 true）。
  final bool collapsedAdaptiveWidth;

  final ValueChanged<bool>? onExpansionChanged;

  /// 容器底色（3.2.0 默认 surfaceContainerHigh，这里映射 surfaceAlt）。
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

    // 3.2.0：expanded || !canCollapse → 全部；否则 takeLast(N)
    final visible = (_expanded || !_canCollapse)
        ? widget.steps
        : widget.steps
            .sublist(widget.steps.length - widget.collapsedVisibleCount);

    // 3.2.0：shouldFillCollapseControlWidth = expanded || !collapsedAdaptiveWidth
    final fillControlWidth = _expanded || !widget.collapsedAdaptiveWidth;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: cardColor,
        // ← 3.2.0: RoundedCornerShape(20.dp)
        borderRadius: BorderRadius.circular(20),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: AnimatedSize(
        // 3.2.0: animateContentSize(defaultSpatialSpec())
        // 这里 260ms + easeOutBack 复现「弹一下再收」的手感
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // ---------------- 顶部统一折叠条 ----------------
            if (_canCollapse)
              InkWell(
                onTap: _toggle,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisSize:
                        fillControlWidth ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      // 左侧 24dp 图标区，与步骤图标对齐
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
                        // 3.2.0 文案：chain_of_thought_collapse / show_more_steps
                        _expanded
                            ? '收起'
                            : '再显示 ${widget.steps.length - widget.collapsedVisibleCount} 步',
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

            // ---------------- 步骤列表 ----------------
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < visible.length; i++)
                  _StepTile(
                    // 稳定 key：优先 step.id，没有才退回下标
                    key: ValueKey(visible[i].id ?? 'idx$i'),
                    step: visible[i],
                    adaptiveWidth: widget.collapsedAdaptiveWidth,
                    isFirst: i == 0,
                    isLast: i == visible.length - 1,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 单个步骤（对应 3.2.0 `ChainOfThoughtStepContent`）。
class _StepTile extends StatefulWidget {
  const _StepTile({
    super.key,
    required this.step,
    required this.adaptiveWidth,
    required this.isFirst,
    required this.isLast,
  });

  final CotStep step;
  final bool adaptiveWidth;
  final bool isFirst;
  final bool isLast;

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

    // isPreview 变化时同步 _open（3.2.0 三态机的自动切换）：
    //   流式开始 → 展开进 preview
    //   流式结束 → 收起（ChatMessageReasoning.kt:96-109，受 autoCloseThinking 控制）
    //
    //   ⚠ 3.2.0 这个收起**不看用户是否点过**：条件只有状态本身。
    //     旧版多加了 _userTouched 判断，导致「展开之后不会自动缩小」。
    if (old.step.isPreview != widget.step.isPreview) {
      // 【修正：不能无条件清 _userTouched】
      //   旧写法每次 isPreview 变化都把 _userTouched 置 false，
      //   流式中 isPreview 反复抖动，用户刚点的「收起」被抹掉
      //   → 表现为「收不回去」。
      //   现在：用户点过就完全尊重用户；没点过才跟随 isPreview。
      if (!_userTouched) {
        _open = widget.step.isPreview;
      }
      return;
    }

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
    // 3.2.0：shouldFillMaxWidth = !collapsedAdaptiveWidth || contentVisible
    // 【contentVisible 修正】
    //   旧写法 = _open || isPreview：流式中 isPreview 恒 true，
    //   用户点「收起」把 _open 置 false，还是被 isPreview 拉开
    //   → **流式期间永远收不掉**（主人报的就是这个）。
    //   改为：用户点过（_userTouched）就完全以 _open 为准；
    //   没点过才让 isPreview 自动展开。
    final contentVisible =
        _userTouched ? _open : (_open || widget.step.isPreview);
    final fillMax = !widget.adaptiveWidth || contentVisible;
    final lineColor = AColors.line;

    // ---------------- Label 行 ----------------
    //
    // 3.2.0 在 Row 上 drawBehind 画两段线，节点（20dp）区域留空：
    //   · 上段：y ∈ [0, centerY - 10dp]（isFirst 不画）
    //   · 下段：y ∈ [centerY + 10dp, height]（isLast 不画）
    final labelRow = Row(
      mainAxisSize: fillMax ? MainAxisSize.max : MainAxisSize.min,
      children: [
        // 图标槽：宽 24dp（与折叠条图标对齐）
        SizedBox(
          width: 24,
          child: Center(
            // 3.2.0：Box(20dp) 居中 → 内部 14dp；不填底色（靠留空断线）
            child: SizedBox(
              width: 20,
              height: 20,
              child: Center(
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

        // 指示器（3.2.0：onClick → 右箭头；有内容 → 展开/收起箭头）
        if (widget.step.onTap != null)
          Icon(Icons.chevron_right, size: 16, color: AColors.faint)
        else if (_hasContent)
          Icon(
            _open ? Icons.expand_less : Icons.expand_more,
            size: 16,
            color: AColors.faint,
          ),
      ],
    );

    final labelRowPadded = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: CustomPaint(
        painter: _ConnectorPainter(
          isFirst: widget.isFirst,
          isLast: widget.isLast,
          color: lineColor,
        ),
        child: labelRow,
      ),
    );

    final tappable = InkWell(
      // onClick 优先于展开折叠（3.2.0 的 then 链顺序）
      onTap: widget.step.onTap ?? (_hasContent ? _toggle : null),
      borderRadius: BorderRadius.circular(8),
      child: labelRowPadded,
    );

    // ---------------- 展开内容 ----------------
    //
    // 3.2.0：if (contentVisible && hasContent)
    //   padding(start = 32, top = 4, bottom = 8)
    //   且 if (!isLast) 左侧画全长连线
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        tappable,
        if (contentVisible && _hasContent)
          CustomPaint(
            painter: _ConnectorPainter(
              isFirst: true,
              isLast: widget.isLast,
              color: lineColor,
              fullHeightLine: true,
            ),
            child: Padding(
              padding: const EdgeInsets.only(left: 32, top: 4, bottom: 8),
              child: widget.step.content!,
            ),
          ),
      ],
    );
  }
}

/// 连线画笔（3.2.0 `drawBehind` 的等价实现）。
///
/// x = 12dp（节点中心），1dp 宽，节点上下各留 10dp。
class _ConnectorPainter extends CustomPainter {
  const _ConnectorPainter({
    required this.isFirst,
    required this.isLast,
    required this.color,
    this.fullHeightLine = false,
  });

  final bool isFirst;
  final bool isLast;
  final Color color;

  /// 展开内容区：不留空，直接画到自身底部（3.2.0 只判断 isLast）。
  final bool fullHeightLine;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.butt;
    const x = 12.0;
    final centerY = size.height / 2;
    const gap = 10.0;

    if (fullHeightLine) {
      if (!isLast) {
        canvas.drawLine(const Offset(x, 0), Offset(x, size.height), paint);
      }
      return;
    }

    if (!isFirst) {
      canvas.drawLine(const Offset(x, 0), Offset(x, centerY - gap), paint);
    }
    if (!isLast) {
      canvas.drawLine(Offset(x, centerY + gap), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ConnectorPainter old) =>
      old.isFirst != isFirst ||
      old.isLast != isLast ||
      old.color != color ||
      old.fullHeightLine != fullHeightLine;
}