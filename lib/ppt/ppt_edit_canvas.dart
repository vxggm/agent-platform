// 可交互 PPT 编辑画布：单击选中 / 拖拽移动 / 右下角手柄缩放 / 双击文字就地编辑。
//
// 【紧致命中】命中区/选中框/手柄按实际内容算（TextPainter 量文字、BoxFit.contain 算图片）。
// 【防抖关键】拖拽/缩放期间**冻结命中矩形**（_frozenRects 与 _frozenSelRect）：
//   否则 onChanged→setState→重算矩形→手柄跟着跑→增量反馈打回，表现就是「拉不开、线框抖」。
//   手势开始冻结一次，手势结束解冻并重算一次。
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

  /// 图片解码尺寸缓存：resolvedPath → 原图像素尺寸
  final Map<String, Size> _imgSizeCache = {};

  /// 手势期间冻结的矩形（按 box.id），null = 不冻结、实时重算
  Map<String, Rect>? _frozenRects;
  Rect? _frozenSelRect;

  /// 缩放起始字号（只在本段手势内有效）
  double? _resizeStartFont;
  Rect? _resizeStartRect;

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
    if (old.slide != widget.slide) {
      _frozenRects = null;
      _frozenSelRect = null;
      _preloadImages();
    }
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

  /// 文字/图片实际内容矩形（画布像素坐标）。
  Rect _measureRect(PptBox b, double canvasWidth) {
    final k = _k(canvasWidth);
    final left = b.x * k;
    final top = b.y * k;
    final boxW = math.max(1.0, b.w * k);
    final boxH = math.max(1.0, b.h * k);
    final pad = 4 * k * 100;

    if (b.kind == 'image' && (b.imagePath?.isNotEmpty ?? false)) {
      final resolved = widget.resolveImage(b.imagePath!);
      final sz = resolved == null ? null : _imgSizeCache[resolved];
      if (sz != null && sz.width > 0 && sz.height > 0) {
        final fit = math.min(boxW / sz.width, boxH / sz.height);
        final visW = sz.width * fit;
        final visH = sz.height * fit;
        return Rect.fromLTWH(left + (boxW - visW) / 2, top + (boxH - visH) / 2, visW, visH);
      }
      return Rect.fromLTWH(left, top, boxW, boxH);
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
    final fit = math.min(1.0, math.min(innerW / painter.width, innerH / painter.height));
    return Rect.fromLTWH(left + pad, top + pad, painter.width * fit + 4, painter.height * fit + 4);
  }

  /// 取当前生效矩形：手势中读冻结值，静止时实时量。
  Rect _rectOf(PptBox b, double canvasWidth) {
    return _frozenRects?[b.id] ?? _measureRect(b, canvasWidth);
  }

  void _freeze(double canvasWidth) {
    _frozenRects = {
      for (final b in widget.slide.boxes) b.id: _measureRect(b, canvasWidth),
    };
    final sel = _boxById(widget.selectedId);
    _frozenSelRect = sel == null ? null : _frozenRects![sel.id];
  }

  void _unfreeze() {
    _frozenRects = null;
    _frozenSelRect = null;
    _resizeStartFont = null;
    _resizeStartRect = null;
  }

  void _commitText() {
    final b = _boxById(_editingId);
    if (b != null && _textCtrl.text != b.text) {
      b.text = _textCtrl.text;
      widget.onChanged?.call();
    }
    setState(() => _editingId = null);
  }

  void _startEdit(PptBox b) {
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

  /// 缩放手柄：用**手势起始时的冻结矩形**算比例，避免自反馈抖动。
  ///   文字 → 改字号；图片 → 改 b.w / b.h。
  void _dragResize(PptBox b, DragUpdateDetails u, double k) {
    if (b.kind == 'image') {
      b.w = math.max(400000, b.w + u.delta.dx / k);
      b.h = math.max(300000, b.h + u.delta.dy / k);
      widget.onChanged?.call();
      return;
    }
    _resizeStartFont ??= b.effectiveFontSize;
    _resizeStartRect ??= _frozenSelRect ?? _measureRect(b, k * kPptCanvasEmuW);
    final baseW = math.max(_resizeStartRect!.width, 20.0);
    final baseH = math.max(_resizeStartRect!.height, 20.0);
    // 用相对起始矩形的绝对位移算目标倍率，单调、不抖动
    final factor = math.max(
      1.0 + (u.globalPosition.dx - _resizeAnchor.dx) / baseW,
      1.0 + (u.globalPosition.dy - _resizeAnchor.dy) / baseH,
    );
    b.fontSize = (_resizeStartFont! * factor.clamp(0.25, 4.0)).clamp(8.0, 96.0);
    widget.onChanged?.call();
  }

  Offset _resizeAnchor = Offset.zero;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final k = _k(w);
      final sel = _boxById(widget.selectedId);
      final accent = Theme.of(context).colorScheme.primary;
      final selRect = sel == null ? null : _rectOf(sel, w);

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
              // 1) 视觉层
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
              // 2) 紧致命中层
              for (final b in widget.slide.boxes)
                () {
                  final r = _rectOf(b, w);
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
                        _startEdit(b);
                      },
                      onPanStart: (_) {
                        _unfreeze();
                        _freeze(w);
                        widget.onSelect?.call(b.id);
                      },
                      onPanUpdate: _editingId == b.id ? null : (d) => _dragMove(b, d, k),
                      onPanEnd: (_) => _unfreeze(),
                      onPanCancel: () => _unfreeze(),
                    ),
                  );
                }(),
              // 3) 选中框 + 删除 + 缩放手柄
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
                    onPanStart: (d) {
                      _unfreeze();
                      _freeze(w);
                      _resizeStartFont = null;
                      _resizeStartRect = _frozenSelRect;
                      _resizeAnchor = d.globalPosition;
                    },
                    onPanUpdate: (d) => _dragResize(sel, d, k),
                    onPanEnd: (_) => _unfreeze(),
                    onPanCancel: () => _unfreeze(),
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