// 对话输入区，平移自 Android 侧 ui/AgentComposer.kt
// （源头 RikkaHub 3.1.1 ui/components/ai/ChatInput.kt）。
//
// 【2026-12-07 深度对齐 Operit2 preview.49】
//   真源 operit_ui/lib/src/render/composer_chrome.dart:568-898：
//     · ThemeAgentComposerBody：左模型胶囊 + settings + attachment + action
//     · ThemeComposerTextEditor：AnimatedSize 340/300 easeInOutCubicEmphasized
//       contentPadding fromLTRB(16,10,48,8)，展开图标 fullscreen/fullscreen_exit
//     · ThemeComposerIconTarget：spring 520/20，按压 0.88，targetSize 36，
//       active 态底色/描边/阴影
//     · ThemeComposerModelSelector：logo + 模型名 + 思考 badge + 旋转箭头，
//       按压 0.92，spring 520/20
//
// 【必须保持的视觉骨架】
//   1. 底部渐变遮罩（键盘弹出跟着上移）。
//   2. 外容器圆角 24dp + 1dp Line(alpha .5) 描边。
//   3. 容器内 Column padding(h=8, v=4)。
//   4. 输入框就地展开（minLines 1↔10 / maxLines 6↔16，真源 :652-653）。
//   5. 底部工具条：模型胶囊 / settings / 附件 / 定位 / 发送。
//   6. 发送按钮三态（busy/empty/ready），30dp 正圆。
//   7. 长按发送按钮 = 「发送但不请求回答」。
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/services.dart' show HapticFeedback;

import '../../theme/theme_store.dart';
import '../auto_model_logo.dart';

/// 附件项（对应 Kotlin ChatAttachment.Item 的最小字段集）。
class ComposerAttachment {
  const ComposerAttachment({
    required this.id,
    required this.label,
    this.isImage = false,
    this.thumb,
  });

  final String id;
  final String label;
  final bool isImage;
  final ImageProvider? thumb;
}

class AgentComposer extends StatefulWidget {
  const AgentComposer({
    super.key,
    required this.controller,
    required this.modelName,
    required this.reasoningLabel,
    required this.busy,
    required this.onSend,
    required this.onStop,
    required this.onAttach,
    required this.onPickModel,
    required this.onPickReasoning,
    this.onAttachWithAnchor,
    this.onPickModelWithAnchor,
    this.onOpenTerminal,
    this.onOpenIde,
    this.attachments = const [],
    this.onRemoveAttachment,
    this.onOpenLocator,
    this.onSendWithoutAnswer,
    this.floatingMode = false,
    this.clearFocusSignal = 0,
    this.hintText = '输入消息…',
    this.attachActive = false,
  });

  final TextEditingController controller;
  final String modelName;
  final String reasoningLabel;
  final bool busy;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onAttach;
  final VoidCallback onPickModel;
  final VoidCallback onPickReasoning;

  /// 【2026-12-07】带锚点矩形的新回调（供锚定弹窗定位）。
  /// 优先用这两个；未传时回退到上面的 VoidCallback。
  final void Function(Rect anchor)? onAttachWithAnchor;
  final void Function(Rect anchor)? onPickModelWithAnchor;

  /// 【2026-12-06 主人定案】加号旁的终端图标：点击直接切终端页。
  final VoidCallback? onOpenTerminal;
  /// 【2026-12-26】底栏 </> 按钮（顺序 </> → + → ↑），一键打开当前对话工作区的 IDE。
  final VoidCallback? onOpenIde;
  final List<ComposerAttachment> attachments;
  final void Function(int index)? onRemoveAttachment;
  final VoidCallback? onOpenLocator;
  final VoidCallback? onSendWithoutAnswer;

  /// 小窗模式：不处理键盘内边距与导航栏内边距。
  final bool floatingMode;

  /// 自增信号：变化时清焦点并收键盘（对应 Kotlin clearFocusSignal）。
  final int clearFocusSignal;

  final String hintText;

  /// 【2026-12-09】加号面板展开态：图标倾斜 45°（关闭时转回）。
  final bool attachActive;

  @override
  State<AgentComposer> createState() => _AgentComposerState();
}

class _AgentComposerState extends State<AgentComposer> with WidgetsBindingObserver {
  final _focusNode = FocusNode();
  final _modelPillKey = GlobalKey();
  final _attachKey = GlobalKey();
  bool _focused = false;

  /// 供外部（消息列表点击）调用：取消输入焦点、收起键盘。
  void unfocusInput() {
    if (_focusNode.hasFocus) _focusNode.unfocus();
    FocusScope.of(context).unfocus();
  }

  /// 【2026-12-18】进后台自动取消焦点：
  ///   打开 apk 时输入框还留着光标 → 系统立刻拉起输入法。
  ///   监听 lifecycle，paused/hidden/inactive（切后台、锁屏、切 app）时
  ///   unfocus，回到前台就不会自动弹键盘。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      unfocusInput();
    }
  }

  Rect _anchorOf(GlobalKey key) {
    final ro = key.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.hasSize) return ro.localToGlobal(Offset.zero) & ro.size;
    return Rect.fromLTWH(0, MediaQuery.of(context).size.height - 60, 1, 1);
  }

  void _handlePickModel() {
    final cb = widget.onPickModelWithAnchor;
    if (cb != null) {
      cb(_anchorOf(_modelPillKey));
    } else {
      widget.onPickModel();
    }
  }

  void _handleAttach() {
    final cb = widget.onAttachWithAnchor;
    if (cb != null) {
      cb(_anchorOf(_attachKey));
    } else {
      widget.onAttach();
    }
  }

  /// 二代 49 版就地展开：minLines 1→10 / maxLines 6→16（真源 :652-653）。
  bool _inputExpanded = false;

  void _toggleInputExpansion() {
    setState(() => _inputExpanded = !_inputExpanded);
    _focusNode.requestFocus(); // 真源 145 行：展开后保持焦点
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focusNode.addListener(() {
      if (_focused != _focusNode.hasFocus) {
        setState(() => _focused = _focusNode.hasFocus);
      }
    });
  }

  @override
  void didUpdateWidget(covariant AgentComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clearFocusSignal != widget.clearFocusSignal) {
      _focusNode.unfocus();
      FocusScope.of(context).unfocus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.dispose();
    super.dispose();
  }

  bool get _empty => widget.controller.text.trim().isEmpty;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        return Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [AColors.paper.withValues(alpha: 0), AColors.paper],
                ),
              ),
              child: SafeArea(
                top: false,
                bottom: !widget.floatingMode,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, right: 8, bottom: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.attachments.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _AttachmentChipRow(
                            attachments: widget.attachments,
                            onRemove: widget.onRemoveAttachment,
                          ),
                        ),
                      _containerBox(),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 外层容器：圆角 24dp + 1dp Line(alpha .5) 描边 + Surface 底色。
  Widget _containerBox() {
    return Container(
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: AColors.line.withValues(alpha: 0.5),
          width: 1,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _inputRow(),
          // 真源 ThemeAgentComposerBody:590 SizedBox(height: 8)
          const SizedBox(height: 8),
          _toolRow(),
        ],
      ),
    );
  }

  /// 输入行：真源 ThemeComposerTextEditor（AnimatedSize + 右上 fullscreen）。
  Widget _inputRow() {
    // 真源 composer_chrome.dart:652-653 —— maxLines 未展开是 6（文档写 5，
    // 以真源码为准），展开 16；minLines 1↔10。
    final minLines = _inputExpanded ? 10 : 1;
    final maxLines = _inputExpanded ? 16 : 6;
    final field = TextField(
      key: const ValueKey<String>('chat.input'),
      controller: widget.controller,
      focusNode: _focusNode,
      minLines: minLines,
      maxLines: maxLines,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      textCapitalization: TextCapitalization.sentences,
      cursorColor: AColors.accent,
      style: TextStyle(fontSize: 15, height: 20 / 14, color: AColors.ink),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        // 真源 :669-674 fromLTRB(origin.dx=16, origin.dy=10, 48, 8)
        contentPadding: const EdgeInsets.fromLTRB(16, 10, 48, 8),
        hintText: widget.hintText,
        hintStyle: TextStyle(fontSize: 15, color: AColors.faint),
      ),
    );
    // 真源 :641-645 AnimatedSize 340/300 easeInOutCubicEmphasized
    return AnimatedSize(
      duration: const Duration(milliseconds: 340),
      reverseDuration: const Duration(milliseconds: 300),
      curve: Curves.easeInOutCubicEmphasized,
      alignment: Alignment.bottomCenter,
      child: Stack(
        children: [
          field,
          // 真源 :678-687 PositionedDirectional(top:0, end:4)
          if (!widget.floatingMode)
            PositionedDirectional(
              top: 0,
              end: 4,
              child: _IconTarget(
                icon: _inputExpanded
                    ? Icons.fullscreen_exit
                    : Icons.fullscreen,
                onTap: _toggleInputExpansion,
                tooltip: _inputExpanded ? '收起输入框' : '展开输入框',
              ),
            ),
        ],
      ),
    );
  }

  /// 底部工具条：真源 ThemeAgentComposerBody:591-603
  /// [Expanded(Align(left, 模型胶囊)), 6, settings, 8, attachment, 6, action]
  /// 定位按钮（二代没有）保留在最右，作为第四个工具。
  Widget _toolRow() {
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: _ModelSelectorPill(
              key: _modelPillKey,
              name: widget.modelName,
              reasoning: widget.reasoningLabel,
              onTap: _handlePickModel,
            ),
          ),
        ),
        const SizedBox(width: 8),
        // 主人 2026-12-26 定案顺序：底栏 </> → + → ↑
        if (!widget.floatingMode && widget.onOpenIde != null) ...[
          _IconTarget(
            icon: Icons.code_rounded,
            tooltip: '打开代码编辑器（IDE）',
            onTap: widget.onOpenIde!,
          ),
          const SizedBox(width: 6),
        ],
        _IconTarget(
          key: _attachKey,
          icon: Icons.add,
          tooltip: '添加附件',
          onTap: _handleAttach,
          active: widget.attachActive,
          activeTurns: 0.125, // 45°
        ),
        if (!widget.floatingMode && widget.onOpenLocator != null) ...[
          const SizedBox(width: 6),
          _IconTarget(
            icon: Icons.search,
            tooltip: '跳转到消息',
            onTap: widget.onOpenLocator!,
          ),
        ],
        const SizedBox(width: 6),
        _SendButton(
          busy: widget.busy,
          empty: _empty,
          onTap: () => widget.busy ? widget.onStop() : widget.onSend(),
          onLongPress: widget.busy
              ? null
              : (widget.onSendWithoutAnswer ?? widget.onSend),
        ),
      ],
    );
  }
}

/// 附件芯片行。
class _AttachmentChipRow extends StatelessWidget {
  const _AttachmentChipRow({required this.attachments, this.onRemove});

  final List<ComposerAttachment> attachments;
  final void Function(int index)? onRemove;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < attachments.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: InputChip(
                avatar: attachments[i].isImage
                    ? const Icon(Icons.image_outlined, size: 16)
                    : const Icon(Icons.insert_drive_file_outlined, size: 16),
                label: Text(
                  attachments[i].label,
                  style: const TextStyle(fontSize: 12),
                ),
                onDeleted: onRemove == null ? null : () => onRemove!(i),
                deleteIcon: const Icon(Icons.close, size: 14),
                backgroundColor: AColors.accentGhost,
                side: BorderSide.none,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 通用 spring 微交互图标按钮 —— 1:1 照真源 ThemeComposerIconTarget
/// （composer_chrome.dart:695-898）：spring 520/20，按压 0.88，36dp 热区，
/// active 态 primary 底 + 描边 + 阴影。
class _IconTarget extends StatefulWidget {
  const _IconTarget({
    super.key,
    required this.icon,
    required this.onTap,
    required this.tooltip,
    this.color,
    this.active = false,
    this.activeTurns = 0.0,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String tooltip;
  final Color? color;
  final bool active;
  final double activeTurns;

  @override
  State<_IconTarget> createState() => _IconTargetState();
}

class _IconTargetState extends State<_IconTarget>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _spring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 20.0,
  );

  late final AnimationController _scale;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _scale = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void didUpdateWidget(covariant _IconTarget old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active && !_pressed) {
      _scale.animateWith(
        SpringSimulation(
          _spring,
          _scale.value,
          1.0,
          widget.active ? 1.8 : -1.4,
          tolerance: const Tolerance(distance: 0.001, velocity: 0.01),
        ),
      );
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  void _down() {
    if (_pressed) return;
    setState(() => _pressed = true);
    HapticFeedback.selectionClick();
    _scale.animateTo(
      0.88,
      duration: const Duration(milliseconds: 75),
      curve: Curves.easeOutQuad,
    );
  }

  void _up() {
    if (!_pressed) return;
    setState(() => _pressed = false);
    _scale.animateWith(
      SpringSimulation(
        _spring,
        _scale.value,
        1.0,
        1.5,
        tolerance: const Tolerance(distance: 0.001, velocity: 0.01),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color ?? ChatMuted;
    Widget visual = Icon(widget.icon, size: 20, color: c);
    if (widget.activeTurns != 0.0) {
      visual = AnimatedRotation(
        turns: widget.active ? widget.activeTurns : 0.0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutBack,
        child: visual,
      );
    }
    return Tooltip(
      message: widget.tooltip,
      child: AnimatedBuilder(
        animation: _scale,
        builder: (context, child) =>
            Transform.scale(scale: _scale.value, child: child),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.active
                ? AColors.accent.withValues(alpha: 0.14)
                : _pressed
                    ? AColors.ink.withValues(alpha: 0.09)
                    : Colors.transparent,
            border: Border.all(
              color: widget.active
                  ? AColors.accent.withValues(alpha: 0.50)
                  : Colors.transparent,
              width: 1,
            ),
            boxShadow: widget.active
                ? <BoxShadow>[
                    BoxShadow(
                      color: AColors.accent.withValues(alpha: 0.16),
                      blurRadius: 10,
                      spreadRadius: 0,
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: const CircleBorder(),
              splashFactory: NoSplash.splashFactory,
              onTapDown: (_) => _down(),
              onTapUp: (_) => _up(),
              onTapCancel: _up,
              onTap: widget.onTap,
              child: Center(child: visual),
            ),
          ),
        ),
      ),
    );
  }
}

/// 模型选择器胶囊 —— 1:1 照真源 ThemeComposerModelSelector
/// （composer_chrome.dart:399-565）：logo + 模型名 + 思考 badge + 旋转箭头，
/// 按压 0.92，spring 520/20，active 态（弹层展开）底色/描边/阴影。
class _ModelSelectorPill extends StatefulWidget {
  const _ModelSelectorPill({
    super.key,
    required this.name,
    required this.reasoning,
    required this.onTap,
    this.expanded = false,
  });

  final String name;
  final String reasoning;
  final VoidCallback onTap;
  final bool expanded;

  @override
  State<_ModelSelectorPill> createState() => _ModelSelectorPillState();
}

class _ModelSelectorPillState extends State<_ModelSelectorPill>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _spring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 20.0,
  );

  late final AnimationController _scale;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _scale = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void didUpdateWidget(covariant _ModelSelectorPill old) {
    super.didUpdateWidget(old);
    if (old.expanded != widget.expanded && !_pressed) {
      _scale.animateWith(
        SpringSimulation(
          _spring,
          _scale.value,
          1.0,
          widget.expanded ? 1.8 : -1.4,
          tolerance: const Tolerance(distance: 0.001, velocity: 0.01),
        ),
      );
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  void _down() {
    if (_pressed) return;
    setState(() => _pressed = true);
    HapticFeedback.selectionClick();
    _scale.animateTo(
      0.92,
      duration: const Duration(milliseconds: 80),
      curve: Curves.easeOutQuad,
    );
  }

  void _up() {
    if (!_pressed) return;
    setState(() => _pressed = false);
    _scale.animateWith(
      SpringSimulation(
        _spring,
        _scale.value,
        1.0,
        1.4,
        tolerance: const Tolerance(distance: 0.001, velocity: 0.01),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.all(Radius.circular(12));
    Widget visual = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AutoModelLogo(name: widget.name, size: 20),
        const SizedBox(width: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 96),
          child: Text(
            widget.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AColors.ink,
            ),
          ),
        ),
        if (widget.reasoning.isNotEmpty) ...[
          const SizedBox(width: 5),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: AColors.violet.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              widget.reasoning,
              style: TextStyle(fontSize: 9.5, color: AColors.violet),
            ),
          ),
        ],
        const SizedBox(width: 2),
        AnimatedRotation(
          turns: widget.expanded ? 0.5 : 0,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutBack,
          child: Icon(Icons.keyboard_arrow_down, size: 14, color: AColors.muted),
        ),
      ],
    );
    return AnimatedBuilder(
      animation: _scale,
      builder: (context, child) =>
          Transform.scale(scale: _scale.value, child: child),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: widget.expanded
              ? AColors.accent.withValues(alpha: 0.14)
              : _pressed
                  ? AColors.ink.withValues(alpha: 0.09)
                  : Colors.transparent,
          borderRadius: radius,
          border: Border.all(
            color: widget.expanded
                ? AColors.accent.withValues(alpha: 0.50)
                : Colors.transparent,
            width: 1,
          ),
          boxShadow: widget.expanded
              ? <BoxShadow>[
                  BoxShadow(
                    color: AColors.accent.withValues(alpha: 0.16),
                    blurRadius: 10,
                    spreadRadius: 0,
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: radius,
            splashFactory: NoSplash.splashFactory,
            onTapDown: (_) => _down(),
            onTapUp: (_) => _up(),
            onTapCancel: _up,
            onTap: widget.onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: visual,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 发送按钮三态。短按发送，长按「发送但不请求回答」。
class _SendButton extends StatefulWidget {
  const _SendButton({
    required this.busy,
    required this.empty,
    required this.onTap,
    this.onLongPress,
  });

  final bool busy;
  final bool empty;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<_SendButton> createState() => _SendButtonState();
}

class _SendButtonState extends State<_SendButton> {
  bool _pressed = false;

  Color get _container {
    if (widget.busy) return AColors.dangerSoft;
    if (widget.empty) return AColors.surfaceAlt;
    return ChatAccent;
  }

  Color get _content {
    if (widget.busy) return AColors.danger;
    if (widget.empty) return AColors.faint;
    return Colors.white;
  }

  IconData get _icon {
    if (widget.busy) return Icons.close;
    return Icons.arrow_upward;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.busy || !widget.empty;
    return GestureDetector(
      onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
      onTap: enabled ? widget.onTap : null,
      onLongPress: enabled ? widget.onLongPress : null,
      child: AnimatedScale(
        scale: _pressed ? 0.92 : 1.0,
        duration: const Duration(milliseconds: 90),
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: _container,
            shape: BoxShape.circle,
          ),
          child: Icon(_icon, size: 18, color: _content),
        ),
      ),
    );
  }
}