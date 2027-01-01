import 'package:flutter/material.dart';

import 'md_deck.dart';
import 'ppt_edit_geometry.dart';
import 'ppt_preview_view.dart';
import 'ppt_text_layout.dart';

/// The drag preview is local to the canvas. Only a completed gesture changes
/// the document, so dragging does not rebuild the editor or its thumbnails.
class PptEditCanvas extends StatefulWidget {
  const PptEditCanvas({
    super.key,
    required this.slide,
    required this.resolveImage,
    required this.selectedId,
    required this.onSelect,
    required this.onChanged,
  });

  final Slide slide;
  final String? Function(String path) resolveImage;
  final String? selectedId;
  final ValueChanged<String?> onSelect;
  final VoidCallback onChanged;

  @override
  State<PptEditCanvas> createState() => _PptEditCanvasState();
}

class _PptEditCanvasState extends State<PptEditCanvas> {
  final _stageKey = GlobalKey();
  final _text = TextEditingController();
  final _focus = FocusNode();
  PptBox? _editing;
  PptBox? _dragBox;
  PptEditDrag? _drag;
  Rect? _preview;
  Size? _dragCanvas;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _finishText();
    });
  }

  @override
  void didUpdateWidget(PptEditCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.slide, widget.slide) ||
        !widget.slide.boxes.contains(_dragBox)) {
      _clearDrag();
    }
    if (_editing != null &&
        (!widget.slide.boxes.contains(_editing) ||
            widget.selectedId != _editing!.id)) {
      _editing = null;
      _focus.unfocus();
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _editText(PptBox box) {
    if (identical(_editing, box)) return;
    _finishText();
    widget.onSelect(box.id);
    _text.value = TextEditingValue(
      text: box.text,
      selection: TextSelection.collapsed(offset: box.text.length),
    );
    setState(() => _editing = box);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_editing, box)) _focus.requestFocus();
    });
  }

  void _finishText() {
    if (_editing == null) return;
    setState(() => _editing = null);
    _focus.unfocus();
  }

  Offset? _local(Offset global) {
    final stage = _stageKey.currentContext?.findRenderObject();
    return stage is RenderBox ? stage.globalToLocal(global) : null;
  }

  void _begin(PptBox box, Offset global, Size canvas, {required bool resize}) {
    _finishText();
    final pointer = _local(global);
    if (pointer == null) return;
    final start = _frame(box, canvas.width / kPptCanvasEmuW);
    setState(() {
      _dragBox = box;
      _dragCanvas = canvas;
      _drag = resize
          ? PptEditDrag.resize(start, pointer)
          : PptEditDrag.move(start, pointer);
      _preview = start;
    });
    if (widget.selectedId != box.id) widget.onSelect(box.id);
  }

  void _update(Offset global, Size canvas) {
    final drag = _drag;
    if (drag == null) return;
    if (canvas != _dragCanvas) {
      _end(commit: false);
      return;
    }
    final pointer = _local(global);
    if (pointer == null) return;
    setState(() => _preview = drag.rectAt(pointer, canvas));
  }

  void _clearDrag() {
    _drag = null;
    _dragBox = null;
    _dragCanvas = null;
    _preview = null;
  }

  void _end({required bool commit}) {
    final box = _dragBox;
    final drag = _drag;
    final rect = _preview;
    final canvas = _dragCanvas;
    if (box == null || drag == null || rect == null || canvas == null) return;
    setState(_clearDrag);
    if (!commit || rect == drag.startRect || !widget.slide.boxes.contains(box))
      return;
    final k = canvas.width / kPptCanvasEmuW;
    if (drag.resizing) {
      box.w = rect.width / k;
      box.h = rect.height / k;
    } else {
      box.x = rect.left / k;
      box.y = rect.top / k;
    }
    widget.onChanged();
  }

  Rect _frame(PptBox box, double k) =>
      Rect.fromLTWH(box.x * k, box.y * k, box.w * k, box.h * k);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final canvas = constraints.biggest;
      if (canvas.isEmpty) return const SizedBox.shrink();
      final width = canvas.width;
      final k = width / kPptCanvasEmuW;
      final accent = Theme.of(context).colorScheme.primary;
      final boxes = widget.slide.boxes;
      final frames = {
        for (final b in boxes)
          b: identical(_dragBox, b) && _dragCanvas == canvas
              ? _preview!
              : _frame(b, k),
      };
      final layouts = {
        for (final b in boxes)
          if (b.kind != 'image') b: PptTextLayout(b, width, context),
      };
      final hits = {
        for (final b in boxes)
          b: layouts[b]?.contentRect(frames[b]!) ?? frames[b]!,
      };
      final selected = boxes
          .where((b) => b.id == widget.selectedId)
          .firstOrNull;
      final outline = hits[selected];
      final editing = _editing;

      return SizedBox.expand(
        key: _stageKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            _finishText();
            widget.onSelect(null);
          },
          child: ColoredBox(
            color: Color(int.parse('FF${widget.slide.bg}', radix: 16)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                for (final b in boxes)
                  if (!identical(b, editing))
                    Positioned.fromRect(
                      key: ObjectKey(b),
                      rect: frames[b]!,
                      child: IgnorePointer(
                        child:
                            layouts[b]?.render(showPlaceholder: true) ??
                            PptBoxView(
                              box: b,
                              canvasWidth: width,
                              resolveImage: widget.resolveImage,
                            ),
                      ),
                    ),
                for (final b in boxes)
                  if (!identical(b, editing))
                    Positioned.fromRect(
                      key: ValueKey(('move', b)),
                      rect: hits[b]!,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          _finishText();
                          widget.onSelect(b.id);
                        },
                        onDoubleTap: b.kind == 'image'
                            ? null
                            : () => _editText(b),
                        onPanStart: (d) =>
                            _begin(b, d.globalPosition, canvas, resize: false),
                        onPanUpdate: (d) => _update(d.globalPosition, canvas),
                        onPanEnd: (_) => _end(commit: _dragCanvas == canvas),
                        onPanCancel: () => _end(commit: false),
                      ),
                    ),
                if (outline != null && !identical(selected, editing))
                  Positioned.fromRect(
                    rect: outline.inflate(2),
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: accent, width: 1.5),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                if (selected != null &&
                    outline != null &&
                    selected.kind == 'image')
                  Positioned.fromRect(
                    key: ValueKey(('resize', selected)),
                    rect: pptResizeTarget(outline, canvas),
                    child: Semantics(
                      label: '等比调整图片尺寸',
                      child: GestureDetector(
                        key: const ValueKey('ppt-image-resize'),
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (d) => _begin(
                          selected,
                          d.globalPosition,
                          canvas,
                          resize: true,
                        ),
                        onPanUpdate: (d) => _update(d.globalPosition, canvas),
                        onPanEnd: (_) => _end(commit: _dragCanvas == canvas),
                        onPanCancel: () => _end(commit: false),
                        child: Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: accent,
                              border: Border.all(
                                color: Colors.white,
                                width: 1.5,
                              ),
                            ),
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(
                                Icons.south_east,
                                size: 12,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (editing != null && frames.containsKey(editing))
                  Positioned.fromRect(
                    rect: frames[editing]!,
                    child: MediaQuery.withNoTextScaling(
                      child: TextField(
                        controller: _text,
                        focusNode: _focus,
                        maxLines: null,
                        expands: true,
                        textAlignVertical: TextAlignVertical.top,
                        textAlign: layouts[editing]!.textAlign,
                        style: layouts[editing]!.style,
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.all(
                            layouts[editing]!.padding,
                          ),
                        ),
                        onChanged: (value) {
                          editing.text = value;
                          growPptTextFrame(editing, context);
                          widget.onChanged();
                        },
                        onTapOutside: (_) => _finishText(),
                        onEditingComplete: _finishText,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
