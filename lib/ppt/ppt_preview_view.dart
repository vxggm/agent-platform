// PPT 画布渲染 + 动画播放（纯 Flutter，16:9，EMU 坐标按画布宽换算）。
//
// 【换算】画布逻辑宽 W ↔ 12,192,000 EMU；字号 pt → px = pt × W / 960
//   （16:9 页面宽 13.333 英寸 = 960pt）。
// 【动画】AnimBridge.sample 一次性采样整条时间线，Timer 按帧推进；
//   引擎三通道（FFI/spawn/dart）对渲染层透明。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'anim_bridge.dart';
import 'md_deck.dart';

const double kPptCanvasEmuW = 12192000;
const double kPptCanvasEmuH = 6858000;

class PptPreviewView extends StatefulWidget {
  const PptPreviewView({
    super.key,
    required this.deck,
    this.initialPage = 0,
    this.autoplay = false,
    this.showClose = false,
    this.onClose,
  });

  final Deck deck;
  final int initialPage;
  final bool autoplay;
  final bool showClose;
  final VoidCallback? onClose;

  @override
  State<PptPreviewView> createState() => _PptPreviewViewState();
}

class _PptPreviewViewState extends State<PptPreviewView> {
  late int _page = widget.initialPage.clamp(0, widget.deck.slides.length - 1);
  final PageController _pager = PageController(initialPage: _pageClamped());
  Map<String, dynamic> _states = {};
  bool _playing = false;
  Timer? _timer;
  double _viewScale = 1.0;

  static int _pageClamped() => 0;

  @override
  void initState() {
    super.initState();
    _page = widget.initialPage.clamp(0, (widget.deck.slides.length - 1).clamp(0, 1 << 30));
    if (widget.autoplay) {
      WidgetsBinding.instance.addPostFrameCallback((_) => play());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pager.dispose();
    super.dispose();
  }

  Slide get _slide => widget.deck.slides[_page];

  void play() {
    if (_playing || widget.deck.slides.isEmpty) return;
    final anims = _slide.anims;
    if (anims.isEmpty) return;
    final frames = AnimBridge.instance.sample(anims, fps: 60);
    if (frames.isEmpty) return;
    _playing = true;
    var i = 0;
    void tick() {
      if (!mounted || i >= frames.length) {
        _timer?.cancel();
        if (mounted) {
          setState(() {
            _playing = false;
            _states = {};
          });
        }
        return;
      }
      final f = frames[i++];
      setState(() => _states = (f['nodes'] as Map).cast<String, dynamic>());
      // 帧间隔按相邻帧 t 差推进（掉帧时时间仍连续）
      final nextT = i < frames.length ? (frames[i]['t'] as num).toInt() : null;
      final cur = (f['t'] as num).toInt();
      final dt = nextT == null ? 16 : (nextT - cur).clamp(4, 100);
      _timer = Timer(Duration(milliseconds: dt), tick);
    }

    tick();
  }

  void _stop() {
    _timer?.cancel();
    setState(() {
      _playing = false;
      _states = {};
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.deck.slides.isEmpty) {
      return const Center(child: Text('空的演示文稿', style: TextStyle(color: Colors.white70)));
    }
    return Column(
      children: [
        // 顶栏
        Container(
          height: 40,
          color: const Color(0xFF17181C),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Text(
                '第 ${_page + 1} / ${widget.deck.slides.length} 页 · ${AnimBridge.instance.channel == "dart" ? "兜底引擎" : "Rust 引擎"}',
                style: const TextStyle(fontSize: 11, color: Colors.white60),
              ),
              const Spacer(),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _viewScale = (_viewScale * 1.2).clamp(0.5, 3.0)),
                icon: const Icon(Icons.zoom_in, size: 18, color: Colors.white70),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _viewScale = (_viewScale / 1.2).clamp(0.5, 3.0)),
                icon: const Icon(Icons.zoom_out, size: 18, color: Colors.white70),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: _playing ? _stop : play,
                icon: Icon(_playing ? Icons.stop : Icons.play_arrow,
                    size: 20, color: const Color(0xFF66A3FF)),
              ),
              if (widget.showClose)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, size: 18, color: Colors.white70),
                ),
            ],
          ),
        ),
        // 画布（点击播放 / 双击重置缩放）
        Expanded(
          child: Container(
            color: const Color(0xFF0C0D10),
            alignment: Alignment.center,
            child: GestureDetector(
              onDoubleTap: () => setState(() => _viewScale = 1.0),
              onTap: play,
              child: Transform.scale(
                scale: _viewScale,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: _PptCanvas(
                    deck: widget.deck,
                    pageIndex: _page,
                    nodeStates: _states,
                    key: ValueKey('canvas-$_page-${_states.length}-${widget.deck.hashCode}'),
                  ),
                ),
              ),
            ),
          ),
        ),
        // 缩略图轨
        Container(
          height: 72,
          color: const Color(0xFF17181C),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            itemCount: widget.deck.slides.length,
            itemBuilder: (context, i) {
              final sel = i == _page;
              return GestureDetector(
                onTap: () {
                  _stop();
                  _pager.jumpToPage(i);
                  setState(() => _page = i);
                },
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: 92,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: sel ? const Color(0xFF66A3FF) : Colors.white24,
                      width: sel ? 2 : 1,
                    ),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: _PptCanvas(deck: widget.deck, pageIndex: i, nodeStates: const {}),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 单页画布。nodeStates 为空时渲染静态终态（缩略图/编辑预览共用）。
class _PptCanvas extends StatelessWidget {
  const _PptCanvas({
    super.key,
    required this.deck,
    required this.pageIndex,
    required this.nodeStates,
  });

  final Deck deck;
  final int pageIndex;
  final Map<String, dynamic> nodeStates;

  @override
  Widget build(BuildContext context) {
    final slide = deck.slides[pageIndex];
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final k = w / kPptCanvasEmuW; // EMU → 逻辑像素
      return Container(
        color: Color(int.parse('FF${slide.bg}', radix: 16)),
        child: Stack(
          fit: StackFit.expand,
          children: [
            for (final b in slide.boxes) _box(b, k, w),
          ],
        ),
      );
    });
  }

  Widget _box(PptBox b, double k, double canvasW) {
    final st = nodeStates[b.id];
    final hidden = st != null && st['op'] == 'hidden';

    Widget core;
    if (b.kind == 'image' && (b.imagePath?.isNotEmpty ?? false)) {
      final f = File(b.imagePath!);
      core = f.existsSync()
          ? Image.file(f, fit: BoxFit.contain)
          : Container(
              color: Colors.black12,
              alignment: Alignment.center,
              child: const Icon(Icons.broken_image_outlined, size: 20, color: Colors.black38),
            );
    } else {
      final fsPx = b.effectiveFontSize * canvasW / 960.0;
      core = Padding(
        padding: EdgeInsets.all(4 * k * 100),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.topLeft,
          child: Text(
            b.text,
            style: TextStyle(
              fontSize: fsPx,
              height: 1.25,
              color: Color(int.parse('FF${b.color.isEmpty ? "1A1A1A" : b.color}', radix: 16)),
            ),
            textAlign: b.align == 'c' ? TextAlign.center : TextAlign.left,
          ),
        ),
      );
    }

    core = Container(
      alignment: b.align == 'c' ? Alignment.center : Alignment.topLeft,
      child: core,
    );

    // 动画状态包裹（顺序：裁剪 → 平移 → 缩放 → 旋转 → 透明度）
    if (st != null && !hidden) {
      final clipW = (st['clip_w'] as num?)?.toDouble() ?? 1.0;
      if (clipW < 1.0) {
        final dir = st['wipe_dir'] as String? ?? 'r';
        core = ClipRect(
          clipper: _WipeClipper(clipW, dir),
          child: core,
        );
      }
      final tr = st['translate'] as List?;
      if (tr != null) {
        final dx = (tr[0] as num).toDouble() * k;
        final dy = (tr[1] as num).toDouble() * k;
        if (dx != 0 || dy != 0) {
          core = Transform.translate(offset: Offset(dx, dy), child: core);
        }
      }
      final sc = (st['scale'] as num?)?.toDouble() ?? 1.0;
      if (sc != 1.0) {
        core = Transform.scale(scale: sc, child: core);
      }
      final rot = (st['rotate'] as num?)?.toDouble() ?? 0.0;
      if (rot != 0.0) {
        core = Transform.rotate(angle: rot * 3.141592653589793 / 180, child: core);
      }
    }

    return Positioned(
      left: b.x * k,
      top: b.y * k,
      width: b.w * k,
      height: b.h * k,
      child: hidden ? const SizedBox.shrink() : Opacity(
        opacity: st == null ? 1.0 : ((st['alpha'] as num?)?.toDouble() ?? 1.0),
        child: core,
      ),
    );
  }
}

/// wipe 效果的水平裁剪（方向：r 从左往右揭示；l 反向；u/d 简化为横向处理）。
class _WipeClipper extends CustomClipper<Rect> {
  _WipeClipper(this.p, this.dir);
  final double p;
  final String dir;

  @override
  Rect getClip(Size size) {
    final w = size.width * p;
    if (dir == 'l') {
      return Rect.fromLTWH(size.width - w, 0, w, size.height);
    }
    return Rect.fromLTWH(0, 0, w, size.height);
  }

  @override
  bool shouldReclip(_WipeClipper old) => old.p != p || old.dir != dir;
}