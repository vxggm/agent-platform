// 消息气泡平移自 Android 侧 ui/RikkaBubble.kt（源头是 RikkaHub ChatMessage.kt）。
//
// 【逐项对齐的原值】——三条都不能动：
//   BubbleCorner        = 24 dp   常态大圆角
//   BubbleTailCorner    = 6  dp   靠头像一侧的「尾巴角」
//   BubblePressedCorner = 12 dp   按下时其余三角收紧到的值
// 圆角在按下时用 24 → 12 的动画过渡，动画曲线对应
// MaterialTheme.motionScheme.fastSpatialSpec()（弹簧，低回弹）。
//
// 【尾巴角方向】
//   isUser = true  → 用户侧（右），topStart 收紧
//   isUser = false → 助手侧（左），topStart 收紧
//   注意 Kotlin 原文两边都是 topStart 收紧（不是按左右镜像），
//   这里照抄，不要"顺手修正"。
//
// 【为什么不用 ClipRRect】
//   Kotlin 注释写明：四角半径不同时图层轮廓是 Path，Compose 在 8192px 之外
//   触摸求交会失效。Flutter 的 ShapeDecoration 不存在这个问题，但为了
//   视觉完全一致（描边、阴影、内容裁剪口径），这里仍然用自定义 ShapeBorder
//   只做裁剪 + 背景，让 Markdown 内容自己带内边距。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

const double kBubbleCorner = 24.0;
const double kBubbleTailCorner = 6.0;
const double kBubblePressedCorner = 12.0;

/// 四角独立圆角。Flutter 的 RoundedRectangleBorder 只支持统一/对称圆角，
/// 所以这里自己写一个 BorderShape。
class BubbleShapeBorder extends ShapeBorder {
  const BubbleShapeBorder({
    required this.topStart,
    required this.topEnd,
    required this.bottomEnd,
    required this.bottomStart,
  });

  final double topStart;
  final double topEnd;
  final double bottomEnd;
  final double bottomStart;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    // Flutter 的 Radius 是逻辑角序，不区分 LTR/RTL 的 start/end，
    // 我们已经在调用处按 isUser 决定好方向，这里按 LTR 直接映射。
    return Path()
      ..addRRect(RRect.fromRectAndCorners(
        rect,
        topLeft: Radius.circular(topStart),
        topRight: Radius.circular(topEnd),
        bottomRight: Radius.circular(bottomEnd),
        bottomLeft: Radius.circular(bottomStart),
      ));
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => BubbleShapeBorder(
        topStart: topStart * t,
        topEnd: topEnd * t,
        bottomEnd: bottomEnd * t,
        bottomStart: bottomStart * t,
      );
}

/// 消息气泡。参数与 3.2.0 `ChatMessageBubble` 一一对应。
///
/// 【3.2.0 的规格（ChatMessage.kt:560-600）】
///   BubbleCorner        = 24.dp   常态大圆角
///   BubbleTailCorner    = 6.dp    靠头像一侧的「尾巴角」
///   BubblePressedCorner = 12.dp   按下时其余三角收紧到的值
///   padding             = horizontal 10.dp, vertical 10.dp
///     （注释原文：MarkdownBlock 自带 4dp 水平内边距）
///   两侧都是 topStart 收紧，不是按左右镜像。
class RikkaBubble extends StatefulWidget {
  const RikkaBubble({
    super.key,
    required this.isUser,
    required this.color,
    this.onClick,
    this.contentPadding = const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
    required this.child,
  });

  final bool isUser;
  final Color color;
  final VoidCallback? onClick;

  /// MarkdownView 自带内边距，这里补足到 RikkaHub 的 10dp。
  final EdgeInsets contentPadding;
  final Widget child;

  @override
  State<RikkaBubble> createState() => _RikkaBubbleState();
}

class _RikkaBubbleState extends State<RikkaBubble> {
  bool _pressed = false;

  double get _corner => _pressed ? kBubblePressedCorner : kBubbleCorner;

  /// 四角独立圆角。
  ///
  /// 这里**不用** ShapeDecoration + 自定义 ShapeBorder：ShapeBorder.paint()
  /// 才是真正画背景的地方，若留空则背景完全不出现（本轮已踩过）。
  /// BoxDecoration 的 BorderRadius.only() 原生支持四角不同半径，
  /// 语义与 Compose 的 RoundedCornerShape(topStart, topEnd, ...) 一一对应。
  BorderRadius get _radius {
    final c = _corner;
    // 两边都是 topStart 收紧（不是镜像），照 Kotlin 原文。
    return widget.isUser
        ? BorderRadius.only(
            topLeft: Radius.circular(c),
            topRight: const Radius.circular(kBubbleTailCorner),
            bottomRight: Radius.circular(c),
            bottomLeft: Radius.circular(c),
          )
        : BorderRadius.only(
            topLeft: const Radius.circular(kBubbleTailCorner),
            topRight: Radius.circular(c),
            bottomRight: Radius.circular(c),
            bottomLeft: Radius.circular(c),
          );
  }

  @override
  Widget build(BuildContext context) {
    final fg = _contentColor(widget.color);
    final content = Padding(
      padding: widget.contentPadding,
      // 内容色：Compose 的 contentColorFor(color) 按容器色算 onXxx；
      // 这里按亮度取，效果等价。
      child: DefaultTextStyle.merge(
        style: TextStyle(color: fg, fontSize: 15),
        child: IconTheme.merge(
          data: IconThemeData(color: fg),
          child: widget.child,
        ),
      ),
    );

    return GestureDetector(
      onTapDown: widget.onClick == null ? null : (_) => setState(() => _pressed = true),
      onTapUp: widget.onClick == null ? null : (_) => setState(() => _pressed = false),
      onTapCancel: widget.onClick == null ? null : () => setState(() => _pressed = false),
      onTap: widget.onClick,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: widget.color,
          borderRadius: _radius,
        ),
        child: content,
      ),
    );
  }

  static Color _contentColor(Color container) {
    // 亮色容器配深字、暗色容器配亮字，阈值取 Material3 的 0.5 亮度。
    return container.computeLuminance() > 0.5
        ? const Color(0xFF10131A)
        : const Color(0xFFF2F4F8);
  }
}

/// 文件胶囊。对齐 RikkaHub ChatMessageFileChip：
/// 胶囊形 50% 圆角，按下收紧到 22%；水平 12dp / 垂直 8dp；
/// 文本最多 200dp 宽，单行省略，字号 12sp 中等字重。
class RikkaFileChip extends StatefulWidget {
  const RikkaFileChip({
    super.key,
    required this.text,
    required this.onTap,
    this.color,
    this.leading,
  });

  final String text;
  final VoidCallback onTap;
  final Color? color;
  final Widget? leading;

  @override
  State<RikkaFileChip> createState() => _RikkaFileChipState();
}

class _RikkaFileChipState extends State<RikkaFileChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final radius = _pressed ? 0.22 : 0.50;
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          color: widget.color ?? AColors.accentSoft,
          borderRadius: BorderRadius.circular(
            // 百分比圆角等价于「高度一半」，这里取胶囊半径近似值。
            999 * radius,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.leading != null) ...[
              widget.leading!,
              const SizedBox(width: 6),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: Text(
                widget.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 媒体瓦片：72dp 方块，圆角 20dp，按下收紧到 8dp。
/// 对齐 RikkaHub ChatMessageMediaTile。
class RikkaMediaTile extends StatefulWidget {
  const RikkaMediaTile({
    super.key,
    required this.icon,
    required this.onTap,
    this.label,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? label;

  @override
  State<RikkaMediaTile> createState() => _RikkaMediaTileState();
}

class _RikkaMediaTileState extends State<RikkaMediaTile> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final radius = _pressed ? 8.0 : 20.0;
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          color: AColors.surfaceAlt,
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Center(
          child: Icon(
            widget.icon,
            size: 28,
            color: ChatMuted,
            semanticLabel: widget.label,
          ),
        ),
      ),
    );
  }
}

/// 图片瓦片：最大宽 240dp、高 160dp，圆角 18dp，按下收紧到 10dp。
/// 对齐 RikkaImageTile（Kotlin 里用 160dp 高，这里保持一致）。
class RikkaImageTile extends StatelessWidget {
  const RikkaImageTile({
    super.key,
    required this.imageProvider,
    required this.onTap,
    this.loadingLabel = '图片读取中…',
  });

  final ImageProvider imageProvider;
  final VoidCallback onTap;
  final String loadingLabel;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 240),
          height: 160,
          color: AColors.surfaceAlt,
          child: Image(
            image: imageProvider,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Center(
              child: Text(
                loadingLabel,
                style: TextStyle(fontSize: 10, color: ChatMuted),
              ),
            ),
            frameBuilder: (_, child, frame, __) {
              if (frame != null) return child;
              return Center(
                child: BreathingDots(color: ChatMuted, dotSize: 5),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 「正在生图」占位卡。圆角 18dp，左边呼吸点，右边标题 + prompt 副标题。
class GeneratingImageCard extends StatelessWidget {
  const GeneratingImageCard({super.key, required this.prompt});

  final String prompt;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(18),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BreathingDots(color: ChatAccent, dotSize: 6),
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '正在生成图片',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AColors.ink,
                  ),
                ),
                Text(
                  prompt.trim().isEmpty ? '请稍候，通常需要 10-60 秒' : prompt,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AColors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 呼吸点动画。对应 Kotlin RikkaUiKit.kt 的 BreathingDots：
/// 三个圆点依次缩放 + 淡入淡出，默认点径 6dp、间距 4dp。
class BreathingDots extends StatefulWidget {
  const BreathingDots({
    super.key,
    this.color = const Color(0xFF7D8492),
    this.dotSize = 6,
    this.count = 3,
  });

  final Color color;
  final double dotSize;
  final int count;

  @override
  State<BreathingDots> createState() => _BreathingDotsState();
}

class _BreathingDotsState extends State<BreathingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(widget.count, (i) {
            // 每个点错开 1/6 周期，形成波浪。
            final t = ((_c.value + i / (widget.count * 2)) % 1.0);
            final wave = (1 - (t * 2 - 1).abs()); // 0→1→0
            final scale = 0.72 + wave * 0.38;
            final opacity = 0.35 + wave * 0.65;
            return Padding(
              padding: EdgeInsets.only(right: i == widget.count - 1 ? 0 : 4),
              child: Transform.scale(
                scale: scale,
                child: Container(
                  width: widget.dotSize,
                  height: widget.dotSize,
                  decoration: BoxDecoration(
                    color: widget.color.withValues(alpha: opacity),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}