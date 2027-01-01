import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workspace2/ppt/md_deck.dart';
import 'package:workspace2/ppt/ppt_edit_canvas.dart';
import 'package:workspace2/ppt/ppt_edit_geometry.dart';
import 'package:workspace2/ppt/ppt_templates.dart';
import 'package:workspace2/ppt/ppt_text_layout.dart';

void main() {
  const canvas = Size(400, 225);
  const rect = Rect.fromLTWH(20, 20, 120, 60);
  final drag = PptEditDrag.resize(rect, rect.bottomRight);

  test('left and up each shrink; aspect ratio and anchor remain fixed', () {
    for (final offset in [const Offset(-24, 0), const Offset(0, -24)]) {
      final out = drag.rectAt(rect.bottomRight + offset, canvas);
      expect(out.width, lessThan(rect.width));
      expect(out.width / out.height, closeTo(2, 0.00001));
      expect(out.topLeft, rect.topLeft);
    }
  });

  test('pointer reversal is stable after clamping against a slide edge', () {
    final capped = drag.rectAt(const Offset(1000, 1000), canvas);
    expect(capped.right, lessThanOrEqualTo(canvas.width));
    expect(capped.bottom, lessThanOrEqualTo(canvas.height));
    expect(drag.rectAt(rect.bottomRight, canvas), rect);
    expect(
      pptResizeTarget(Rect.fromLTWH(300, 180, 100, 45), canvas),
      const Rect.fromLTWH(356, 181, 44, 44),
    );
  });

  test('editable Markdown round-trips position, dimensions, text and animation IDs', () {
    final source = Deck(
      slides: [
        Slide(
          bg: '0F4C81',
          boxes: [
            PptBox(
              id: 'box9',
              kind: 'text',
              text: '第一行\n---\n```\n第二行',
              x: -124.5,
              y: 256.25,
              w: 6000000,
              h: 1230000,
              fontSize: 33.5,
              align: 'r',
              color: 'FFEEDD',
            ),
            PptBox(
              id: 'box4',
              kind: 'image',
              imagePath: 'ppt/assets/相片.png',
              w: 5000000,
              h: 2500000,
            ),
          ],
          anims: [
            AnimSpec(target: 'box9'),
            AnimSpec(target: 'box4', effect: 'pulse'),
          ],
        ),
        Slide(),
      ],
    );
    final markdown = serializeDeck(source);
    final restored = parseDeck(markdown);
    expect(restored.slides, hasLength(2));
    expect(restored.slides.last.boxes, isEmpty);
    expect(restored.slides.first.anims.map((a) => a.target), ['box9', 'box4']);
    expect(serializeDeck(restored), markdown);
  });

  test('legacy templates keep page and element IDs', () {
    final template = pptTemplates.first.files['ppt/business.deck.md']!;
    final old = parseDeck(template.replaceAll('\n', '\r\n'));
    expect(old.slides, hasLength(6));
    expect(old.slides.first.boxes.map((b) => b.id), ['box1', 'box2']);
    expect(old.slides.first.anims, hasLength(2));
    expect(serializeDeck(parseDeck(serializeDeck(old))), serializeDeck(old));
  });

  testWidgets(
    'resize preview follows the touch and commits only on pointer up',
    (tester) async {
      final image = PptBox(
        id: 'box1',
        kind: 'image',
        imagePath: '/missing.png',
        x: 609600,
        y: 609600,
        w: 3657600,
        h: 1828800,
      );
      final slide = Slide(boxes: [image]);
      final originalWidth = image.w;
      var commits = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 400,
              height: 225,
              child: PptEditCanvas(
                slide: slide,
                resolveImage: (path) => path,
                selectedId: image.id,
                onSelect: (_) {},
                onChanged: () => commits++,
              ),
            ),
          ),
        ),
      );
      final handle = find.byKey(const ValueKey('ppt-image-resize'));
      final before = tester.getCenter(handle);
      final first = await tester.startGesture(before);
      await first.moveBy(const Offset(-24, 0));
      await first.moveBy(const Offset(-24, 0));
      await tester.pump();
      expect(tester.getCenter(handle).dx, lessThan(before.dx));
      expect(image.w, originalWidth);
      expect(commits, 0);
      await first.cancel();
      await tester.pump();
      expect(tester.getCenter(handle), before);
      expect(image.w, originalWidth);

      final second = await tester.startGesture(before);
      await second.moveBy(const Offset(0, -24));
      await second.moveBy(const Offset(0, -24));
      await tester.pump();
      await second.up();
      await tester.pump();
      expect(image.w, lessThan(originalWidth));
      expect(image.w / image.h, closeTo(2, 0.00001));
      expect(commits, 1);
    },
  );

  testWidgets(
    'larger type is rendered at its actual point size and gets layout space',
    (tester) async {
      final box = PptBox(
        id: 'box2',
        kind: 'text',
        text: 'An example with a wrapped title',
        w: 1800000,
        h: 240000,
        fontSize: 32,
      );
      final oldHeight = box.h;
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              context = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      growPptTextFrame(box, context);
      expect(box.h, greaterThan(oldHeight));
      expect(PptTextLayout(box, 480, context).style.fontSize, 16);
    },
  );
}
