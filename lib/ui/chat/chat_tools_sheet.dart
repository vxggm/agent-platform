// 加号面板 —— 1:1 照 Operit2 preview.49 的 ChatAttachmentMenuPopup root 页结构，
// 但功能项换成我们自己的（主人明确：不要完全抄，功能要改成自己的）。
//
// 【真源】reference/Operit2-2.0.0-preview.49/.../input/common/ChatAttachmentMenuPopup.dart
//   _buildRootPage:467-591     三段结构：输入 / 上下文与能力 / 扩展
//   _sectionLabel:760-774      10.5sp w600 letterSpacing .35 alpha .72
//   _menuRow:776-924           28dp 圆角8 图标底 + 12.5sp 标题 + 10.5sp 副标题
//                              + 徽标(primary .14) + chevron，逐项错峰入场
//   _QuickInputTileStrip:927-953 / _QuickInputTileCard:955-1136
//                              三宫格卡片：圆角11 + 0.95 描边 + kinetic spring 520/28
//                              + pressScale 0.93 + 图标26 + 标签11.5sp
//
// 【我们的功能映射】
//   输入：文件 / 照片 / 拍照
//   上下文与能力：工作区文件(跳文件管理) / 任务规划 / 记忆
//   （终端控制入口 2026-12-09 移到顶栏快捷按钮，不再放这里）
//   扩展：搜索消息 / 显示时间戳 / 绑定工作区 / 清除聊天记录
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation;
import 'package:flutter/services.dart' show HapticFeedback;

import '../../theme/theme_store.dart';
import 'composer_popup.dart';

/// 面板动作集合。
class ChatToolsActions {
  const ChatToolsActions({
    this.onPickImages,
    this.onPickFiles,
    this.onTakePhoto,
    this.onOpenPlan,
    this.onOpenMemory,
    this.onOpenCharacterCards,
    this.onOpenBuildProfiles,
    this.onOpenToolManager,
    this.onBindWorkspace,
    this.workspaceLabel,
    this.onClearChat,
    this.onSearchMessages,
    this.onOpenFilesPage,
    this.onOpenSharedBrowser,
    this.onOpenPptEditor,
    this.showTimestamp,
    this.onShowTimestampChanged,
  });

  final VoidCallback? onPickImages;
  final VoidCallback? onPickFiles;
  final VoidCallback? onTakePhoto;
  final VoidCallback? onOpenPlan;
  final VoidCallback? onOpenMemory;
  final VoidCallback? onOpenCharacterCards;
  final VoidCallback? onOpenBuildProfiles;
  final VoidCallback? onOpenToolManager;
  final VoidCallback? onBindWorkspace;
  final String? workspaceLabel;
  final VoidCallback? onSearchMessages;
  final VoidCallback? onOpenFilesPage;
  final VoidCallback? onOpenSharedBrowser;

  /// 【2026-12-31】PPT 编辑入口（加号 → PPT 编辑）。
  final VoidCallback? onOpenPptEditor;
  final bool? showTimestamp;
  final ValueChanged<bool>? onShowTimestampChanged;
  final VoidCallback? onClearChat;
}

/// 打开加号面板。
Future<void> showChatToolsSheet(
  BuildContext context, {
  required ChatToolsActions actions,
  List<(String, String)> plan = const [],
  Rect? anchor,
  ValueNotifier<bool>? dismissOut,
}) {
  if (anchor != null) {
    return showAnchoredPopup<void>(
      context: context,
      anchorRect: anchor,
      dismissOut: dismissOut,
      // 【真源 AgentChatInputSection.dart:418-424 _showAttachmentPopup】
      //   alignEnd:true → Alignment.bottomRight（从加号按钮右边缘长出），maxWidth:256。
      //   主人实测「窗口那么大 + 弹开动画搞反了」——旧值 320/460 + bottomLeft 全是错的。
      //   注意：256 是加号面板；模型选择器才是 300×420 / bottomLeft。
      alignment: Alignment.bottomRight,
      maxWidth: 256,
      maxHeight: 420,
      builder: (ctx, anim, dismiss) => _ToolsSheet(
        actions: actions,
        plan: plan,
        dismiss: dismiss,
        transition: anim,
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _ToolsSheet(
      actions: actions,
      plan: plan,
    ),
  );
}

class _ToolsSheet extends StatefulWidget {
  const _ToolsSheet({
    required this.actions,
    required this.plan,
    this.dismiss,
    this.transition,
  });

  final ChatToolsActions actions;
  final List<(String, String)> plan;
  final ValueNotifier<bool>? dismiss;
  final Animation<double>? transition;

  @override
  State<_ToolsSheet> createState() => _ToolsSheetState();
}

class _ToolsSheetState extends State<_ToolsSheet>
    with SingleTickerProviderStateMixin {
  /// 底部 sheet 模式自己造一个入场动画（锚定模式用外部传的）。
  late final AnimationController _selfEntry = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..forward();

  Animation<double> get _anim => widget.transition ?? _selfEntry;

  void _close() {
    final d = widget.dismiss;
    if (d != null) {
      d.value = true;
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _selfEntry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isSheet = widget.dismiss == null;
    final body = _buildRoot();

    if (!isSheet) {
      // 锚定浮层：PopupSurface 已由 showAnchoredPopup 包好。
      return body;
    }
    // 底部 sheet：自带圆角容器 + 弹簧入场。
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        final t = _anim.value.clamp(0.0, 1.08);
        final s = (0.90 + 0.10 * t).clamp(0.2, 1.06);
        return Opacity(
          opacity: (t / 0.22).clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 10.0 * (1.0 - t)),
            child: Transform.scale(
              scale: s,
              alignment: Alignment.bottomCenter,
              child: child,
            ),
          ),
        );
      },
      child: Padding(
        padding: EdgeInsets.only(
          left: 10,
          right: 10,
          bottom: MediaQuery.of(context).padding.bottom + 10,
        ),
        child: Material(
          color: AColors.surface,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 460),
            child: body,
          ),
        ),
      ),
    );
  }

  // ---------------- root 页（照真源 _buildRootPage:467-591）----------------

  Widget _buildRoot() {
    final a = widget.actions;
    final quick = <_QuickInputOption>[
      if (a.onPickFiles != null)
        _QuickInputOption(_QuickKind.file, '文件', a.onPickFiles!),
      if (a.onPickImages != null)
        _QuickInputOption(_QuickKind.photo, '照片', a.onPickImages!),
      if (a.onTakePhoto != null)
        _QuickInputOption(_QuickKind.camera, '拍照', a.onTakePhoto!),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (quick.isNotEmpty) ...[
            _sectionLabel('输入'),
            const SizedBox(height: 5),
            _QuickInputTileStrip(
              options: quick,
              transition: _anim,
              onAny: _close,
            ),
            const SizedBox(height: 8),
          ],
          _sectionLabel('上下文与能力'),
          const SizedBox(height: 3),
          _menuRow(
            index: 1,
            icon: Icons.folder_open_outlined,
            title: '工作区文件',
            subtitle: a.workspaceLabel ?? '浏览当前会话的 AI 工作区',
            trailingChevron: a.onOpenFilesPage != null,
            action: a.onOpenFilesPage,
          ),
          _menuRow(
            index: 2,
            icon: Icons.checklist_outlined,
            title: '任务规划',
            subtitle: widget.plan.isEmpty
                ? 'AI 多步任务时会自动创建'
                : '${widget.plan.length} 项进行中',
            // 【2026-12-09】去掉 accent，图标与其它菜单行统一 muted 色。
            action: a.onOpenPlan,
          ),
          // 【2026-12-09】终端控制入口已移到顶栏快捷按钮，加号面板不再重复。
          _menuRow(
            index: 3,
            icon: Icons.public,
            title: 'AI 浏览中',
            subtitle: '查看 AI 自动化正在渲染的页面 · 与 AI 共享同一画面',
            trailingChevron: a.onOpenSharedBrowser != null,
            action: a.onOpenSharedBrowser,
          ),
          _menuRow(
            index: 4,
            icon: Icons.psychology_outlined,
            title: '记忆',
            subtitle: '查看与管理 AI 的长期记忆',
            trailingChevron: a.onOpenMemory != null,
            action: a.onOpenMemory,
          ),
          _menuRow(
            index: 6,
            icon: Icons.badge_outlined,
            title: '角色卡',
            subtitle: '给人设套一层固定身份 · 选中即生效',
            trailingChevron: a.onOpenCharacterCards != null,
            action: a.onOpenCharacterCards,
          ),
          _menuRow(
            index: 7,
            icon: Icons.build_outlined,
            title: '编译方案',
            subtitle: '管理 IDE 编译脚本 · 选中即生效',
            trailingChevron: a.onOpenBuildProfiles != null,
            action: a.onOpenBuildProfiles,
          ),
          _menuRow(
            index: 9,
            icon: Icons.construction_outlined,
            title: '工具管理',
            subtitle: '管理 AI 可调用的工具 · 逐个开关',
            trailingChevron: a.onOpenToolManager != null,
            action: a.onOpenToolManager,
          ),
          // ---- 扩展段（真源 :552-585 有 Divider + 段标题）----
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
            child: Divider(height: 1, color: AColors.line.withValues(alpha: 0.45)),
          ),
          _sectionLabel('扩展'),
          const SizedBox(height: 2),
          // 【2027-01-01】PPT 编辑：按主人要求挪进「扩展」段（不在上下文与能力段）。
          _menuRow(
            index: 4,
            icon: Icons.slideshow,
            title: 'PPT 编辑',
            subtitle: '演示文稿：画布 / 动画 / 素材 / 工作区 PPT',
            trailingChevron: a.onOpenPptEditor != null,
            action: a.onOpenPptEditor,
          ),
          _menuRow(
            index: 5,
            icon: Icons.search,
            title: '搜索消息',
            subtitle: '按关键词查找历史消息并跳转',
            action: a.onSearchMessages,
          ),
          if (a.showTimestamp != null)
            _menuRow(
              index: 6,
              icon: Icons.schedule,
              title: '显示消息时间戳',
              subtitle: a.showTimestamp! ? '已开启' : '已关闭',
              action: () =>
                  a.onShowTimestampChanged?.call(!a.showTimestamp!),
            ),
          _menuRow(
            index: 7,
            icon: Icons.folder_special_outlined,
            title: '绑定工作区',
            subtitle: a.workspaceLabel ?? '点此选择自定义工作目录',
            action: a.onBindWorkspace,
          ),
          _menuRow(
            index: 8,
            icon: Icons.delete_outline,
            title: '清除聊天记录',
            subtitle: '删除本会话全部消息',
            danger: true,
            action: a.onClearChat,
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.35,
            color: AColors.muted.withValues(alpha: 0.72),
          ),
        ),
      );

  /// 照真源 _menuRow:776-924 的尺寸/颜色/错峰入场。
  Widget _menuRow({
    required int index,
    required IconData icon,
    required String title,
    required VoidCallback? action,
    String? subtitle,
    String? badgeText,
    bool accent = false,
    bool trailingChevron = false,
    bool danger = false,
  }) {
    final enabled = action != null;
    final textColor = danger
        ? AColors.danger
        : (enabled ? AColors.ink : AColors.muted.withValues(alpha: 0.5));
    final iconColor = !enabled
        ? AColors.muted.withValues(alpha: 0.5)
        : danger
            ? AColors.danger
            : accent
                ? AColors.accent
                : AColors.muted;
    final badgeBg = !enabled
        ? AColors.surfaceAlt.withValues(alpha: 0.35)
        : accent
            ? AColors.accent.withValues(alpha: 0.14)
            : AColors.surfaceAlt;

    Widget row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: _TactilePress(
        pressScale: 0.968,
        enabled: enabled,
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: action == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  action();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: Icon(icon, size: 15, color: iconColor),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: textColor,
                        ),
                      ),
                      if (subtitle != null && subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: AColors.muted.withValues(alpha: 0.78),
                          ),
                        ),
                    ],
                  ),
                ),
                if (badgeText != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: AColors.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      badgeText,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: AColors.accent,
                      ),
                    ),
                  ),
                ],
                if (trailingChevron) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: AColors.muted.withValues(alpha: 0.65),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    // 真源 :906-923 逐项错峰：start=0.06+index*0.035，end=start+0.50。
    final start = (0.06 + index * 0.035).clamp(0.0, 0.45);
    final end = (start + 0.50).clamp(0.1, 1.0);
    return AnimatedBuilder(
      animation: _anim,
      child: row,
      builder: (context, child) {
        final localT = Curves.easeOutCubic.transform(
          ((_anim.value - start) / (end - start)).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: localT,
          child: Transform.translate(
            offset: Offset(0, (1.0 - localT) * 7.0),
            child: child,
          ),
        );
      },
    );
  }
}

// ---------------- 三宫格快捷输入（照真源 _QuickInputTileStrip）----------------

enum _QuickKind { file, photo, camera }

class _QuickInputOption {
  const _QuickInputOption(this.kind, this.label, this.onTap);
  final _QuickKind kind;
  final String label;
  final VoidCallback onTap;
}

class _QuickInputTileStrip extends StatelessWidget {
  const _QuickInputTileStrip({
    required this.options,
    required this.transition,
    required this.onAny,
  });

  final List<_QuickInputOption> options;
  final Animation<double> transition;
  final VoidCallback onAny;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: _QuickInputTileCard(
              index: i,
              option: options[i],
              transition: transition,
              onTap: () {
                HapticFeedback.selectionClick();
                onAny();
                options[i].onTap();
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _QuickInputTileCard extends StatefulWidget {
  const _QuickInputTileCard({
    required this.index,
    required this.option,
    required this.transition,
    required this.onTap,
  });

  final int index;
  final _QuickInputOption option;
  final Animation<double> transition;
  final VoidCallback onTap;

  @override
  State<_QuickInputTileCard> createState() => _QuickInputTileCardState();
}

class _QuickInputTileCardState extends State<_QuickInputTileCard>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _kineticSpring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 28.0,
  );

  late final AnimationController _kinetic =
      AnimationController.unbounded(vsync: this, value: 0.0);
  bool _hovered = false;
  bool _pressed = false;

  void _sync() {
    final target = (_hovered || _pressed) ? 1.0 : 0.0;
    _kinetic.animateWith(
      SpringSimulation(_kineticSpring, _kinetic.value, target, _kinetic.velocity),
    );
  }

  @override
  void dispose() {
    _kinetic.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final baseBg = AColors.surfaceAlt.withValues(alpha: 0.70);
    final hoverBg = Color.alphaBlend(
      AColors.accent.withValues(alpha: 0.06),
      baseBg,
    );
    final baseBorder = AColors.line.withValues(alpha: 0.48);
    final hoverBorder = AColors.accent.withValues(alpha: 0.46);

    Widget card = MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _sync();
      },
      onExit: (_) {
        _hovered = false;
        _sync();
      },
      child: Listener(
        onPointerDown: (_) {
          _pressed = true;
          _sync();
        },
        onPointerUp: (_) {
          _pressed = false;
          _sync();
        },
        onPointerCancel: (_) {
          _pressed = false;
          _sync();
        },
        child: _TactilePress(
          pressScale: 0.93,
          child: AnimatedBuilder(
            animation: _kinetic,
            builder: (context, _) {
              final t = _kinetic.value.clamp(0.0, 1.0);
              return Material(
                color: Color.lerp(baseBg, hoverBg, t),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                  side: BorderSide(
                    color: Color.lerp(baseBorder, hoverBorder, t)!,
                    width: 0.95,
                  ),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(11),
                  onTap: widget.onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8.5,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 【1:1 照源码】_KineticInputIconPainter：26dp 手绘
                        // 文件折角 / 照片叠卡+山+太阳 / 相机取景框+镜头
                        SizedBox(
                          width: 26,
                          height: 26,
                          child: CustomPaint(
                            painter: _KineticInputIconPainter(
                              kind: widget.option.kind,
                              progress: _kinetic.value,
                              foreground: AColors.ink,
                              accent: AColors.accent,
                              secondaryAccent: AColors.violet,
                              cardSurface: AColors.surface,
                            ),
                          ),
                        ),
                        const SizedBox(height: 3.5),
                        Text(
                          widget.option.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: AColors.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    // 真源 :1116-1133 错峰：start=0.04+index*0.045，end=start+0.52。
    final start = (0.04 + widget.index * 0.045).clamp(0.0, 0.4);
    final end = (start + 0.52).clamp(0.1, 1.0);
    return AnimatedBuilder(
      animation: widget.transition,
      child: card,
      builder: (context, child) {
        final localT = Curves.easeOutCubic.transform(
          ((widget.transition.value - start) / (end - start)).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: localT,
          child: Transform.translate(
            offset: Offset(0, (1.0 - localT) * 7.0),
            child: Transform.scale(scale: 0.94 + localT * 0.06, child: child),
          ),
        );
      },
    );
  }
}

/// 1:1 移植源码 _KineticInputIconPainter:1138-1394。
/// 三个图标都是手绘 Canvas：文件（折角纸+倾斜背页）、
/// 照片（叠卡+地平线+太阳）、相机（取景框+镜头+闪光点）。
/// 按下/悬停时 progress 0→1，各部件按源码的位移/旋转/缩放做微动。
class _KineticInputIconPainter extends CustomPainter {
  const _KineticInputIconPainter({
    required this.kind,
    required this.progress,
    required this.foreground,
    required this.accent,
    required this.secondaryAccent,
    required this.cardSurface,
  });

  final _QuickKind kind;
  final double progress;
  final Color foreground;
  final Color accent;
  final Color secondaryAccent;
  final Color cardSurface;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 28.0;
    final sy = size.height / 28.0;
    canvas.save();
    canvas.scale(sx, sy);
    switch (kind) {
      case _QuickKind.file:
        _paintFile(canvas);
      case _QuickKind.photo:
        _paintPhoto(canvas);
      case _QuickKind.camera:
        _paintCamera(canvas);
    }
    canvas.restore();
  }

  void _paintFile(Canvas canvas) {
    final t = progress;
    final clamped = t.clamp(0.0, 1.0);

    // 倾斜的背页
    canvas.save();
    canvas.translate(11.5 - 1.4 * t, 14.5 + 0.9 * t);
    canvas.rotate(-0.122 - 0.065 * t);
    canvas.translate(-11.5, -14.5);
    final backRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(5.0, 6.0, 13.0, 17.0),
      const Radius.circular(2.5),
    );
    canvas.drawRRect(
      backRect,
      Paint()..color = accent.withValues(alpha: 0.16 + 0.08 * clamped),
    );
    canvas.drawRRect(
      backRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = accent.withValues(alpha: 0.45 + 0.22 * clamped),
    );
    canvas.restore();

    // 前页折角文档（悬停抬起）
    canvas.save();
    canvas.translate(14.0 + 1.6 * t, 14.2 - 1.6 * t);
    canvas.rotate(0.052 * t);
    canvas.translate(-14.0, -14.2);

    final docPath = Path()
      ..moveTo(9.0, 5.5)
      ..lineTo(16.5, 5.5)
      ..lineTo(21.0, 10.0)
      ..lineTo(21.0, 21.0)
      ..arcToPoint(const Offset(19.0, 23.0), radius: const Radius.circular(2.0))
      ..lineTo(9.0, 23.0)
      ..arcToPoint(const Offset(7.0, 21.0), radius: const Radius.circular(2.0))
      ..lineTo(7.0, 7.5)
      ..arcToPoint(const Offset(9.0, 5.5), radius: const Radius.circular(2.0))
      ..close();

    canvas.drawPath(docPath, Paint()..color = cardSurface);
    canvas.drawPath(
      docPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.45
        ..strokeJoin = StrokeJoin.round
        ..color = foreground,
    );

    final foldPath = Path()
      ..moveTo(16.5, 5.5)
      ..lineTo(16.5, 10.0)
      ..lineTo(21.0, 10.0);
    canvas.drawPath(
      foldPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = foreground,
    );

    final linePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..color = accent;
    canvas.drawLine(const Offset(10.5, 14.0), const Offset(17.5, 14.0), linePaint);
    canvas.drawLine(const Offset(10.5, 17.5), const Offset(15.0, 17.5), linePaint);
    canvas.restore();
  }

  void _paintPhoto(Canvas canvas) {
    final t = progress;
    final clamped = t.clamp(0.0, 1.0);

    // 叠放的后卡片（悬停扇形展开）
    canvas.save();
    canvas.translate(12.5 - 2.2 * t, 14.0 - 0.8 * t);
    canvas.rotate(-0.157 - 0.095 * t);
    canvas.translate(-12.5, -14.0);
    final backCard = RRect.fromRectAndRadius(
      const Rect.fromLTWH(4.5, 6.5, 16.0, 15.0),
      const Radius.circular(3.0),
    );
    canvas.drawRRect(
      backCard,
      Paint()..color = secondaryAccent.withValues(alpha: 0.22 + 0.12 * clamped),
    );
    canvas.drawRRect(
      backCard,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = accent.withValues(alpha: 0.50 + 0.22 * clamped),
    );
    canvas.restore();

    // 前卡片 + 地平线 + 太阳
    canvas.save();
    canvas.translate(15.0 + 0.9 * t, 14.0 - 0.9 * t);
    canvas.rotate(0.035 * t);
    canvas.translate(-15.0, -14.0);

    final frontCard = RRect.fromRectAndRadius(
      const Rect.fromLTWH(7.0, 6.5, 16.0, 15.0),
      const Radius.circular(3.0),
    );
    canvas.drawRRect(frontCard, Paint()..color = cardSurface);
    canvas.drawRRect(
      frontCard,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.45
        ..color = foreground,
    );

    canvas.drawCircle(
      const Offset(19.0, 11.0),
      1.45 + 0.15 * clamped,
      Paint()..color = accent,
    );

    final mountainPath = Path()
      ..moveTo(8.8, 18.5)
      ..lineTo(12.8, 14.0)
      ..lineTo(15.6, 16.8)
      ..lineTo(17.8, 14.8)
      ..lineTo(21.2, 18.5);
    canvas.drawPath(
      mountainPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = foreground,
    );
    canvas.restore();
  }

  void _paintCamera(Canvas canvas) {
    final t = progress;
    final clamped = t.clamp(0.0, 1.0);

    // 取景框四角（按下轻微收缩，像对焦锁定）
    canvas.save();
    canvas.translate(14.0, 14.0);
    canvas.scale((1.0 - 0.13 * t).clamp(0.82, 1.05));
    canvas.translate(-14.0, -14.0);
    final bracketPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..color = foreground;
    final brackets = Path()
      ..moveTo(5.5, 9.5)
      ..lineTo(5.5, 7.5)
      ..arcToPoint(const Offset(7.5, 5.5), radius: const Radius.circular(2.0))
      ..lineTo(9.5, 5.5)
      ..moveTo(18.5, 5.5)
      ..lineTo(20.5, 5.5)
      ..arcToPoint(const Offset(22.5, 7.5), radius: const Radius.circular(2.0))
      ..lineTo(22.5, 9.5)
      ..moveTo(22.5, 18.5)
      ..lineTo(22.5, 20.5)
      ..arcToPoint(const Offset(20.5, 22.5), radius: const Radius.circular(2.0))
      ..lineTo(18.5, 22.5)
      ..moveTo(9.5, 22.5)
      ..lineTo(7.5, 22.5)
      ..arcToPoint(const Offset(5.5, 20.5), radius: const Radius.circular(2.0))
      ..lineTo(5.5, 18.5);
    canvas.drawPath(brackets, bracketPaint);
    canvas.restore();

    // 中央快门镜头环
    canvas.save();
    canvas.translate(14.0, 14.0);
    canvas.scale((1.0 + 0.09 * t).clamp(0.95, 1.16));
    canvas.translate(-14.0, -14.0);
    canvas.drawCircle(
      const Offset(14.0, 14.0),
      4.8,
      Paint()..color = accent.withValues(alpha: 0.16 + 0.10 * clamped),
    );
    canvas.drawCircle(
      const Offset(14.0, 14.0),
      4.8,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.45
        ..color = foreground,
    );
    canvas.drawCircle(
      const Offset(14.0, 14.0),
      2.05,
      Paint()..color = accent,
    );
    canvas.restore();

    // 右上闪光/对焦指示点
    canvas.drawCircle(
      const Offset(19.5, 9.0),
      1.15 + 0.35 * clamped,
      Paint()..color = accent.withValues(alpha: 0.68 + 0.32 * clamped),
    );
  }

  @override
  bool shouldRepaint(covariant _KineticInputIconPainter oldDelegate) =>
      oldDelegate.kind != kind ||
      oldDelegate.progress != progress ||
      oldDelegate.foreground != foreground ||
      oldDelegate.accent != accent ||
      oldDelegate.secondaryAccent != secondaryAccent ||
      oldDelegate.cardSurface != cardSurface;
}

/// 按压缩放（真源 ThemeComposerTactilePress 等价物）。
class _TactilePress extends StatefulWidget {
  const _TactilePress({
    required this.child,
    this.pressScale = 0.96,
    this.enabled = true,
  });

  final Widget child;
  final double pressScale;
  final bool enabled;

  @override
  State<_TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<_TactilePress>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _release = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 20.0,
  );
  late final AnimationController _c =
      AnimationController.unbounded(vsync: this, value: 1.0);
  bool _pressed = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _set(bool v) {
    if (!widget.enabled || _pressed == v) return;
    _pressed = v;
    if (v) {
      _c.animateTo(widget.pressScale,
          duration: const Duration(milliseconds: 75), curve: Curves.easeOutQuad);
    } else {
      _c.animateWith(
        SpringSimulation(_release, _c.value, 1.0, 1.4),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: widget.enabled ? (_) => _set(true) : null,
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedBuilder(
        animation: _c,
        child: widget.child,
        builder: (context, child) =>
            Transform.scale(scale: _c.value, child: child),
      ),
    );
  }
}