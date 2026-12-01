// 对话输入区，平移自 Android 侧 ui/AgentComposer.kt
// （源头 RikkaHub 3.1.1 ui/components/ai/ChatInput.kt）。
//
// 【必须保持的 7 项视觉骨架】
//   1. 底部渐变遮罩：从透明渐变到 Paper 色，键盘弹出时渐变跟着上移，
//      防止消息从输入框下方透到导航栏。
//   2. 外层容器：圆角 24dp + 1dp Line(alpha .5) 描边。
//   3. 容器内 Column padding(h=8, v=4)，元素间距 2dp（比旧版更紧凑）。
//   4. 输入框：最多 5 行高（maxHeightInLines=5），指示线全透明，容器色全透明。
//   5. 底部工具条：左侧可横滑区（附件 / 模型 / 思考 / 定位），右侧发送。
//   6. 发送按钮三态：
//        busy  → DangerSoft 底 + Danger 图标（Close，停止）
//        empty → SurfaceAlt 底 + Faint 图标（ArrowUpward）
//        ready → Accent 底 + 白图标（ArrowUpward）
//      尺寸 30dp 正圆，图标 18dp。
//   7. 全屏编辑器：composer 聚焦时出现全屏按钮，点开弹 0.9 屏高、
//      32dp 圆角的编辑面板。
//
// 【交互差异（有意保留 Android 侧行为）】
//   · 发送按钮短按发送、长按「发送但不请求回答」。
//   · 附件芯片行在输入框上方，独立一行。
import 'package:flutter/material.dart';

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
    this.attachments = const [],
    this.onRemoveAttachment,
    this.onOpenLocator,
    this.onSendWithoutAnswer,
    this.floatingMode = false,
    this.clearFocusSignal = 0,
    this.hintText = '输入消息与 AI 聊天…',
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
  final List<ComposerAttachment> attachments;
  final void Function(int index)? onRemoveAttachment;
  final VoidCallback? onOpenLocator;
  final VoidCallback? onSendWithoutAnswer;

  /// 小窗模式：不处理键盘内边距与导航栏内边距。
  final bool floatingMode;

  /// 自增信号：变化时清焦点并收键盘（对应 Kotlin clearFocusSignal）。
  final int clearFocusSignal;

  final String hintText;

  @override
  State<AgentComposer> createState() => _AgentComposerState();
}

class _AgentComposerState extends State<AgentComposer> {
  final _focusNode = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(() {
      if (_focused != _focusNode.hasFocus) {
        setState(() => _focused = _focusNode.hasFocus);
      }
    });
  }

  @override
  void didUpdateWidget(covariant AgentComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 对应 Kotlin LaunchedEffect(clearFocusSignal)：清焦点 + 收键盘。
    if (oldWidget.clearFocusSignal != widget.clearFocusSignal) {
      _focusNode.unfocus();
      FocusScope.of(context).unfocus();
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  bool get _empty => widget.controller.text.trim().isEmpty;

  @override
  Widget build(BuildContext context) {
    // 底部渐变遮罩：外层铺一层从透明到 Paper 的竖向渐变。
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
                      // 附件芯片行（有附件时才出现）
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
            // ⚠ 全屏编辑器不放在这个 Stack 里！
            // 这个 Stack 的高度只有「输入框 + 工具条」那么高，
            // Positioned.fill 会被压成一条，看起来就是「全屏编辑有 bug」。
            // 改成 showDialog 走独立路由，覆盖整屏才正常。
          ],
        );
      },
    );
  }

  /// 全屏编辑：0.9 屏高 + 32dp 圆角面板。
  ///
  /// 【为什么用 showDialog 而不是内嵌 Stack】
  ///   composer 自身在页面底部，宽度满屏但高度只有 ~100px。
  ///   之前把面板 Positioned.fill 塞进它的 Stack，等于把面板压成 100px 高，
  ///   键盘一弹就整块被顶飞。走 dialog 路由后布局与 composer 完全解耦。
  Future<void> _openFullScreenEditor() async {
    // 先收键盘，避免 dialog 在键盘顶起时跳位置
    _focusNode.unfocus();

    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.32),
      useSafeArea: false,
      builder: (ctx) {
        final maxH = MediaQuery.of(ctx).size.height * 0.9;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 12),
          child: Container(
            constraints: BoxConstraints(
              maxHeight: maxH,
              minHeight: maxH * 0.55,
            ),
            decoration: BoxDecoration(
              color: AColors.surface,
              borderRadius: BorderRadius.circular(32),
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      '全屏编辑',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(
                        '完成',
                        style: TextStyle(color: AColors.accent),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Flexible(
                  child: TextField(
                    controller: widget.controller,
                    autofocus: true,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    keyboardType: TextInputType.multiline,
                    cursorColor: AColors.accent,
                    style: TextStyle(fontSize: 15, color: AColors.ink),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      hintText: widget.hintText,
                      hintStyle: TextStyle(fontSize: 15, color: AColors.faint),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    // 关掉面板后把焦点还回原输入框（方便继续打字）
    if (mounted) _focusNode.requestFocus();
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
          const SizedBox(height: 2),
          _toolRow(),
        ],
      ),
    );
  }

  /// 输入行：最多 5 行，聚焦时右侧出现全屏按钮。
  Widget _inputRow() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: ConstrainedBox(
            // maxHeightInLines = 5：约 5 × 22 = 110，留一行余量给中文字形
            constraints: const BoxConstraints(minHeight: 40, maxHeight: 120),
            child: TextField(
              controller: widget.controller,
              focusNode: _focusNode,
              maxLines: null,
              minLines: 1,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              textCapitalization: TextCapitalization.sentences,
              cursorColor: AColors.accent,
              style: TextStyle(fontSize: 15, color: AColors.ink),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                hintText: widget.hintText,
                hintStyle: TextStyle(fontSize: 15, color: AColors.faint),
              ),
            ),
          ),
        ),
        // 只有聚焦且非小窗才显示全屏按钮
        if (_focused && !widget.floatingMode)
          _ActionIconButton(
            onTap: _openFullScreenEditor,
            icon: Icons.fullscreen,
            tooltip: '全屏编辑',
          ),
      ],
    );
  }

  /// 加号菜单：发送图片 / 发送文件。
  ///
  /// 【为什么加号要出菜单而不是直接开相册】
  ///   一代 composer 的加号就是一个 attach sheet：图片、文件、相机。
  ///   直接跳相册等于替用户决定，想发文件还得退出去。
  ///
  /// 【菜单项从哪里来】
  ///   当前只有「发送图片给 AI」这一项是真实可用的（ImagePart 已支持
  ///   多模态，AiClient._toOpenAiMessage 会把它转成 image_url）。
  ///   文件附件还没有后端解析链路，所以不给假按钮 —— 只列已实现的，
  ///   避免点下去没反应。
  Future<void> _showAttachMenu() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: Row(
                  children: [
                    Text(
                      '添加内容',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink,
                      ),
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: Icon(Icons.image_outlined,
                    size: 20, color: AColors.accent),
                title: Text(
                  '发送图片给 AI',
                  style: TextStyle(fontSize: 14, color: AColors.ink),
                ),
                subtitle: Text(
                  '从相册选择，模型支持多模态时可直接识别',
                  style: TextStyle(fontSize: 11, color: AColors.muted),
                ),
                onTap: () => Navigator.of(ctx).pop('image'),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
    if (picked == 'image') {
      widget.onAttach();
    }
  }

  /// 底部工具条：左可横滑，右发送。
  Widget _toolRow() {
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                if (!widget.floatingMode)
                  _ActionIconButton(
                    onTap: _showAttachMenu,
                    icon: Icons.add,
                    tooltip: '添加附件',
                  ),
                // 模型：只显示 LOGO（模型名已在顶栏副标题）
                _ModelChip(name: widget.modelName, onTap: widget.onPickModel),
                _ActionIconButton(
                  onTap: widget.onPickReasoning,
                  icon: Icons.psychology_outlined,
                  color: ChatReasoning,
                  tooltip: widget.reasoningLabel,
                ),
                _Chip(
                  text: widget.reasoningLabel,
                  onTap: widget.onPickReasoning,
                  tint: ChatReasoning,
                ),
                if (widget.onOpenLocator != null)
                  _ActionIconButton(
                    onTap: widget.onOpenLocator!,
                    icon: Icons.search,
                    tooltip: '跳转到消息',
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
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

/// 30dp 正圆、透明底、图标居中的动作按钮。
class _ActionIconButton extends StatelessWidget {
  const _ActionIconButton({
    required this.onTap,
    required this.icon,
    this.color,
    this.tooltip,
  });

  final VoidCallback onTap;
  final IconData icon;
  final Color? color;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final btn = InkResponse(
      onTap: onTap,
      radius: 15,
      child: SizedBox(
        width: 30,
        height: 30,
        child: Icon(icon, size: 18, color: color ?? ChatMuted),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// 模型按钮：只放品牌 LOGO，22dp。
///
/// 与一代 Kotlin `ModelChip` 完全一致：
///   圆角 10dp 的点击热区 + 4dp padding + 内部 AutoModelLogo(22dp)。
class _ModelChip extends StatelessWidget {
  const _ModelChip({required this.name, required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: AutoModelLogo(name: name, size: 22),
      ),
    );
  }
}

/// 文字 Chip。
class _Chip extends StatelessWidget {
  const _Chip({required this.text, required this.onTap, this.tint});

  final String text;
  final VoidCallback onTap;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final c = tint ?? ChatMuted;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: c),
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