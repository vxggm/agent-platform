import 'dart:isolate';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';

Future<Map<String, Object>> inspectPptxCompatibility(Uint8List bytes) async {
  try {
    return await Isolate.run(() => _inspect(bytes));
  } catch (error) {
    return {'engine': 'quds', 'ok': false, 'error': '${error.runtimeType}'};
  }
}

Map<String, Object> _inspect(Uint8List bytes) {
  final presentation = SlideDeserializer().read(OpcPackage.openBytes(bytes));
  return {
    'engine': 'quds',
    'ok': presentation.slides.isNotEmpty,
    'slide_count': presentation.slides.length,
    'slides': [
      for (final slide in presentation.slides)
        {
          'shape_count': slide.shapes.length,
          'boxes': [
            for (final shape in slide.shapes)
              {
                'id': 'box${shape.id}',
                'kind': shape.preset.name,
                'text': shape.text,
                'font_size_pt': shape.fontSizePt,
              },
          ],
          'anims': [
            for (final animation in slide.animations)
              {
                'target': 'box${animation.shapeId}',
                'effect': animation.preset.name,
                'trigger': animation.trigger.name,
                'dur_ms': animation.durationMs,
                'delay_ms': animation.delayMs,
              },
          ],
        },
    ],
  };
}
