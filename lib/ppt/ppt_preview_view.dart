// PPT 画布渲染 + 全屏放映播放器（纯 Flutter，16:9，EMU 坐标按画布宽换算）。
//
// 【换算】画布逻辑宽 W ↔ 12,192,000 EMU；字号 pt → px = pt × W / 960
//   （16:9 页面宽 13.333 英寸 = 960pt）。
// 【动画】AnimBridge.sample 一次性采样整条时间线，Timer 按帧推进；
//   引擎三通道（FFI/spawn/dart）对渲染层透明。
// 【公开件】PptCanvas 供编辑页 / 缩略图条复用；
//   resolveImage 让相对路径图片也能显示（编辑页传工作区根解析）。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'anim_bridge.dart';
import 'md_deck.dart';

const double kPptCanvasEmuW = 12192000;
const double kPptCanvasEmuH = 6858000;

/// 单页画布。nodeStates 为空时渲染静态终态（缩略图/编辑预览共用）。
/// [resolveImage] 可选：把盒子的 imagePath（可能是相对路径）转成可读 File 路径。
class PptCanvas extends StatelessWidget {
  const PptCanvas({
    super.key,
    required this.deck,
    required this.pageIndex,
    this.nodeStates = const {},
    this.resolveImage,
  });

  final Deck deck;
  final int pageIndex;
  final Map<String, dynamic> nodeStates;
  final String? Function(String path)? resolveImage;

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
      final raw = b.imagePath!;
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

/// 全屏放映播放器（现代暗场舞台：大画布 + 页码胶囊 + 底部圆角控制条）。
class PptPreviewView extends StatefulWidget {
  const PptPreviewView({
    super.key,
    required this.deck,
    this.initialPage = 0,
    this.autoplay = false,
    this.showClose = false,
    this.onClose,
    this.resolveImage,
  });

  final Deck deck;
  final int initialPage;
  final bool autoplay;
  final bool showClose;
  final VoidCallback? onClose;
  final String? Function(String path)? resolveImage;

  @override
  State<PptPreviewView> createState() => _PptPreviewViewState();
}

class _PptPreviewViewState extends State<PptPreviewView> {
  late int _page;
  Map<String, dynamic> _states = {};
  bool _playing = false;
  Timer? _timer;
  double _viewScale = 1.0;

  @override
  void initState() {
    super.initState();
    _page = widget.deck.slides.isEmpty
        ? 0
        : widget.initialPage.clamp(0, widget.deck.slides.length - 1);
    if (widget.autoplay) {
      WidgetsBinding.instance.addPostFrameCallback((_) => play());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Slide get _slide => widget.deck.slides[_page];

  void play() {
    if (_playing || widget.deck.slides.isEmpty) return;
    final anims = _slide.anims;
    if (anims.isEmpty) {
      // 无动画页：直接跳下一页（放映语义）
      if (_page < widget.deck.slides.length - 1) {
        setState(() => _page++);
      }
      return;
    }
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

  void _goto(int i) {
    if (i < 0 || i >= widget.deck.slides.length) return;
    _stop();
    setState(() => _page = i);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.deck.slides.isEmpty) {
      return const Center(child: Text('空的演示文稿', style: TextStyle(color: Colors.white70)));
    }
    final engine = AnimBridge.instance.channel == 'dart' ? '兜底引擎' : 'Rust 引擎';
    final size = MediaQuery.of(context).size;
    final landscape = size.width > size.height;
    return Container(
      color: const Color(0xFF0B0C0F),
      child: Column(
        children: [
          // 顶栏：页码胶囊 + 引擎徽标 + 缩放/播放/关闭
          Padding(
            padding: EdgeInsets.fromLTRB(12, landscape ? 2 : 6, 6, 0),
            child: Row(
              children: [
                Container(
                  padding: EdgeInsets.symmetric(horizontal: landscape ? 8 : 10, vertical: landscape ? 2 : 4),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    '${_page + 1} / ${widget.deck.slides.length}',
                    style: TextStyle(
                        fontSize: landscape ? 11 : 12, color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: landscape ? 6 : 8, vertical: landscape ? 2 : 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF66A3FF).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    engine,
                    style: TextStyle(
                        fontSize: landscape ? 9 : 10, color: const Color(0xFF66A3FF), fontWeight: FontWeight.w600),
                  ),
                ),
                const Spacer(),
                _roundBtn(Icons.zoom_out, () {
                  setState(() => _viewScale = (_viewScale / 1.2).clamp(0.5, 3.0));
                }, size: landscape ? 15 : 18, box: landscape ? 28 : 34),
                _roundBtn(Icons.zoom_in, () {
                  setState(() => _viewScale = (_viewScale * 1.2).clamp(0.5, 3.0));
                }, size: landscape ? 15 : 18, box: landscape ? 28 : 34),
                if (widget.showClose)
                  _roundBtn(Icons.close, widget.onClose,
                      size: landscape ? 15 : 18, box: landscape ? 28 : 34),
              ],
            ),
          ),
          // 舞台：大画布（点按播放/翻页，双击复位缩放）
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (_playing) {
                  _stop();
                } else if (_slide.anims.isNotEmpty && _states.isEmpty) {
                  play();
                } else {
                  _goto(_page + 1);
                }
              },
              onDoubleTap: () => setState(() => _viewScale = 1.0),
              onLongPress: () => _goto(_page - 1),
              child: Center(
                child: Transform.scale(
                  scale: _viewScale,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.55),
                              blurRadius: 24,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: PptCanvas(
                          deck: widget.deck,
                          pageIndex: _page,
                          nodeStates: _states,
                          resolveImage: widget.resolveImage,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 底部控制条：上一页 / 播放 / 下一页 + 进度点
          Padding(
            padding: EdgeInsets.fromLTRB(16, landscape ? 0 : 4, 16, landscape ? 4 : 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!landscape)
                  SizedBox(
                    height: 20,
                    child: Center(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < widget.deck.slides.length; i++)
                              GestureDetector(
                                onTap: () => _goto(i),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                                  width: i == _page ? 16 : 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: i == _page
                                        ? const Color(0xFF66A3FF)
                                        : Colors.white.withValues(alpha: 0.25),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (!landscape) const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _roundBtn(Icons.chevron_left, () => _goto(_page - 1),
                        size: landscape ? 20 : 26, box: landscape ? 28 : 34),
                    SizedBox(width: landscape ? 6 : 10),
                    GestureDetector(
                      onTap: _playing ? _stop : play,
                      child: Container(
                        width: landscape ? 34 : 46,
                        height: landscape ? 34 : 46,
                        decoration: BoxDecoration(
                          color: const Color(0xFF66A3FF),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF66A3FF).withValues(alpha: 0.35),
                              blurRadius: 14,
                            ),
                          ],
                        ),
                        child: Icon(
                          _playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                          size: landscape ? 20 : 28,
                          color: const Color(0xFF0B0C0F),
                        ),
                      ),
                    ),
                    SizedBox(width: landscape ? 6 : 10),
                    _roundBtn(Icons.chevron_right, () => _goto(_page + 1),
                        size: landscape ? 20 : 26, box: landscape ? 28 : 34),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _roundBtn(IconData icon, VoidCallback? onTap, {double size = 18, double box = 34}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(99),
      child: Container(
        width: box,
        height: box,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.07),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: size, color: Colors.white70),
      ),
    );
  }
}