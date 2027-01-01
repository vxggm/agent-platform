import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'md_deck.dart';

const pptReferenceWidth = 960.0;
const pptTextPadding = 2.0; // At the reference width, in logical pixels.

/// Shared typography for the canvas, selection geometry and the inline editor.
class PptTextLayout {
  PptTextLayout(this.box, this.canvasWidth, BuildContext context)
    : baseStyle = DefaultTextStyle.of(context).style,
      direction = Directionality.of(context);

  final PptBox box;
  final double canvasWidth;
  final TextStyle baseStyle;
  final TextDirection direction;

  String get text => box.text.isEmpty ? '双击输入文字' : box.text;
  double get padding => pptTextPadding * canvasWidth / pptReferenceWidth;
  TextStyle get style => baseStyle.copyWith(
    fontSize: box.effectiveFontSize * canvasWidth / pptReferenceWidth,
    height: 1.25,
    color: Color(
      int.parse('FF${box.color.isEmpty ? '1A1A1A' : box.color}', radix: 16),
    ),
  );
  TextAlign get textAlign => switch (box.align) {
    'c' => TextAlign.center,
    'r' => TextAlign.right,
    _ => TextAlign.left,
  };
  Alignment get alignment => switch (box.align) {
    'c' => Alignment.topCenter,
    'r' => Alignment.topRight,
    _ => Alignment.topLeft,
  };

  Size measure(double frameWidth) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textAlign: textAlign,
      textWidthBasis: TextWidthBasis.longestLine,
    )..layout(maxWidth: math.max(0.0, frameWidth - 2 * padding));
    final size = painter.size;
    painter.dispose();
    return size;
  }

  Rect contentRect(Rect frame) {
    final inner = frame.deflate(math.min(padding, frame.shortestSide / 2));
    final measured = measure(frame.width);
    final size = Size(
      math.min(inner.width, measured.width),
      math.min(inner.height, measured.height),
    );
    return alignment.inscribe(size, inner);
  }

  Widget render({required bool showPlaceholder}) => ClipRect(
    child: Padding(
      padding: EdgeInsets.all(padding),
      child: Align(
        alignment: alignment,
        child: RichText(
          text: TextSpan(text: showPlaceholder ? text : box.text, style: style),
          textDirection: direction,
          textAlign: textAlign,
          textWidthBasis: TextWidthBasis.longestLine,
          overflow: TextOverflow.clip,
        ),
      ),
    ),
  );
}

/// Growing text gets real layout space; it is never visually scaled down to
/// conceal overflow. Stop expansion at the bottom of the slide.
void growPptTextFrame(PptBox box, BuildContext context) {
  const k = pptReferenceWidth / kPptCanvasEmuW;
  final layout = PptTextLayout(box, pptReferenceWidth, context);
  final required = (layout.measure(box.w * k).height + 2 * layout.padding) / k;
  box.h = math.max(box.h, math.min(required, kPptCanvasEmuH - box.y));
}
