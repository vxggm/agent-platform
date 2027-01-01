import 'dart:math' as math;
import 'dart:ui';

/// One drag in canvas-local logical pixels. The start geometry is immutable;
/// both the preview and the final edit come from the same pointer displacement.
class PptEditDrag {
  const PptEditDrag.move(this.startRect, this.startPointer) : resizing = false;

  const PptEditDrag.resize(this.startRect, this.startPointer) : resizing = true;

  final Rect startRect;
  final Offset startPointer;
  final bool resizing;

  Rect rectAt(Offset pointer, Size canvas) {
    final delta = pointer - startPointer;
    if (!resizing) {
      // Keep at least a strip reachable when moving an oversized element.
      // Existing off-page objects can still be moved smoothly back in.
      final x = _moveAxis(
        startRect.left,
        startRect.width,
        canvas.width,
        delta.dx,
      );
      final y = _moveAxis(
        startRect.top,
        startRect.height,
        canvas.height,
        delta.dy,
      );
      return Rect.fromLTWH(x, y, startRect.width, startRect.height);
    }

    final diagonal = startRect.bottomRight - startRect.topLeft;
    if (diagonal.distanceSquared == 0) return startRect;
    // Project the pointer movement onto the diagonal. Moving toward the anchor
    // shrinks the image on either axis; x and y never compete against each other.
    final projected =
        (delta.dx * diagonal.dx + delta.dy * diagonal.dy) /
        diagonal.distanceSquared;
    final longestSide = math.max(startRect.width, startRect.height);
    final minScale = math.min(1.0, 24.0 / longestSide);
    final fit = math.min(
      (canvas.width - startRect.left) / startRect.width,
      (canvas.height - startRect.top) / startRect.height,
    );
    final scale = (1 + projected).clamp(minScale, math.max(1.0, fit));
    return Rect.fromLTWH(
      startRect.left,
      startRect.top,
      startRect.width * scale,
      startRect.height * scale,
    );
  }

  static double _moveAxis(
    double start,
    double length,
    double extent,
    double delta,
  ) {
    final reachable = math.min(24.0, math.min(length, extent));
    return (start + delta)
        .clamp(
          math.min(start, reachable - length),
          math.max(start, extent - reachable),
        )
        .toDouble();
  }
}

/// Keep the *whole* target within the stage, even when the image touches an
/// edge. The drawn knob may stay small without shrinking the touch target.
Rect pptResizeTarget(Rect image, Size canvas) {
  final width = math.min(44.0, canvas.width);
  final height = math.min(44.0, canvas.height);
  final origin = image.bottomRight + const Offset(8, 8);
  return Rect.fromLTWH(
    (origin.dx - width / 2).clamp(0.0, canvas.width - width).toDouble(),
    (origin.dy - height / 2).clamp(0.0, canvas.height - height).toDouble(),
    width,
    height,
  );
}
