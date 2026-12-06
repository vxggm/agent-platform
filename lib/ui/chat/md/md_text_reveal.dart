// 打字机揭示 RenderObject —— 1:1 移植 Operit2 preview.49 MarkdownTextReveal.dart。
//
// 【真源】reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/
//   ui/common/markdown/MarkdownTextReveal.dart（256 行，逐行照搬）
//   ui/common/markdown/CanvasMarkdownNodeRenderer.dart（StreamingCursor:816-870）
//
// 【为什么必须自绘 RenderObject，而不是「流式末尾挂个光标」】
//   主人一针见血：真版那么多行才写出来的交互感，不是末尾一个符号能替代的。
//   真机制 = 段落先按最终全文完成排版（布局/选择/语义都不受动画影响），
//   绘制时用 clipPath 只露出「已揭示的字符数 + 亚字符插值那一段」，
//   光标精确定位在当前字符的 caret 位置（跨行也准），逐帧推进。
//   这样才有「字一个个往外冒」的丝滑感，而不是整块蹦出来。
//
// 【动画驱动】animation.value = 可见字符数（double，含小数做亚字符插值）。
//   revealOffset = 本段在全文中的起始字符偏移；nextRevealOffset = 下段起点。
//   _ownsCursor 决定当前段是否画光标（动画值落在 [revealOffset, next) 内）。
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

class _RevealParentData extends ContainerBoxParentData<RenderBox> {}

/// Reveals a fully laid-out paragraph without changing its text or semantics
/// on animation frames.（真源注释原样）
class MarkdownTextReveal extends MultiChildRenderObjectWidget {
  MarkdownTextReveal({
    super.key,
    required this.animation,
    required this.text,
    required this.revealOffset,
    required this.nextRevealOffset,
    required this.showCursor,
    required Widget paragraph,
    required Widget cursor,
  }) : super(children: [paragraph, ExcludeSemantics(child: cursor)]);

  final Animation<double> animation;
  final String text;
  final int revealOffset;
  final int? nextRevealOffset;
  final bool showCursor;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderMarkdownTextReveal(
        animation: animation,
        text: text,
        revealOffset: revealOffset,
        nextRevealOffset: nextRevealOffset,
        showCursor: showCursor,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownTextReveal renderObject,
  ) {
    renderObject.update(
      animation,
      text,
      revealOffset,
      nextRevealOffset,
      showCursor,
    );
  }
}

class RenderMarkdownTextReveal extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, ContainerBoxParentData<RenderBox>> {
  RenderMarkdownTextReveal({
    required Animation<double> animation,
    required String text,
    required int revealOffset,
    required int? nextRevealOffset,
    required bool showCursor,
  }) : _animation = animation,
       _text = text,
       _revealOffset = revealOffset,
       _nextRevealOffset = nextRevealOffset,
       _showCursor = showCursor {
    _updateCharacterOffsets();
  }

  Animation<double> _animation;
  String _text;
  int _revealOffset;
  int? _nextRevealOffset;
  bool _showCursor;
  List<int> _characterOffsets = const [];
  RenderParagraph? _paragraph;

  void _updateCharacterOffsets() {
    var offset = 0;
    _characterOffsets = [
      0,
      for (final character in _text.characters) offset += character.length,
    ];
  }

  void update(
    Animation<double> animation,
    String text,
    int revealOffset,
    int? nextRevealOffset,
    bool showCursor,
  ) {
    if (!identical(animation, _animation)) {
      if (attached) _animation.removeListener(markNeedsPaint);
      _animation = animation;
      if (attached) _animation.addListener(markNeedsPaint);
    }
    if (text != _text) {
      _text = text;
      _updateCharacterOffsets();
    }
    _revealOffset = revealOffset;
    _nextRevealOffset = nextRevealOffset;
    _showCursor = showCursor;
    markNeedsPaint();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _RevealParentData();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(firstChild!.getDryLayout(constraints));

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      firstChild!.getDistanceToActualBaseline(baseline);

  @override
  void performLayout() {
    firstChild!.layout(constraints, parentUsesSize: true);
    lastChild!.layout(const BoxConstraints.tightFor(width: 7, height: 16));
    size = constraints.constrain(firstChild!.size);
    _paragraph = _findParagraph(firstChild!);
  }

  static RenderParagraph? _findParagraph(RenderObject object) {
    if (object is RenderParagraph) return object;
    RenderParagraph? result;
    object.visitChildren((child) => result ??= _findParagraph(child));
    return result;
  }

  double get _progress => (_animation.value - _revealOffset)
      .clamp(0, _characterOffsets.length - 1)
      .toDouble();

  bool get _ownsCursor =>
      _showCursor &&
      (_revealOffset == 0 || _animation.value >= _revealOffset) &&
      (_nextRevealOffset == null || _animation.value < _nextRevealOffset!);

  void _addRangeToPath(Path path, int start, int end, {double fraction = 1}) {
    final paragraph = _paragraph;
    if (paragraph == null || start == end) return;
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
      boxHeightStyle: ui.BoxHeightStyle.max,
    )) {
      final rect = box.toRect().inflate(0.5);
      final width = rect.width * fraction;
      path.addRect(
        box.direction == TextDirection.rtl
            ? Rect.fromLTWH(rect.right - width, rect.top, width, rect.height)
            : Rect.fromLTWH(rect.left, rect.top, width, rect.height),
      );
    }
  }

  Offset get _cursorOffset {
    final paragraph = _paragraph;
    if (paragraph == null) return Offset.zero;
    final progress = _progress;
    final index = progress.floor();
    final next = (index + 1).clamp(0, _characterOffsets.length - 1);
    final position = TextPosition(offset: _characterOffsets[index]);
    final from = paragraph.getOffsetForCaret(position, Rect.zero);
    final to = paragraph.getOffsetForCaret(
      TextPosition(offset: _characterOffsets[next]),
      Rect.zero,
    );
    final caret = Offset.lerp(from, to, progress - index)!;
    final lineHeight = paragraph.getFullHeightForCaret(position);
    return caret + Offset(0, (lineHeight - lastChild!.size.height) / 2);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final progress = _progress;
    final complete = progress >= _characterOffsets.length - 1;
    if (complete || _paragraph == null) {
      context.paintChild(firstChild!, offset);
    } else if (progress > 0) {
      final index = progress.floor();
      final path = Path();
      _addRangeToPath(path, 0, _characterOffsets[index]);
      final fraction = progress - index;
      if (fraction > 0) {
        _addRangeToPath(
          path,
          _characterOffsets[index],
          _characterOffsets[index + 1],
          fraction: fraction,
        );
      }
      context.pushClipPath(
        needsCompositing,
        offset,
        Offset.zero & size,
        path,
        (context, offset) => context.paintChild(firstChild!, offset),
      );
    }
    if (_ownsCursor) context.paintChild(lastChild!, offset + _cursorOffset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final progress = _progress;
    if (progress < _characterOffsets.length - 1) {
      final path = Path();
      _addRangeToPath(path, 0, _characterOffsets[progress.floor()]);
      if (!path.contains(position)) return false;
    }
    return firstChild!.hitTest(result, position: position);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (child == lastChild) {
      final offset = _cursorOffset;
      transform.translateByDouble(offset.dx, offset.dy, 0, 1);
    }
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) =>
      visitor(firstChild!);
}

/// 流式光标（真源 StreamingCursor:816-870，blink=false 版：常亮）。
class RevealCursor extends StatelessWidget {
  const RevealCursor({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox(
        width: 7,
        height: 16,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}
