// 对话消息气泡 —— 移植自 Operit2（Flutter）BubbleStyleChatMessage 三件套。
//
// 【真源】
//   Operit2-2.0.0-preview.44/apps/flutter/app/lib/ui/features/chat/components/style/bubble/
//     BubbleStyleChatMessage.dart（149 行，分发器）
//     BubbleAiMessageComposable.dart（784 行，AI 气泡）
//     BubbleUserMessageComposable.dart（1043 行，用户气泡）
//     BubbleSurface.dart（8 行，转发到 operit_ui 包）
//   operit_ui 包：packages/operit_ui/lib/src/render/bubble_surface.dart
//
// 【从真源抄下来的关键数值（一个都不改）】
//   AI 气泡圆角                BorderRadius.all(Radius.circular(16))
//   气泡内容内边距             EdgeInsets.fromLTRB(left, 12, right, 12)
//     （left/right 默认 8，即 8/12/8/12）
//   消息行外边距               EdgeInsets.symmetric(vertical: 4)
//   气泡最小高度               minHeight: 44
//   头像尺寸                   themeBubbleAvatarSize（28）
//   头像与气泡间距             themeBubbleAvatarGap（8）
//   元数据标签缩进             EdgeInsets.only(top: 4, left: 4)
//   头像行与气泡间距           SizedBox(height: 6)
//   宽屏布局头像行间距         同 8
//
// 【「代码块/表格时自动全宽」这个机制（真源 _shouldUseExpandedBubbleLayout）】
//   一旦消息里有 codeBlock / table / image / blockLatex 节点，
//   气泡宽度从「按内容收缩」变成「撑满可用宽度」。
//   原因：代码和表格按字符/列宽排布，收缩到一半宽度会挤成一团，
//   必须给它整行。这条我们照抄。
//
// 【我们砍掉的部分（Operit2 私有）】
//   · BubbleImageStyle / LiquidGlassSurface：主题皮肤层的九宫格图片与毛玻璃
//     → 我们用纯色 + 圆角（AColors.surface / accentSoft）
//   · 鼠标悬停 / 长按 1.5s 才显示操作栏（桌面端交互）
//     → 触摸端我们是「消息下方常驻操作栏」，更直接
//   · MessageHeaderMetadata 里的 provider / token 明细弹层
//     → 我们的 nerd_line.dart 已有等价实现
//   · bubbleWideLayoutEnabled / avatarShape / avatarCornerRadius 等偏好项
//     → 直接固定为合理值，不做设置项
//   · 变体切换（selectedVariantIndex）在 renderIdentity 里
//     → 我们已有 branchCount 机制，不需要参与 key
//
// 【配色全部换 AColors】
//   backgroundColor（AI）      → AColors.surfaceAlt
//   backgroundColor（用户）    → AColors.accentSoft
//   textColor（AI）            → AColors.ink
//   textColor（用户）          → AColors.ink
//   onSurfaceVariant           → AColors.muted
//   onSurface                  → AColors.ink
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import 'md/md_node.dart';

/// 消息发送者类型（对应真源的 sender 字段）。
enum MessageSender { user, ai }

/// 气泡几何常量（对应真源 + operit_ui 主题常量）。
abstract final class BubbleMetrics {
  /// AI 气泡圆角（真源 BorderRadius.all(Radius.circular(16))）。
  static const double cornerRadius = 16;

  /// 用户气泡圆角。
  ///
  /// 【为什么用户气泡也用 16】
  ///   真源里两者共用同一个 bubbleShape（由 bubbleRoundedCornersEnabled 决定），
  ///   默认就是 16。原来我们用的是 24/6 的「尾巴角」方案（RikkaHub 风格），
  ///   现在按主人要求统一成 Operit2 的 16 全圆角。
  static const double userCornerRadius = 16;

  /// 气泡内边距（真源 contentPadding = fromLTRB(8, 12, 8, 12)）。
  static const EdgeInsets contentPadding = EdgeInsets.fromLTRB(8, 12, 8, 12);

  /// 消息行外边距（真源 Padding(vertical: 4)）。
  static const EdgeInsets rowPadding = EdgeInsets.symmetric(vertical: 4);

  /// 气泡最小高度（真源 BoxConstraints(minHeight: 44)）。
  static const double minHeight = 44;

  /// 头像边长（真源 themeBubbleAvatarSize）。
  static const double avatarSize = 28;

  /// 头像与气泡间距（真源 themeBubbleAvatarGap）。
  static const double avatarGap = 8;

  /// 元数据标签缩进（真源 Padding(top: 4, left: 4)）。
  static const EdgeInsets metadataPadding = EdgeInsets.only(top: 4, left: 4);

  /// 头像行与气泡之间的间距（真源 SizedBox(height: 6)）。
  static const double headerGap = 6;
}

/// 会话气泡宽度上限。
///
/// 【真源 resolveThemeBubbleMaxWidth 的逻辑】
///   普通布局：可用宽度 × 0.86（给头像和缩进留余量）
///   宽屏布局：可用宽度 × 0.75（更窄，读起来更舒服）
///   代码块/表格类消息：不限制（撑满宽度）
double bubbleMaxWidth(
  double availableWidth, {
  bool wideLayout = false,
}) {
  if (availableWidth <= 0) return double.infinity;
  final ratio = wideLayout ? 0.75 : 0.86;
  return availableWidth * ratio;
}

/// 判断消息是否需要「撑满宽度」。
///
/// 【为什么需要有这个（真源 _shouldUseExpandedBubbleLayout）】
///   代码块和表格按字符/列宽排布。如果气泡按内容收缩到 86%，
///   一个 10 列的表格会被挤到每列只有几个像素宽，完全不可读。
///   检测到这些节点类型时，气泡直接撑满可用宽度。
bool messageNeedsFullWidth(List<MarkdownNodeStable> nodes) {
  const fullWidthTypes = <MarkdownNodeType>{
    MarkdownNodeType.codeBlock,
    MarkdownNodeType.table,
    MarkdownNodeType.image,
    MarkdownNodeType.blockLatex,
  };
  for (final node in nodes) {
    if (fullWidthTypes.contains(node.type)) return true;
  }
  return false;
}

/// 气泡外壳（对应真源 BubbleSurface，去掉图片皮肤）。
class BubbleShell extends StatelessWidget {
  const BubbleShell({
    super.key,
    required this.color,
    required this.radius,
    required this.child,
  });

  final Color color;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: ColoredBox(
        color: color,
        child: Padding(
          padding: BubbleMetrics.contentPadding,
          child: child,
        ),
      ),
    );
  }
}

/// AI 消息气泡（对应真源 BubbleAiMessageComposable 的普通布局）。
///
/// 【布局结构（照抄真源 _NormalAiBubbleLayout）】
///   Padding(vertical: 4)
///     └ Row(crossAxisAlignment: start)
///         ├ [头像 28 + 间距 8]           ← 可选
///         └ Expanded
///             └ Column(crossAxisAlignment: start)
///                 ├ LayoutBuilder → Align(left) → ConstrainedBox(maxWidth, minHeight: 44)
///                 │    └ BubbleShell(contentPadding: 8/12/8/12) → 消息体
///                 └ 元数据标签（top:4, left:4）  ← 可选
class AiBubble extends StatelessWidget {
  const AiBubble({
    super.key,
    required this.body,
    this.avatar,
    this.header,
    this.metadata,
    this.needsFullWidth = false,
    this.maxWidth,
    this.backgroundColor,
  });

  /// 消息主体（Markdown / 思考链 / 工具行）。
  final Widget body;

  /// 头像（一般是模型 LOGO，28dp）。
  final Widget? avatar;

  /// 头像右侧的标题（模型名，用于宽屏布局）。
  final Widget? header;

  /// 气泡下方的元数据（模型名 / token 用量）。
  final Widget? metadata;

  /// 是否撑满宽度（有代码块/表格时为 true）。
  final bool needsFullWidth;

  /// 外部指定的最大宽度（不传则按可用宽度 × 0.86 算）。
  final double? maxWidth;

  /// AI 气泡底色。
  ///
  /// 【对应 49 版 ThemedChatMessage.dart:139-141】
  ///   bubbleAiBubbleColor 默认为 null → fallback 到 surfaceContainerHighest
  ///   （深色主题里几乎等于背景色）→ 视觉上就是无容器平铺。
  ///   只有用户在主题里主动指定气泡色时才显示容器。
  ///   所以这里默认 null = 不套 BubbleShell，直接带 contentPadding 平铺。
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final showAvatar = avatar != null;
    final showHeader = header != null;

    return Padding(
      padding: BubbleMetrics.rowPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ---- 头像 + 标题行（宽屏布局才显示标题）----
          if (showAvatar || showHeader) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (showAvatar) ...[
                  SizedBox(
                    width: BubbleMetrics.avatarSize,
                    height: BubbleMetrics.avatarSize,
                    child: avatar,
                  ),
                  const SizedBox(width: BubbleMetrics.avatarGap),
                ],
                if (showHeader)
                  Flexible(
                    child: DefaultTextStyle.merge(
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink,
                      ),
                      child: header!,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: BubbleMetrics.headerGap),
          ],

          // ---- 气泡本体 ----
          // 【主人定案 2026-12-05】去掉头像后 AI 消息全宽平铺：
          //   旧逻辑用 Align + maxWidth=86% 让正文收缩到内容宽，右侧空一截，
          //   视觉上像「没铺满」。现在没有头像/气泡壳，直接占满内容区。
          LayoutBuilder(
            builder: (context, constraints) {
              final bubble = backgroundColor == null
                  ? Padding(
                      padding: BubbleMetrics.contentPadding,
                      child: body,
                    )
                  : BubbleShell(
                      color: backgroundColor!,
                      radius: BubbleMetrics.cornerRadius,
                      child: body,
                    );

              // 只有外部显式传了 maxWidth 才左对齐限宽（当前无调用方传）。
              if (maxWidth != null) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: maxWidth!,
                      minHeight: BubbleMetrics.minHeight,
                    ),
                    child: bubble,
                  ),
                );
              }
              // 全宽平铺：Column 的 stretch 让这里拿到 tight 宽度约束。
              return ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: BubbleMetrics.minHeight,
                ),
                child: bubble,
              );
            },
          ),

          // ---- 元数据 ----
          if (metadata != null)
            Padding(
              padding: BubbleMetrics.metadataPadding,
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  fontSize: 10.5,
                  color: AColors.muted,
                  // 等宽数字：token 数跳动时宽度不抖
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                child: metadata!,
              ),
            ),
        ],
      ),
    );
  }
}

/// 用户消息气泡（对应真源 BubbleUserMessageComposable）。
///
/// 【和 AI 气泡的差异（照抄真源）】
///   · 右对齐（mainAxisAlignment: end）
///   · 头像在右侧（顺序反过来）
///   · 底色用 accentSoft 而不是 surfaceAlt
///   · 内容可以是「裸文本」也可以带附件
///   · 没有元数据行（用户消息不显示 token）
class UserBubble extends StatelessWidget {
  const UserBubble({
    super.key,
    required this.body,
    this.avatar,
    this.needsFullWidth = false,
    this.maxWidth,
  });

  final Widget body;
  final Widget? avatar;
  final bool needsFullWidth;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final showAvatar = avatar != null;

    return Padding(
      padding: BubbleMetrics.rowPadding,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final limit =
                    maxWidth ?? bubbleMaxWidth(constraints.maxWidth);
                final bubble = BubbleShell(
                  color: AColors.accentSoft,
                  radius: BubbleMetrics.userCornerRadius,
                  child: body,
                );

                final aligned = needsFullWidth
                    ? ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: BubbleMetrics.minHeight,
                        ),
                        child: bubble,
                      )
                    : Align(
                        alignment: Alignment.centerRight,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: limit,
                            minHeight: BubbleMetrics.minHeight,
                          ),
                          child: bubble,
                        ),
                      );
                return aligned;
              },
            ),
          ),
          // 用户头像在右侧
          if (showAvatar) ...[
            const SizedBox(width: BubbleMetrics.avatarGap),
            SizedBox(
              width: BubbleMetrics.avatarSize,
              height: BubbleMetrics.avatarSize,
              child: avatar,
            ),
          ],
        ],
      ),
    );
  }
}