// PPT 画布渲染 + 全屏放映播放器（纯 Flutter，16:9，EMU 坐标按画布宽换算）。
//
// 【换算】画布逻辑宽 W ↔ 12,192,000 EMU；字号 pt → px = pt × W / 960
//   （16:9 页面宽 13.333 英寸 = 960pt）。
// 【公开件】
//   · PptBoxView：单盒子渲染（编辑画布 / 放映画布 / 缩略图共用）
//   · PptCanvas：整页静态画布
//   · 放映由 Quds 负责；此文件只用于 Markdown 编辑画布与缩略图。
import 'dart:io';

import 'package:flutter/material.dart';

import 'md_deck.dart';
import 'ppt_text_layout.dart';

/// 单个盒子的视觉内容（不含 Positioned）。
/// [editing] 控制是否显示空文本占位符。
class PptBoxView extends StatelessWidget {
  const PptBoxView({
    super.key,
    required this.box,
    required this.canvasWidth,
    this.resolveImage,
    this.editing = false,
  });

  final PptBox box;
  final double canvasWidth;
  final String? Function(String path)? resolveImage;
  final bool editing;

  @override
  Widget build(BuildContext context) {
    Widget core;
    if (box.kind == 'image' && (box.imagePath?.isNotEmpty ?? false)) {
      final raw = box.imagePath!;
      final resolved = resolveImage?.call(raw) ?? raw;
      final f = File(resolved);
      core = f.existsSync()
          ? Image.file(f, fit: BoxFit.contain, gaplessPlayback: true)
          : Container(
              color: Colors.black12,
              alignment: Alignment.center,
              child: const Icon(Icons.broken_image_outlined, size: 20, color: Colors.black38),
            );
    } else {
      core = PptTextLayout(box, canvasWidth, context).render(showPlaceholder: editing);
    }

    return core;
  }
}

/// 单页画布。[nodeStates] 为空时渲染静态终态（缩略图/编辑预览共用）。
class PptCanvas extends StatelessWidget {
  const PptCanvas({
    super.key,
    required this.deck,
    required this.pageIndex,
    this.resolveImage,
  });

  final Deck deck;
  final int pageIndex;
  final String? Function(String path)? resolveImage;

  @override
  Widget build(BuildContext context) {
    final slide = deck.slides[pageIndex];
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final k = w / kPptCanvasEmuW;
      return Container(
        color: Color(int.parse('FF${slide.bg}', radix: 16)),
        child: Stack(
          fit: StackFit.expand,
          children: [
            for (final b in slide.boxes)
              Positioned(
                left: b.x * k,
                top: b.y * k,
                width: b.w * k,
                height: b.h * k,
                child: PptBoxView(
                  box: b,
                  canvasWidth: w,
                  resolveImage: resolveImage,
                ),
              ),
          ],
        ),
      );
    });
  }
}
