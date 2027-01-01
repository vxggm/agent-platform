// 可交互 PPT 编辑画布：单击选中 / 拖拽移动 / 右下角手柄缩放 / 双击文字就地编辑。
//
// 【坐标换算】画布像素 ↔ EMU：emu = px / (canvasWidth / 12192000)。
//   拖动手柄改变 b.x / b.y / b.w / b.h（EMU 整数存回 Deck）。
// 【就地编辑】双击文字盒 → 在盒内叠一层 TextField（用 BoxFit.contain 字号换算），
//   失焦即写回 b.text 并收键盘，不弹对话框打断手感。
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'md_deck.dart';
import 'ppt_preview_view.dart';

typedef PptCanvasChanged = void Function();

class PptEditCanvas extends StatefulWidget {
  const PptEditCanvas({
    super.key,
    required this.slide,
    required this.resolveImage,
    this.selectedId,
    this.onSelect,
    this.onChanged,
  });

  final Slide slide;
  final String? Function(String path) resolveImage;
  final String? selectedId;
  final ValueChanged<String?>? onSelect;
  final PptCanvasChanged? onChanged;

  @override
  State<PptEditCanvas> createState() => _PptEditCanvasState();
}

class _PptEditCanvasState extends State<PptEditCanvas> {
  String? _editingId;
  final TextEditingController _textCtrl = TextEditingController();
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editingId != null) {
        _commitText();
      }
    });
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  double _k(double canvasWidth) => canvasWidth / kPptCanvasEmuW;

  void _commitText() {
    final b = _boxById(_editingId);
    if (b != null && _textCtrl.text != b.text) {
      b.text = _textCtrl.text;
      widget.onChanged?.call();
    }
    setState(() => _editingId = null);
  }

  PptBox? _boxById(String? id) {
    if (id == null) return null;
    for (final b in widget.slide.boxes) {
      if (b.id == id) return b;
    }
    return null;
  }

  void _startEdit(PptBox b, double canvasWidth) {
    if (b.kind == 'image') return;
    _textCtrl.text = b.text;
    setState(() => _editingId = b.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  /// 拖拽主体：移动 x/y（EMU）。
  void _dragMove(PptBox b, DragUpdateDetails d, double k) {
    b.x = math.max(0, b.x + d.delta.dx / k);
    b.y = math.max(0, b.y + d.delta.dy / k);
    widget.onChanged?.call();
  }

  /// 拖拽右下角手柄：改变 w/h（EMU），最小 400000 EMU。
  void _dragResize(PptBox b, DragUpdateDetails d, double k) {
    b.w = math.max(400000, b.w + d.delta.dx / k);
    b.h = math.max(300000, b.h + d.delta.dy / k);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final k = _k(w);
      final sel = _boxById(widget.selectedId);
      final accent = Theme.of(context).colorScheme.primary;

      return GestureDetector(
        // 点画布空白处 → 取消选中 / 提交文字
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_editingId != null) _commitText();
          widget.onSelect?.call(null);
        },
        child: Container(
          color: Color(int.parse('FF${widget.slide.bg}', radix: 16)),
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (final b in widget.slide.boxes)
                Positioned(
                  left: b.x * k,
                  top: b.y * k,
                  width: b.w * k,
                  height: b.h * k,
                  child: _boxItem(b, w, k, accent, sel?.id == b.id),
                ),
              // 选中覆盖层（边框 + 删除 + 缩放手柄）单独放最顶层
              if (sel != null) ...[
                Positioned(
                  left: sel.x * k,
                  top: sel.y * k,
                  width: sel.w * k,
                  height: sel.h * k,
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: accent, width: 1.6),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: sel.x * k + sel.w * k - 12,
                  top: sel.y * k - 12,
                  width: 24,
                  height: 24,
                  child: GestureDetector(
                    onTap: () {
                      widget.slide.boxes.remove(sel);
                      widget.onSelect?.call(null);
                      widget.onChanged?.call();
                    },
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.redAccent,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: const Icon(Icons.close, size: 12, color: Colors.white),
                    ),
                  ),
                ),
                Positioned(
                  left: sel.x * k + sel.w * k - 12,
                  top: sel.y * k + sel.h * k - 12,
                  width: 24,
                  height: 24,
                  child: GestureDetector(
                    onPanUpdate: (d) => _dragResize(sel, d, k),
                    child: Container(
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 4)],
                      ),
                      child: const Icon(Icons.arrow_downward_rounded,
                          size: 11, color: Colors.white),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    });
  }

  Widget _boxItem(PptBox b, double canvasWidth, double k, Color accent, bool selected) {
    final isEditing = _editingId == b.id;

    Widget visual = isEditing
        ? TextField(
            controller: _textCtrl,
            focusNode: _focus,
            maxLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            style: TextStyle(
              fontSize: b.effectiveFontSize * canvasWidth / 960.0,
              height: 1.25,
              color: Color(int.parse('FF${b.color.isEmpty ? "1A1A1A" : b.color}', radix: 16)),
            ),
            decoration: const InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.all(2),
            ),
            onEditingComplete: _commitText,
          )
        : PptBoxView(
            box: b,
            canvasWidth: canvasWidth,
            resolveImage: widget.resolveImage,
            editing: true,
          );

    // 拖拽与双击：编辑态不接管手势，让 TextField 自己处理光标/选区
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: (_) {
        if (_editingId != null && _editingId != b.id) _commitText();
        widget.onSelect?.call(b.id);
      },
      onDoubleTap: () {
        HapticFeedback.selectionClick();
        _startEdit(b, canvasWidth);
      },
      onPanUpdate: isEditing
          ? null
          : (d) {
              if (selected || widget.selectedId == null) {
                widget.onSelect?.call(b.id);
                _dragMove(b, d, k);
              }
            },
      child: visual,
    );
  }
}