// 动画引擎桥接：三通道采样
//   1. Android：dart:ffi 直连 libppt_engine.so（ppt_sample / ppt_free_result）
//   2. 桌面：spawn 主程序同目录的 ppt_engine 可执行（文件参数模式，见 run_cli）
//   3. 兜底：纯 Dart 采样器（效果子集，保证任何环境都能演）
// 引擎失效自动降级，UI 层无感。channel 供诊断显示当前通道。
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' show Directory, File, Platform, Process;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:ffi/ffi.dart';

import 'md_deck.dart';

typedef _SampleNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _SampleDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _FreeNative = ffi.Void Function(ffi.Pointer<Utf8>);
typedef _FreeDart = void Function(ffi.Pointer<Utf8>);

class AnimBridge {
  AnimBridge._() {
    _init();
  }
  static final AnimBridge instance = AnimBridge._();

  /// 'ffi' / 'spawn' / 'dart' —— 当前生效通道。
  String channel = 'dart';
  bool get engineActive => channel != 'dart';

  ffi.DynamicLibrary? _lib;
  _SampleDart? _sampleFn;
  _FreeDart? _freeFn;

  void _init() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        _lib = ffi.DynamicLibrary.open('libppt_engine.so');
        _sampleFn = _lib!
            .lookup<ffi.NativeFunction<_SampleNative>>('ppt_sample')
            .asFunction();
        _freeFn = _lib!
            .lookup<ffi.NativeFunction<_FreeNative>>('ppt_free_result')
            .asFunction();
        channel = 'ffi';
      } catch (_) {
        channel = 'dart';
      }
    } else if (!kIsWebLike) {
      // 桌面通道在首次采样时懒启动（进程要等 stdin）
      channel = 'spawn';
    }
  }

  static bool get kIsWebLike => identical(0, 0.0);

  /// 主入口：采样一条时间线，返回逐帧节点状态。
  /// frames[i] = {'t': ms, 'nodes': {target: {op,alpha,translate,scale,rotate,clip_w,...}}}
  List<Map<String, dynamic>> sample(
    List<AnimSpec> anims, {
    int fps = 60,
    int? durationMs,
  }) {
    final req = jsonEncode({
      'timeline': {'anims': anims.map(_animToJson).toList()},
      'fps': fps,
      'duration_ms': durationMs ?? 0,
    });
    if (channel == 'ffi') {
      final r = _ffiSample(req);
      if (r != null) return r;
      channel = 'dart'; // 引擎崩了就永久降级，不再反复试
    }
    if (channel == 'spawn') {
      final r = _spawnSample(req);
      if (r != null) return r;
      channel = 'dart';
    }
    return dartSample(anims, fps: fps, durationMs: durationMs);
  }

  List<Map<String, dynamic>>? _ffiSample(String req) {
    try {
      final p = req.toNativeUtf8();
      final out = _sampleFn!(p);
      final s = out.toDartString();
      _freeFn!(out);
      malloc.free(p);
      final decoded = jsonDecode(s) as Map<String, dynamic>;
      if (decoded['ok'] != true) return null;
      return (decoded['frames'] as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return null;
    }
  }

  List<Map<String, dynamic>>? _spawnSample(String req) {
    try {
      final exe = _desktopEnginePath();
      if (exe == null) return null;
      // 【文件参数模式】Process.runSync 没有 stdin 参数：
      //   请求写临时文件 → ppt_engine <req.json> <out.json> → 读结果删除。
      final dir = Directory.systemTemp.createTempSync('cocoon-ppt-');
      final reqF = File('${dir.path}/req.json');
      final outF = File('${dir.path}/out.json');
      reqF.writeAsStringSync(req);
      try {
        final r = Process.runSync(exe, [reqF.path, outF.path],
            stdoutEncoding: utf8, stderrEncoding: utf8);
        if (r.exitCode != 0) return null;
        if (!outF.existsSync()) return null;
        final s = outF.readAsStringSync().trim();
        if (s.isEmpty) return null;
        final decoded = jsonDecode(s) as Map<String, dynamic>;
        if (decoded['ok'] != true) return null;
        return (decoded['frames'] as List).cast<Map<String, dynamic>>();
      } finally {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    } catch (_) {
      return null;
    }
  }

  /// 桌面引擎可执行文件：与主程序同目录（Flutter bundle 根）。
  ///   linux → ppt_engine；macos（.app 内 Resources 同级）→ ppt_engine；
  ///   windows → ppt_engine.exe。找不到返回 null（走 dart 兜底）。
  static String? _desktopEnginePath() {
    try {
      final exe = Platform.resolvedExecutable;
      final dir = File(exe).parent.path;
      final name = Platform.isWindows ? 'ppt_engine.exe' : 'ppt_engine';
      final p = '$dir/$name';
      final f = File(p);
      if (f.existsSync()) return p;
      // macOS：主程序在 Contents/MacOS/ 下，引擎放 Resources/ 也试一下
      final res = '$dir/../Resources/$name';
      if (File(res).existsSync()) return res;
      return null;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _animToJson(AnimSpec a) => {
        'id': a.target,
        'kind': a.kind,
        'effect': a.effect,
        'trigger': a.trigger,
        'delay_ms': a.delayMs,
        'dur_ms': a.durMs,
        'dir': a.dir,
        'easing': a.easing,
      };

  // ============ 纯 Dart 兜底采样（与 Rust 同语义的子集） ============

  static double _ease(double t, String kind) {
    t = t.clamp(0.0, 1.0);
    switch (kind) {
      case 'linear':
        return t;
      case 'ease_in':
        return t * t;
      case 'ease_in_out':
        return t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) * (-2 * t + 2) / 2;
      case 'ease_out_back':
        const c1 = 1.70158, c3 = 2.70158;
        return 1 + c3 * (t - 1) * (t - 1) * (t - 1) + c1 * (t - 1) * (t - 1);
      case 'bounce':
        const n1 = 7.5625, d1 = 2.75;
        if (t < 1 / d1) return n1 * t * t;
        if (t < 2 / d1) return n1 * (t - 1.5 / d1) * (t - 1.5 / d1) + 0.75;
        if (t < 2.5 / d1) return n1 * (t - 2.25 / d1) * (t - 2.25 / d1) + 0.9375;
        return n1 * (t - 2.625 / d1) * (t - 2.625 / d1) + 0.984375;
      case 'spring':
        if (t == 0 || t == 1) return t;
        return 1 - _exp(-t * 24) * _cos(t * 12.5);
      default: // ease_out
        return 1 - (1 - t) * (1 - t);
    }
  }

  static double _exp(double x) {
    var sum = 1.0, term = 1.0;
    for (var i = 1; i < 12; i++) {
      term *= x / i;
      sum += term;
    }
    return sum;
  }

  static double _cos(double x) {
    x = x % (2 * 3.141592653589793);
    var sum = 1.0, term = 1.0;
    for (var i = 1; i <= 10; i++) {
      term *= -x * x / ((2 * i - 1) * (2 * i));
      sum += term;
    }
    return sum;
  }

  /// 展开时序（与 Rust expand_timeline 同语义）。
  static List<(int, AnimSpec)> expand(List<AnimSpec> anims) {
    final out = <(int, AnimSpec)>[];
    var prevStart = 0, prevEnd = 0;
    for (final a in anims) {
      final base = switch (a.trigger) {
        'auto' => 0,
        'with_prev' => prevStart,
        _ => prevEnd, // after_prev / with_click
      };
      final start = base + a.delayMs;
      out.add((start, a));
      prevStart = start > prevStart ? start : prevStart;
      prevEnd = (start + a.durMs) > prevEnd ? start + a.durMs : prevEnd;
    }
    return out;
  }

  static Map<String, dynamic> _sampleNode(AnimSpec a, double tMs, int startMs) {
    final local = tMs - startMs;
    if (local < 0) {
      return {'op': a.kind == 'entrance' ? 'hidden' : 'draw'};
    }
    final p = _ease(local / a.durMs, a.easing);
    final (dx, dy) = switch (a.dir) {
      'l' => (-1.0, 0.0),
      'r' => (1.0, 0.0),
      'u' => (0.0, -1.0),
      _ => (0.0, 1.0),
    };
    final o = <String, dynamic>{
      'op': 'draw',
      'alpha': 1.0,
      'translate': [0.0, 0.0],
      'scale': 1.0,
      'rotate': 0.0,
      'clip_w': 1.0,
    };
    switch ((a.kind, a.effect)) {
      case ('entrance', 'appear'):
        break;
      case ('entrance', 'fade'):
        o['alpha'] = p;
      case ('entrance', 'fly_in'):
        o['translate'] = [(1 - p) * dx * 1200000.0, (1 - p) * dy * 1200000.0];
      case ('entrance', 'float_in'):
        o['alpha'] = p;
        o['translate'] = [0.0, (1 - p) * 300000.0];
      case ('entrance', 'wipe'):
        o['clip_w'] = p;
        o['wipe_dir'] = a.dir;
      case ('entrance', 'zoom_in'):
        o['scale'] = 0.2 + 0.8 * p;
        o['alpha'] = p;
      case ('entrance', 'zoom_out'):
        o['scale'] = 3.0 - 2 * p;
        o['alpha'] = p;
      case ('entrance', 'bounce'):
        o['scale'] = 0.3 + 0.7 * p;
        o['alpha'] = (p * 3).clamp(0.0, 1.0);
      case ('entrance', 'split'):
        o['split'] = p;
      case ('emphasis', 'pulse'):
        o['scale'] = 1.0 + 0.15 * _sin(p * 3.141592653589793);
      case ('emphasis', 'shake'):
        o['translate'] = [(1 - p) * 80000.0 * _sin(local / 40.0), 0.0];
      case ('emphasis', 'spin'):
        o['rotate'] = p * 360.0;
      case ('emphasis', 'grow_shrink'):
        o['scale'] = 1.0 + 0.25 * _sin(p * 3.141592653589793);
      case ('emphasis', 'flash'):
        o['alpha'] = (p * 6).floor() % 2 == 0 ? 1.0 : 0.25;
      case ('exit', 'fade_out'):
        o['alpha'] = 1.0 - p;
      case ('exit', 'fly_out'):
        o['translate'] = [p * dx * 1200000.0, p * dy * 1200000.0];
      case ('exit', 'shrink'):
        o['scale'] = 1.0 - p;
        o['alpha'] = 1.0 - p;
      case ('exit', 'wipe_out'):
        o['clip_w'] = 1.0 - p;
        o['wipe_dir'] = a.dir;
      case ('motion', 'path_line'):
        o['translate'] = [p * 2000000.0, p * 1000000.0];
      case ('motion', 'path_circle'):
        final ang = p * 2 * 3.141592653589793;
        o['translate'] = [900000.0 * (_cos(ang) - 1), 900000.0 * _sin(ang)];
      case ('motion', 'path_arc'):
        o['translate'] = [
          p * 1500000.0,
          -_sin(p * 3.141592653589793) * 600000.0,
        ];
      default:
        break;
    }
    return o;
  }

  static double _sin(double x) => _cos(x - 3.141592653589793 / 2);

  /// 兜底采样主函数（通道=dart 时由 sample 调用）。
  List<Map<String, dynamic>> dartSample(
    List<AnimSpec> anims, {
    int fps = 60,
    int? durationMs,
  }) {
    final tl = expand(anims);
    var dur = durationMs ?? 0;
    if (dur <= 0) {
      for (final (s, a) in tl) {
        final e = s + a.durMs;
        if (e > dur) dur = e;
      }
    }
    if (dur <= 0) dur = 1;
    final steps = ((dur * fps) / 1000).floor().clamp(1, 600);
    final frames = <Map<String, dynamic>>[];
    for (var i = 0; i <= steps; i++) {
      final t = (i * dur) / steps;
      final nodes = <String, dynamic>{};
      for (final (s, a) in tl) {
        nodes[a.target] = _sampleNode(a, t, s);
      }
      frames.add({'t': t.round(), 'nodes': nodes});
    }
    return frames;
  }
}