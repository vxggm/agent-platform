// 圆角 Q 弹设计系统。其余界面全部基于这一套，保证观感统一。
//
// 【设计语言】——「圆角 Q 弹」的四个可量化原则：
//   1. 圆角大而不烂：卡片 20、按钮 16、胶囊 999、输入框 18。
//      「Q」靠大圆角，但正文块不给圆角（否则像贴纸）。
//   2. 弹性曲线：所有按压 / 展开都用 springy 曲线，不用线性。
//      press  → Curves.easeOutBack（回弹感）
//      enter  → 弹簧，damping 0.7（弹一下稳住）
//      duration 120~260ms（超过 300ms 就变拖沓）
//   3. 层级靠「色差 + 阴影」双轨，不只靠阴影。
//      浅色底：surface 白 + shadow 6% 黑；paper 灰底托住。
//      深色：surface 提亮 + 边框代替阴影（深色下阴影几乎看不见）。
//   4. 间距 4 的倍数：4/8/12/16/20/24，页面边距统一 16。
//
// 【为什么不用 Material 的 elevation】
//   Material 的 elevation 在深色模式下会把容器「染色」（surfaceTint），
//   和我们的自定义色板打架。所以这里全部手写 BoxShadow + BorderSide。
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

// ============================================================
// 圆角 / 间距 / 时长常量
// ============================================================

class QRadius {
  const QRadius._();

  /// 卡片。
  static const double card = 20;

  /// 按钮 / 列表项。
  static const double button = 16;

  /// 输入框。
  static const double input = 18;

  /// 小标签 / chip。
  static const double chip = 12;

  /// 图标底托。
  static const double icon = 14;

  /// 全屏面板（对话框 / 底部弹层）。
  static const double sheet = 28;

  /// 胶囊（按钮高度一半）。
  static const double pill = 999;

  static BorderRadius cardR = BorderRadius.circular(card);
  static BorderRadius buttonR = BorderRadius.circular(button);
  static BorderRadius inputR = BorderRadius.circular(input);
  static BorderRadius chipR = BorderRadius.circular(chip);
  static BorderRadius sheetR = BorderRadius.circular(sheet);
}

class QSpace {
  const QSpace._();

  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;

  /// 页面统一边距。
  static const double page = 16;
}

class QDur {
  const QDur._();

  /// 按压反馈。
  static const Duration press = Duration(milliseconds: 120);

  /// 展开 / 收起。
  static const Duration expand = Duration(milliseconds: 240);

  /// 页面转场。
  static const Duration page = Duration(milliseconds: 260);
}

// ============================================================
// 曲线
// ============================================================

class QCurves {
  const QCurves._();

  /// 按压：轻微过冲后收回，产生「弹」的手感。
  static const Curve press = Curves.easeOutBack;

  /// 展开：弹簧，阻尼较大，不晃。
  static const Curve expand = Cubic(0.22, 1.0, 0.36, 1.0);

  /// 页面转场。
  static const Curve page = Curves.easeOutCubic;
}

// ============================================================
// 阴影
// ============================================================

class QShadow {
  const QShadow._();

  /// 卡片阴影（浅色）。深色下自动降为接近 0（见 [cardFor]）。
  static List<BoxShadow> card(bool isDark) {
    if (isDark) {
      // 深色模式不用阴影：黑色叠在深底上什么都没，改用边框
      return const <BoxShadow>[];
    }
    return const <BoxShadow>[
      BoxShadow(
        color: Color(0x0F000000), // 6% 黑
        blurRadius: 16,
        offset: Offset(0, 4),
      ),
    ];
  }

  /// 悬浮（按钮、浮动操作）。
  static List<BoxShadow> float(bool isDark) {
    if (isDark) return const <BoxShadow>[];
    return const <BoxShadow>[
      BoxShadow(
        color: Color(0x14000000), // 8% 黑
        blurRadius: 20,
        offset: Offset(0, 6),
      ),
    ];
  }
}

// ============================================================
// 圆角卡片
// ============================================================

/// 通用卡片：大圆角 + 描边 + 可选阴影。
class QCard extends StatelessWidget {
  const QCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(QSpace.lg),
    this.onTap,
    this.color,
    this.radius = QRadius.card,
    this.border = true,
    this.shadow = true,
    this.margin,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;
  final double radius;
  final bool border;
  final bool shadow;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: color ?? AColors.surface,
        borderRadius: BorderRadius.circular(radius),
        border: border
            ? Border.all(
                color: dark ? AColors.line : AColors.lineSoft,
                width: 1,
              )
            : null,
        boxShadow: shadow ? QShadow.card(dark) : null,
      ),
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(radius),
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(radius),
                child: Padding(padding: padding, child: child),
              ),
            ),
    );
  }
}

// ============================================================
// Q 弹按钮
// ============================================================

enum QButtonStyle { filled, tonal, outline, ghost }

/// Q 弹按钮：按下缩到 0.96 再弹回，圆角 16（或胶囊）。
class QButton extends StatefulWidget {
  const QButton({
    super.key,
    required this.label,
    this.onTap,
    this.icon,
    this.style = QButtonStyle.filled,
    this.pill = false,
    this.expand = false,
    this.danger = false,
    this.loading = false,
    this.enabled = true,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final QButtonStyle style;

  /// true = 全胶囊（高度一半圆角）。
  final bool pill;

  /// true = 撑满可用宽度。
  final bool expand;

  /// 危险操作：红底。
  final bool danger;
  final bool loading;
  final bool enabled;

  @override
  State<QButton> createState() => _QButtonState();
}

class _QButtonState extends State<QButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.enabled && !widget.loading && widget.onTap != null;

    late Color bg;
    late Color fg;
    BorderSide? border;
    final danger = widget.danger;

    switch (widget.style) {
      case QButtonStyle.filled:
        bg = danger ? AColors.danger : AColors.accent;
        fg = Colors.white;
        break;
      case QButtonStyle.tonal:
        bg = danger ? AColors.dangerSoft : AColors.accentSoft;
        fg = danger ? AColors.danger : AColors.accent;
        break;
      case QButtonStyle.outline:
        bg = Colors.transparent;
        fg = danger ? AColors.danger : AColors.inkSoft;
        border = BorderSide(
          color: danger ? AColors.danger : AColors.line,
          width: 1,
        );
        break;
      case QButtonStyle.ghost:
        bg = Colors.transparent;
        fg = danger ? AColors.danger : AColors.accent;
        break;
    }

    if (!on) {
      bg = bg == Colors.transparent ? Colors.transparent : bg.withValues(alpha: 0.4);
      fg = fg.withValues(alpha: 0.5);
    }

    final content = Row(
      mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.loading) ...[
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 1.8, color: fg),
          ),
          const SizedBox(width: QSpace.sm),
        ] else if (widget.icon != null) ...[
          Icon(widget.icon, size: 18, color: fg),
          const SizedBox(width: QSpace.sm),
        ],
        Text(
          widget.label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ],
    );

    return GestureDetector(
      onTapDown: on ? (_) => setState(() => _pressed = true) : null,
      onTapUp: on ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: on ? () => setState(() => _pressed = false) : null,
      onTap: on ? widget.onTap : null,
      child: AnimatedScale(
        // Q 弹核心：按下缩 4%，回弹用 easeOutBack 带一点过冲
        scale: _pressed ? 0.96 : 1.0,
        duration: QDur.press,
        curve: QCurves.press,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: QSpace.xl,
            vertical: QSpace.md,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(
              widget.pill ? QRadius.pill : QRadius.button,
            ),
            border: border == null ? null : Border.fromBorderSide(border),
          ),
          child: content,
        ),
      ),
    );
  }
}

// ============================================================
// 图标按钮
// ============================================================

/// 圆形图标按钮，带 Q 弹缩放。
class QIconButton extends StatefulWidget {
  const QIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.size = 40,
    this.iconSize = 20,
    this.color,
    this.background,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final Color? color;
  final Color? background;
  final String? tooltip;

  @override
  State<QIconButton> createState() => _QIconButtonState();
}

class _QIconButtonState extends State<QIconButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final btn = GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? 0.9 : 1.0,
        duration: QDur.press,
        curve: QCurves.press,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: widget.background ?? AColors.surfaceAlt,
            shape: BoxShape.circle,
          ),
          child: Icon(
            widget.icon,
            size: widget.iconSize,
            color: widget.color ?? AColors.inkSoft,
          ),
        ),
      ),
    );
    return widget.tooltip == null
        ? btn
        : Tooltip(message: widget.tooltip!, child: btn);
  }
}

// ============================================================
// 列表项 / 设置行
// ============================================================

/// 设置风格的行：左图标 + 标题 + 副标题 + 右侧尾部（开关/箭头/值）。
class QSettingRow extends StatelessWidget {
  const QSettingRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.trailing,
    this.onTap,
    this.showArrow = false,
    this.danger = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showArrow;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final fg = danger ? AColors.danger : AColors.ink;
    return Material(
      color: Colors.transparent,
      borderRadius: QRadius.buttonR,
      child: InkWell(
        onTap: onTap,
        borderRadius: QRadius.buttonR,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: QSpace.md,
            vertical: QSpace.md,
          ),
          child: Row(
            children: [
              if (icon != null) ...[
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: (iconColor ?? AColors.accent).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(QRadius.icon),
                  ),
                  child: Icon(
                    icon,
                    size: 18,
                    color: iconColor ?? AColors.accent,
                  ),
                ),
                const SizedBox(width: QSpace.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: fg,
                      ),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AColors.muted,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: QSpace.sm),
                trailing!,
              ],
              if (showArrow)
                Padding(
                  padding: const EdgeInsets.only(left: QSpace.xs),
                  child: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AColors.faint,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分组标题（列表上方的小字）。
class QSectionTitle extends StatelessWidget {
  const QSectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        QSpace.xs,
        QSpace.lg,
        QSpace.xs,
        QSpace.sm,
      ),
      child: Row(
        children: [
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AColors.muted,
              letterSpacing: 0.3,
            ),
          ),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

// ============================================================
// 空状态 / 加载
// ============================================================

class QEmpty extends StatelessWidget {
  const QEmpty({
    super.key,
    required this.text,
    this.icon = Icons.inbox_outlined,
    this.action,
  });

  final String text;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: AColors.surfaceAlt,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Icon(icon, size: 32, color: AColors.faint),
          ),
          const SizedBox(height: QSpace.lg),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: AColors.muted),
          ),
          if (action != null) ...[
            const SizedBox(height: QSpace.lg),
            action!,
          ],
        ],
      ),
    );
  }
}

// ============================================================
// 页面骨架：统一顶栏 + 可滚动内容
// ============================================================

/// 二级页面统一骨架：大标题顶栏 + 返回按钮 + 圆角内容区。
class QScaffold extends StatelessWidget {
  const QScaffold({
    super.key,
    required this.title,
    required this.child,
    this.onBack,
    this.actions = const [],
    this.subtitle,
    this.floatingAction,
    this.bottomBar,
  });

  final String title;
  final String? subtitle;
  final Widget child;
  final VoidCallback? onBack;
  final List<Widget> actions;
  final Widget? floatingAction;
  final Widget? bottomBar;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AColors.paper,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(context),
            Expanded(child: child),
            if (bottomBar != null) bottomBar!,
          ],
        ),
      ),
      floatingActionButton: floatingAction,
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        QSpace.sm,
        QSpace.sm,
        QSpace.sm,
        QSpace.xs,
      ),
      child: Row(
        children: [
          if (onBack != null)
            QIconButton(
              icon: Icons.arrow_back,
              onTap: onBack,
              background: Colors.transparent,
            ),
          const SizedBox(width: QSpace.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    color: AColors.ink,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: AColors.muted),
                  ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

// ============================================================
// 顶部 Tab 胶囊
// ============================================================

/// 药丸切换条：选中项滑过去，圆角 Q 弹。
class QSegmented extends StatelessWidget {
  const QSegmented({
    super.key,
    required this.items,
    required this.index,
    required this.onChanged,
  });

  final List<String> items;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(QRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++)
            GestureDetector(
              onTap: () => onChanged(i),
              child: AnimatedContainer(
                duration: QDur.expand,
                curve: QCurves.expand,
                padding: const EdgeInsets.symmetric(
                  horizontal: QSpace.lg,
                  vertical: QSpace.sm,
                ),
                decoration: BoxDecoration(
                  color: i == index ? AColors.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(QRadius.pill),
                  boxShadow: i == index ? QShadow.card(false) : null,
                ),
                child: Text(
                  items[i],
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: i == index ? FontWeight.w600 : FontWeight.w400,
                    color: i == index ? AColors.ink : AColors.muted,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// Q 弹对话框
// ============================================================

/// 圆角对话框：28 圆角 + 弹性入场。
class QDialog extends StatelessWidget {
  const QDialog({
    super.key,
    required this.title,
    this.message,
    this.content,
    this.confirmText = '确定',
    this.cancelText = '取消',
    this.onConfirm,
    this.onCancel,
    this.danger = false,
  });

  final String title;
  final String? message;
  final Widget? content;
  final String confirmText;
  final String cancelText;
  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(QRadius.sheet),
      ),
      child: Padding(
        padding: const EdgeInsets.all(QSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AColors.ink,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: QSpace.sm),
              Text(
                message!,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: AColors.muted,
                ),
              ),
            ],
            if (content != null) ...[
              const SizedBox(height: QSpace.lg),
              content!,
            ],
            const SizedBox(height: QSpace.xl),
            Row(
              children: [
                Expanded(
                  child: QButton(
                    label: cancelText,
                    style: QButtonStyle.outline,
                    expand: true,
                    onTap: onCancel ?? () => Navigator.of(context).pop(),
                  ),
                ),
                const SizedBox(width: QSpace.md),
                Expanded(
                  child: QButton(
                    label: confirmText,
                    style: QButtonStyle.filled,
                    danger: danger,
                    expand: true,
                    onTap: onConfirm ?? () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// 弹性入场包装
// ============================================================

/// 子项依次弹入。列表首屏用它，观感立刻「Q」起来。
class QStaggeredIn extends StatefulWidget {
  const QStaggeredIn({
    super.key,
    required this.child,
    this.index = 0,
    this.step = const Duration(milliseconds: 40),
  });

  final Widget child;
  final int index;
  final Duration step;

  @override
  State<QStaggeredIn> createState() => _QStaggeredInState();
}

class _QStaggeredInState extends State<QStaggeredIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: QDur.expand,
  );

  @override
  void initState() {
    super.initState();
    final delay = widget.step * math.min(widget.index, 12);
    Future<void>.delayed(delay, () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final t = QCurves.expand.transform(_c.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 12),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}