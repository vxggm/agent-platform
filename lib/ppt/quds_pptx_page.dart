import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

import 'md_deck.dart';
import 'pptx_writer.dart';

class QudsPptxPage extends StatefulWidget {
  const QudsPptxPage({super.key, required this.bytes, required this.title,
    required this.directory, this.preview = false, this.initialPage = 0,
    this.legacyDeck});

  final Uint8List bytes;
  final String title;
  final Directory directory;
  final bool preview;
  final int initialPage;
  final Deck? legacyDeck;

  factory QudsPptxPage.fromDeck(Deck deck, {
    required Directory directory,
    required String Function(String) resolveImage,
    int initialPage = 0,
  }) => QudsPptxPage(
    bytes: PptxWriter(deck, resolveImage: resolveImage).build().bytes,
    title: deck.name,
    directory: directory,
    preview: true,
    initialPage: initialPage,
    legacyDeck: deck,
  );

  static Future<Directory> keepOriginal(String workspace, Uint8List bytes, {bool encrypted = false}) async {
    final root = Directory('$workspace/ppt/imports').absolute;
    await root.create(recursive: true);
    final dir = await root.createTemp('deck-');
    await File('${dir.path}/original.pptx${encrypted ? '.enc' : ''}').writeAsBytes(bytes);
    return dir;
  }


  @override
  State<QudsPptxPage> createState() => _QudsPptxPageState();
}

class _QudsPptxPageState extends State<QudsPptxPage> {
  SlideEditorController? _controller;
  Object? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    try {
      _controller = SlideEditorController();
      _controller!.loadBytes(widget.bytes);
      if (_controller!.presentation.slides.isEmpty) {
        throw const FormatException('未读取到幻灯片');
      }
      final source = widget.legacyDeck;
      final controller = _controller!;
      if (source != null) {
        for (var i = 0; i < source.slides.length && i < controller.presentation.slides.length; i++) {
          final slide = source.slides[i];
          final output = controller.presentation.slides[i];
          for (final a in slide.anims) {
            final index = slide.boxes.indexWhere((b) => b.id == a.target);
            final name = switch (a.effect) {
              'zoom_in' || 'zoom_out' => 'zoom',
              'wipe_out' => 'disappear',
              _ => a.effect.replaceAllMapped(RegExp('_([a-z])'), (m) => m[1]!.toUpperCase()),
            };
            final preset = PmlAnimPreset.values.where((p) => p.name == name).firstOrNull;
            if (index < 0 || preset == null) continue;
            output.animations.add(PmlShapeAnimation(
              shapeId: index + 2,
              preset: preset,
              durationMs: a.durMs,
              delayMs: a.delayMs,
              order: output.animations.length,
              trigger: switch (a.trigger) {
                'auto' || 'with_prev' => PmlAnimTrigger.withPrevious,
                'after_prev' => PmlAnimTrigger.afterPrevious,
                _ => PmlAnimTrigger.onClick,
              },
              direction: switch (a.dir) {
                'r' => PmlTransitionDir.right,
                'u' => PmlTransitionDir.up,
                'd' => PmlTransitionDir.down,
                _ => PmlTransitionDir.left,
              },
            ));
          }
        }
      }
      if (widget.preview) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) controller.startShow(from: widget.initialPage);
        });
      }

    } catch (error) {
      _controller?.dispose();
      _controller = null;
      _error = error;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _saveCopy(SlideEditorController controller) async {
    setState(() => _saving = true);
    try {
      controller.commitTextEdit();
      final bytes = await controller.saveBytesAsync();
      final editDir = await widget.directory.createTemp('edit-');
      final file = File('${editDir.path}/edited.pptx');
      await file.writeAsBytes(bytes, flush: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已另存：${file.path}')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('另存失败：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (controller != null) ...[
            IconButton(
              tooltip: '从当前页放映',
              onPressed: () => controller.startShow(from: controller.activeSlideIndex),
              icon: const Icon(Icons.play_arrow),
            ),
            IconButton(
              tooltip: '退出放映',
              onPressed: () => controller.endShow(),
              icon: const Icon(Icons.stop_outlined),
            ),
            if (!widget.preview) IconButton(
              tooltip: '另存 PPTX 副本',
              onPressed: _saving ? null : () => _saveCopy(controller),
              icon: const Icon(Icons.save_as_outlined),
            ),
          ],
        ],
      ),
      body: controller == null
          ? Center(child: Text('PPTX 打开失败：$_error'))
          : QudsSlideEditor(controller: controller),
    );
  }
}