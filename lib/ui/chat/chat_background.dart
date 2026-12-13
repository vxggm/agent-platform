// 对话页动态/图片/视频背景 —— 照一代 ChatBackground.kt 平移到 Flutter。
//
// 【真源】/storage/emulated/0/新项目Agent 更换后端版/app/src/main/java/
//   com/agentpad/workspace/ui/ChatBackground.kt
//   一代是 Canvas + infiniteRepeatable 画 5 种背景 + VideoView 铺满；
//   Flutter 用 CustomPainter + AnimationController 等价实现，video 用 video_player。
// 【原则】零外部二进制、纯 Dart 绘制；视频用已在 pubspec 的 video_player。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show AndroidView, StandardMessageCodec;
import 'package:video_player/video_player.dart';

import '../../theme/theme_store.dart';

/// 背景类型。
enum ChatBackgroundType { none, image, animated, video }

/// 背景配置（存 SharedPreferences，照一代 ChatBackgroundStore.Config）。
class ChatBackgroundConfig {
  const ChatBackgroundConfig({
    this.type = ChatBackgroundType.none,
    this.imagePath = '',
    this.animatedId = 'aurora',
    this.videoPath = '',
    this.videoVolume = 0,
    this.speed = 1.0,
    this.dim = 0.0,
  });

  final ChatBackgroundType type;
  final String imagePath;
  final String animatedId;
  final String videoPath;
  final int videoVolume; // 0..100
  final double speed;
  final double dim; // 0..1 压暗遮罩

  ChatBackgroundConfig copyWith({
    ChatBackgroundType? type,
    String? imagePath,
    String? animatedId,
    String? videoPath,
    int? videoVolume,
    double? speed,
    double? dim,
  }) => ChatBackgroundConfig(
    type: type ?? this.type,
    imagePath: imagePath ?? this.imagePath,
    animatedId: animatedId ?? this.animatedId,
    videoPath: videoPath ?? this.videoPath,
    videoVolume: videoVolume ?? this.videoVolume,
    speed: speed ?? this.speed,
    dim: dim ?? this.dim,
  );
}

/// 动态背景清单（照一代 AnimatedBackgrounds.ALL）。
const List<(String, String, String)> kAnimatedBackgrounds = [
  ('aurora', '极光', '缓慢流动的彩色光晕'),
  ('mesh', '星云', '多层渐变缓慢漂移'),
  ('waves', '波纹', '同心圆呼吸扩散'),
  ('grid', '网格', '透视网格向前推进'),
  ('orbs', '浮球', '彩色光球环绕游动'),
];

/// 对话页背景层：类型 → 底图 → 压暗遮罩。
class ChatBackgroundView extends StatefulWidget {
  const ChatBackgroundView({super.key, required this.config});
  final ChatBackgroundConfig config;

  @override
  State<ChatBackgroundView> createState() => _ChatBackgroundViewState();
}

class _ChatBackgroundViewState extends State<ChatBackgroundView>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  VideoPlayerController? _video;

  /// 是否用原生 VideoView 播背景（仅 Android）。
  /// Android 上 video_player(ExoPlayer) 真机初始化一直失败，改走编译进 APK 的原生 VideoView；
  /// 其它平台没有这个 PlatformView，继续用 video_player。
  bool get _useNativeVideo =>
      !kIsWeb && Platform.isAndroid;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  )..repeat();

  @override
  void initState() {
    super.initState();
    // 【2026-12-12 补全 A 方案】照一代 DisposableEffect 的生命周期监听：
    //   ON_PAUSE/STOP → pause，ON_RESUME → start。
    //   没有它，切后台再回来视频会停在最后一帧（这就是"无效"的一半）。
    WidgetsBinding.instance.addObserver(this);
    // 【2026-12-13】初始化视频 controller 归位到这里。
    //   原来靠 didChangeDependencies 做首次同步，但键盘起落触发的 resize
    //   也会走 didChangeDependencies，导致视频被反复重建。现在首次初始化放 initState，
    //   didChangeDependencies 只留 super，键盘起落不再重建视频。
    _syncVideo();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final v = _video;
    if (v == null || !v.value.isInitialized) return;
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        if (v.value.isPlaying) v.pause();
        break;
      case AppLifecycleState.resumed:
        // 只在仍是视频背景时恢复，避免切到别的类型又把已 dispose 的拉起来
        if (widget.config.type == ChatBackgroundType.video && !v.value.isPlaying) {
          v.play();
        }
        break;
      case AppLifecycleState.inactive:
        break;
    }
  }

  // 【2026-12-13 修「键盘起落视频背景重新加载」】
  //   原来这里无条件 _syncVideo()：键盘弹出/收起会触发视口 resize →
  //   didChangeDependencies → _syncVideo → AndroidView 重建 → 视频重新 prepare。
  //   initState 已经同步过一次，config 变化由 didUpdateWidget 处理，这里不需要再动。
  //   super 仍要调，保持 InheritedWidget 依赖注册正常。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 不再调 _syncVideo()：键盘 resize 不该重建视频。
  }

  @override
  void didUpdateWidget(covariant ChatBackgroundView old) {
    super.didUpdateWidget(old);
    // 【2026-12-12 修「视频背景无效」】原来只比 videoPath：从「无背景」
    //   切到「视频」时 path 没变（早就选好了）→ 不重建 → 永远黑屏。
    //   现在 type 变化也要重建。
    if (old.config.type != widget.config.type ||
        old.config.videoPath != widget.config.videoPath) {
      // 换了视频/背景类型：先销毁旧的再重建，否则旧 controller 会挡住新视频。
      _video?.dispose();
      _video = null;
      _syncVideo();
    }
    _applyVolume();
  }

  void _syncVideo() {
    final path = widget.config.videoPath;
    // Android 走原生 VideoView，不初始化 video_player。
    if (_useNativeVideo) {
      _video?.dispose();
      _video = null;
      return;
    }
    if (widget.config.type != ChatBackgroundType.video || path.isEmpty) {
      _video?.dispose();
      _video = null;
      return;
    }
    if (_video != null) return;
    // 【桌面端兼容】file_selector 在 Android/iOS/Windows/macOS/Linux 都返回本地路径；
    //   只有 http(s) 才走 networkUrl，否则一律 .file —— 桌面端 Uri.parse(本地路径)
    //   会因为没有 scheme 直接抛错，这就是必须分流的原因。
    final isNet = path.startsWith('http://') || path.startsWith('https://');
    final VideoPlayerController c = isNet
        ? VideoPlayerController.networkUrl(Uri.parse(path))
        : VideoPlayerController.file(File(path));
    c
      ..initialize().then((_) {
        if (!mounted) return;
        setState(() {});
        c.setLooping(true);
        c.play();
      }).catchError((_) {});
    _video = c;
    _applyVolume();
  }

  void _applyVolume() {
    final v = (widget.config.videoVolume / 100).clamp(0.0, 1.0);
    _video?.setVolume(v);
  }

  /// 图片背景：本地路径走 Image.file（桌面/移动都返回本地路径），
  /// 只有 http(s) 才走 Image.network。桌面端 Uri.parse(本地路径) 会崩，必须分流。
  Widget _buildImage(String path) {
    final isNet = path.startsWith('http://') || path.startsWith('https://');
    final Widget img = isNet
        ? Image.network(path, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const SizedBox.shrink())
        : Image.file(File(path), fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const SizedBox.shrink());
    return img;
  }

  /// 视频背景：Android 走原生 VideoView（真机唯一能播的路），其它平台继续 video_player。
  Widget _buildVideo(String path) {
    if (path.isEmpty) return const SizedBox.shrink();
    if (_useNativeVideo) {
      return SizedBox.expand(
        // 【2026-12-13】固定 key：键盘起落 resize 时保持 PlatformView 身份稳定，
        //   避免 AndroidView 被 dispose/重建导致视频重新 prepare。
        child: AndroidView(
          key: const ValueKey('chat-bg-video'),
          viewType: 'videoBackground',
          creationParams: {
            'path': path,
            'volume': widget.config.videoVolume,
          },
          creationParamsCodec: const StandardMessageCodec(),
        ),
      );
    }
    // 桌面/iOS：video_player 本来就能用。
    if (_video != null && _video!.value.isInitialized) {
      return SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: _video!.value.size.width,
            height: _video!.value.size.height,
            child: VideoPlayer(_video!),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _video?.dispose();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;
    // 【关键】无背景时直接返回空，让 Scaffold 自己的 backgroundColor 生效。
    // 之前这里铺了一层 AColors.paper + 默认 25% 黑遮罩，深色模式下就是
    // 「墨镜滤镜」的根因 —— 主人看到的黑层就是它。
    if (cfg.type == ChatBackgroundType.none) {
      return const SizedBox.expand();
    }

    // 有背景内容才铺底 + 画内容 + 叠遮罩。
    final bg = AColors.paper;
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Container(color: bg),
          switch (cfg.type) {
            ChatBackgroundType.image => cfg.imagePath.isEmpty
                ? const SizedBox.shrink()
                : _buildImage(cfg.imagePath),
            ChatBackgroundType.video => _buildVideo(cfg.videoPath),
            ChatBackgroundType.animated => AnimatedBuilder(
                animation: _anim,
                builder: (_, __) => CustomPaint(
                  painter: _AnimatedBgPainter(
                    t: _anim.value,
                    id: cfg.animatedId,
                    speed: cfg.speed,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ChatBackgroundType.none => const SizedBox.shrink(),
          },
          if (cfg.dim > 0)
            Container(color: Colors.black.withValues(alpha: cfg.dim.clamp(0.0, 0.85))),
        ],
      ),
    );
  }
}

/// 五种动态背景的实际绘制（照一代 Aurora/Mesh/Waves/Grid/Orbs）。
class _AnimatedBgPainter extends CustomPainter {
  const _AnimatedBgPainter({
    required this.t,
    required this.id,
    required this.speed,
  });

  final double t;
  final String id;
  final double speed;

  @override
  void paint(Canvas canvas, Size size) {
    final s = speed.clamp(0.2, 3.0);
    final tt = t * s;
    switch (id) {
      case 'mesh':
        _mesh(canvas, size, tt);
      case 'waves':
        _waves(canvas, size, tt);
      case 'grid':
        _grid(canvas, size, tt);
      case 'orbs':
        _orbs(canvas, size, tt);
      default:
        _aurora(canvas, size, tt);
    }
  }

  static const _accent = Color(0xFF7C6BFF);
  static const _violet = Color(0xFFB06BFF);
  static const _teal = Color(0xFF3FD0C9);
  static const _pink = Color(0xFFFF6BA8);
  static const _amber = Color(0xFFFFC36B);

  void _blob(Canvas c, double cx, double cy, Color color, double alpha, double r) {
    c.drawCircle(
      Offset(cx, cy), r,
      Paint()..shader = RadialGradient(
        // 【不发灰关键】终点不能用 Colors.transparent（那是黑色透明），
        // 否则插值会经过黑色，叠在白底上就是灰蒙蒙。用同色 alpha=0。
        colors: [color.withValues(alpha: alpha), color.withValues(alpha: 0)],
        center: Alignment.center,
      ).createShader(Rect.fromCircle(center: Offset(cx, cy), radius: r)),
    );
  }

  void _aurora(Canvas c, Size size, double tt) {
    final w = size.width, h = size.height, r = w * 0.9;
    final a1 = (math.sin(tt * 2 * math.pi) * 0.5 + 0.5);
    final a2 = (math.cos(tt * 2 * math.pi) * 0.5 + 0.5);
    final a3 = (math.sin(tt * 2 * math.pi + 1.5) * 0.5 + 0.5);
    _blob(c, w * (0.15 + 0.35 * a1), h * (0.18 + 0.12 * a2), _accent, 0.32, r);
    _blob(c, w * (0.85 - 0.30 * a2), h * (0.30 + 0.18 * a3), _violet, 0.26, r * 0.9);
    _blob(c, w * (0.45 + 0.25 * a3), h * (0.85 - 0.20 * a1), _teal, 0.22, r * 0.8);
  }

  void _mesh(Canvas c, Size size, double tt) {
    final shift = tt * 2 * math.pi;
    // LinearGradient.begin/end 要 AlignmentGeometry（-1..1），不是像素 Offset。
    // 把一代的 0..1 位置换算到 -1..1。
    final start = Alignment(
      (0.4 * math.cos(shift)),
      (-0.6 + 0.6 * math.sin(shift)),
    );
    final end = Alignment(
      (-0.4 * math.cos(shift)),
      (0.6 - 0.6 * math.sin(shift)),
    );
    c.drawRect(
      Offset.zero & size,
      Paint()..shader = LinearGradient(
        colors: [
          _accent.withValues(alpha: 0.30),
          _pink.withValues(alpha: 0.22),
          _amber.withValues(alpha: 0.20),
          _accent.withValues(alpha: 0.30),
        ],
        begin: start,
        end: end,
      ).createShader(Offset.zero & size),
    );
  }

  void _waves(Canvas c, Size size, double tt) {
    final cx = size.width / 2, cy = size.height * 0.42;
    final maxR = size.width * 0.85;
    for (var i = 0; i < 3; i++) {
      final phase = (tt + i / 3) % 1;
      c.drawCircle(
        Offset(cx, cy), maxR * phase,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = _accent.withValues(alpha: (1 - phase) * 0.22),
      );
    }
  }

  void _grid(Canvas c, Size size, double tt) {
    final w = size.width, h = size.height, horizon = h * 0.35;
    final line = Paint()
      ..color = _accent.withValues(alpha: 0.10)
      ..strokeWidth = 1.2;
    const rows = 12;
    for (var i = 0; i < rows; i++) {
      final phase = ((i / rows) + tt) % 1;
      final y = horizon + (h - horizon) * (phase * phase);
      c.drawLine(Offset(0, y), Offset(w, y), line);
    }
    const cols = 11;
    for (var i = 0; i <= cols; i++) {
      final fx = i / cols;
      final bottomX = w * (fx * 1.6 - 0.3);
      final topX = w * 0.5 + (bottomX - w * 0.5) * 0.12;
      c.drawLine(Offset(topX, horizon), Offset(bottomX, h), line);
    }
  }

  void _orbs(Canvas c, Size size, double tt) {
    final colors = [_accent, _violet, _teal, _pink, _amber];
    final w = size.width, h = size.height, angle = tt * 2 * math.pi;
    for (var i = 0; i < colors.length; i++) {
      final phase = angle + i * (2 * math.pi / colors.length);
      final rx = w * (0.28 + 0.06 * (i % 4));
      final ry = h * (0.20 + 0.04 * (i % 3));
      final cx = w / 2 + rx * math.cos(phase);
      final cy = h / 2 + ry * math.sin(phase * 0.8);
      final r = w * (0.13 + 0.02 * (i % 3));
      _blob(c, cx, cy, colors[i], 0.26, r);
    }
  }

  @override
  bool shouldRepaint(covariant _AnimatedBgPainter old) =>
      old.t != t || old.id != id || old.speed != speed;
}