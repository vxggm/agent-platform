// 可交互 PPT 编辑画布：单击选中 / 拖拽移动 / 右下角手柄缩放 / 双击文字就地编辑。
//
// 【紧致命中】命中区/选中框/手柄按**实际内容**计算，不是整个 box 矩形：
//   · 文字：TextPainter 量真实行宽行高，再按 FittedBox 的缩放比折算显示尺寸
//   · 图片：解码原图尺寸，按 BoxFit.contain 算可见矩形（缓存）
//   这样文字只在左上角一小块时，点右侧大片空白不会误命中。
// 【坐标换算】px ↔ EMU：emu = px / (canvasWidth / 12192000)。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show instantiateImageCodec, Codec;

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

  /// 图片解码尺寸缓存：resolvedPath → Size(原图像素)
  final Map<String, Size> _imgSizeCache = {};

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editingId != null) _commitText();
    });
    _preloadImages();
  }

  @override
  void didUpdateWidget(PptEditCanvas old) {
    super.didUpdateWidget(old);
    if (old.slide != widget.slide) _preloadImages();
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _preloadImages() async {
    for (final b in widget.slide.boxes) {
      final path = b.imagePath;
      if (b.kind != 'image' || path == null || path.isEmpty) continue;
      final resolved = widget.resolveImage(path);
      if (resolved == null || resolved.isEmpty) continue;
      if (_imgSizeCache.containsKey(resolved)) continue;
      final f = File(resolved);
      if (!f.existsSync()) continue;
      try {
        final Uint8List bytes = await f.readAsBytes();
        final ui.Codec codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        _imgSizeCache[resolved] = Size(frame.image.width.toDouble(), frame.image.height.toDouble());
        codec.dispose();
        if (mounted) setState(() {});
      } catch (_) {}
    }
  }

  double _k(double canvasWidth) => canvasWidth / kPptCanvasEmuW;

  PptBox? _boxById(String? id) {
    if (id == null) return null;
    for (final b in widget.slide.boxes) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// 按内容算紧致矩形（画布像素坐标）。
  Rect _contentRect(PptBox b, double canvasWidth) {
    final k = _k(canvasWidth);
    final left = b.x * k;
    final top = b.y * k;
    final boxW = math.max(1.0, b.w * k);
    final boxH = math.max(1.0, b.h * k);
    final pad = 4 * k * 100;

    if (b.kind == 'image' && (b.imagePath?.isNotEmpty ?? false)) {
      final resolved = widget.resolveImage(b.imagePath!);
      final sz = _imgSizeCache[resolved];
      if (sz != null && sz.width > 0 && sz.height > 0) {
        final fit = math.min(boxW / sz.width, boxH / sz.height); // BoxFit.contain
        final visW = sz.width * fit;
        final visH = sz.height * fit;
        return Rect.fromLTWH(
          left + (boxW - visW) / 2,
          top + (boxH - visH) / 2,
          visW,
          visH,
        );
      }
      return Rect.fromLTWH(left, top, boxW, boxH); // 未解出尺寸前退回整框
    }

    final fsPx = b.effectiveFontSize * canvasWidth / 960.0;
    final painter = TextPainter(
      text: TextSpan(
        text: b.text.isEmpty ? '双击输入文字' : b.text,
        style: TextStyle(fontSize: fsPx, height: 1.25),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final innerW = math.max(1.0, boxW - 2 * pad);
    final innerH = math.max(1.0, boxH - 2 * pad);
    // PptBoxView 用 FittedBox(contain/scaleDown)：超框则等比缩小
    final fit = math.min(1.0, math.min(innerW / painter.width, innerH / painter.height));
    final dispW = painter.width * fit;
    final dispH = painter.height * fit;
    // 4px 触摸余量，方便手指点中但不误触空白
    return Rect.fromLTWH(left + pad, top + pad, dispW + 4, dispH + 4);
  }

  void _commitText() {
    final b = _boxById(_editingId);
    if (b != null && _textCtrl.text != b.text) {
      b.text = _textCtrl.text;
      widget.onChanged?.call();
    }
    setState(() => _editingId = null);
  }

  void _startEdit(PptBox b, double canvasWidth) {
    if (b.kind == 'image') return;
    _textCtrl.text = b.text;
    setState(() => _editingId = b.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _dragMove(PptBox b, DragUpdateDetails d, double k) {
    b.x = math.max(0, b.x + d.delta.dx / k);
    b.y = math.max(0, b.y + d.delta.dy / k);
    widget.onChanged?.call();
  }

  /// 缩放手柄：
  ///   文字 → 改字号（拖角等比放大缩小文字本身，盒位置不变）
  ///   图片 → 改 b.w / b.h（可见区随之缩放）
  double? _resizeStartFont;
  void _dragResize(PptBox b, DragUpdateDetails u,
      double k, double canvasWidth, Rect rect) {
    if (b.kind == 'image') {
      b.w = math.max(400000, b.w + u.delta.dx / k);
      b.h = math.max(300000, b.h + u.delta.dy / k);
      widget.onChanged?.call();
      return;
    }
    _resizeStartFont ??= b.effectiveFontSize;
    final factor = math.max(
      1 + u.delta.dx / math.max(rect.width, 1),
      1 + u.delta.dy / math.max(rect.height, 1),
    );
    b.fontSize = (_resizeStartFont! * factor).clamp(8.0, 96.0);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final k = _k(w);
      final sel = _boxById(widget.selectedId);
      final accent = Theme.of(context).colorScheme.primary;
      final selRect = sel == null ? null : _contentRect(sel, w);

      return GestureDetector(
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
              // 1) 视觉层：保持原盒坐标渲染，不拦截手势
              for (final b in widget.slide.boxes)
                Positioned(
                  left: b.x * k,
                  top: b.y * k,
                  width: b.w * k,
                  height: b.h * k,
                  child: IgnorePointer(
                    child: _editingId == b.id
                        ? TextField(
                            controller: _textCtrl,
                            focusNode: _focus,
                            maxLines: null,
                            expands: true,
                            textAlignVertical: TextAlignVertical.top,
                            style: TextStyle(
                              fontSize: b.effectiveFontSize * w / 960.0,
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
                            canvasWidth: w,
                            resolveImage: widget.resolveImage,
                            editing: true,
                          ),
                  ),
                ),
              // 2) 命中层：只覆盖紧致内容矩形
              for (final b in widget.slide.boxes)
                () {
                  final r = _contentRect(b, w);
                  return Positioned.fromRect(
                    rect: r,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (_) {
                        if (_editingId != null && _editingId != b.id) _commitText();
                        widget.onSelect?.call(b.id);
                      },
                      onDoubleTap: () {
                        HapticFeedback.selectionClick();
                        _startEdit(b, w);
                      },
                      onPanStart: (_) {
                        _resizeStartFont = null;
                        widget.onSelect?.call(b.id);
                      },
                      onPanUpdate: _editingId == b.id
                          ? null
                          : (d) => _dragMove(b, d, k),
                    ),
                  );
                }(),
              // 3) 选中覆盖层（贴内容矩形 + 删除 + 缩放手柄）
              if (sel != null && selRect != null) ...[
                Positioned.fromRect(
                  rect: selRect,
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
                  left: selRect.right - 12,
                  top: selRect.top - 12,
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
                  left: selRect.right - 12,
                  top: selRect.bottom - 12,
                  width: 24,
                  height: 24,
                  child: GestureDetector(
                    onPanStart: (_) => _resizeStartFont = null,
                    onPanUpdate: (d) => _dragResize(sel, d, k, w, selRect),
                    child: Container(
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 4)],
                      ),
                      child: const Icon(Icons.arrow_downward_rounded, size: 11, color: Colors.white),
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
}