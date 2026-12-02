// 桌面屏幕控制 —— 原生鼠标/键盘 FFI（主人要求：桌面版也能控制鼠标点击）。
//
// 【三平台原生 API】
//   Windows: user32 SendInput（MOUSEINPUT / KEYBDINPUT）
//   macOS:   ApplicationServices CGEventPost（kCGHIDEventTap）
//   Linux:   xdotool 子进程（X11 标准；Wayland 下无解，如实报错）
//
// 【与 Android 版同一工具面】
//   screen_control 工具的桌面执行器：observe=窗口列表（简化），
//   tap/swipe=鼠标事件，type=键盘输入，press=全局快捷键。
//   坐标同样用 1000×1000 网格换算像素，语义与一代一致。
//
// 【为什么 Linux 走 xdotool 子进程】
//   X11 的 XTest 扩展要链接 libX11，FFI 绑定麻烦；xdotool 是发行版
//   自带的标准工具（apt install xdotool），进程调用最稳。
//   Wayland 合成器下 xdotool 无效 —— 检测到 Wayland 如实报错。
import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pffi;

import 'screen_control_tool.dart' show ScreenControlExecutor;

/// 桌面实现。
class DesktopScreenControl implements ScreenControlExecutor {
  DesktopScreenControl._();

  static DesktopScreenControl? _instance;
  static DesktopScreenControl? tryLoad() {
    if (Platform.isAndroid || Platform.isIOS || kIsWebFlag) return null;
    _instance ??= DesktopScreenControl._();
    return _instance;
  }

  static bool get kIsWebFlag => false; // 桌面永远非 web

  @override
  Future<bool> isAvailable() async {
    if (Platform.isWindows) return true; // SendInput 系统自带
    if (Platform.isMacOS) return true; // CGEvent 系统自带
    if (Platform.isLinux) {
      // xdotool 存在且非 Wayland
      if (Platform.environment['WAYLAND_DISPLAY'] != null ||
          Platform.environment['XDG_SESSION_TYPE'] == 'wayland') {
        return false;
      }
      final r = await Process.run('which', ['xdotool']);
      return r.exitCode == 0;
    }
    return false;
  }

  @override
  Future<String> execute(Map<String, dynamic> action) async {
    final a = action;
    try {
      switch (a['action']) {
        case 'observe':
          return _observe();
        case 'tap':
          return _await(_tap(_gx(a['x']), _gy(a['y'])));
        case 'long_press':
          return _await(_longPress(_gx(a['x']), _gy(a['y'])));
        case 'swipe':
          return _await(_swipe(
            _gx(a['x']), _gy(a['y']), _gx(a['to_x']), _gy(a['to_y']),
          ));
        case 'scroll':
          return _await(_scroll(a['direction'] ?? 'up'));
        case 'type':
          return _await(_type('${a['text'] ?? ''}'));
        case 'press':
          return _await(_press('${a['key'] ?? 'back'}'));
        case 'open_app':
          return _await(_openApp('${a['app'] ?? ''}'));
        case 'list_apps':
          return _listApps();
        case 'wait':
          await Future<void>.delayed(Duration(
            milliseconds: (((a['seconds'] as num?) ?? 1.0) * 1000)
                .round()
                .clamp(500, 10000),
          ));
          return '{"success":true}';
        case 'screenshot':
          return '{"success":false,"error":"桌面 screenshot 待 P2 接入"}';
        default:
          return '{"success":false,"error":"未知 action"}';
      }
    } catch (e) {
      return '{"success":false,"error":"${e.toString().replaceAll('"', "'")}"}';
    }
  }

  // ---------------- 坐标换算 ----------------

  int? _screenW;
  int? _screenH;

  Future<void> _ensureScreenSize() async {
    if (_screenW != null) return;
    if (Platform.isLinux) {
      final r = await Process.run('xdotool', ['getdisplaygeometry']);
      if (r.exitCode == 0) {
        final parts = (r.stdout as String).trim().split(RegExp(r'\s+'));
        _screenW = int.tryParse(parts[0]);
        _screenH = int.tryParse(parts[1]);
      }
    }
    _screenW ??= 1920;
    _screenH ??= 1080;
  }

  Future<int> _gxAsync(Object? v) async {
    await _ensureScreenSize();
    return (((v as num?) ?? 0).toDouble() / 1000 * _screenW!).round();
  }

  Future<int> _gyAsync(Object? v) async {
    await _ensureScreenSize();
    return (((v as num?) ?? 0).toDouble() / 1000 * _screenH!).round();
  }

  // 便捷（先跑一次 ensure）
  Future<List<int>> _grid(Object? x, Object? y) async =>
      [await _gxAsync(x), await _gyAsync(y)];

  int _gx(Object? v) => (((v as num?) ?? 0).toDouble() / 1000 * (_screenW ?? 1920)).round();
  int _gy(Object? v) => (((v as num?) ?? 0).toDouble() / 1000 * (_screenH ?? 1080)).round();

  Future<String> _await(Future<bool> f) async => (await f)
      ? '{"success":true}'
      : '{"success":false,"error":"操作失败"}';

  // ---------------- Windows SendInput ----------------

  static ffi.DynamicLibrary? _user32;

  ffi.DynamicLibrary get _u32 =>
      _user32 ??= ffi.DynamicLibrary.open('user32.dll');

  /// BOOL SendInput(UINT cInputs, LPINPUT pInputs, int cbSize);
  int _sendInput(ffi.Pointer<ffi.Uint8> inputs, int count, int size) {
    final fn = _u32.lookupFunction<
        ffi.Int32 Function(ffi.Uint32, ffi.Pointer<ffi.Uint8>, ffi.Int32),
        int Function(int, ffi.Pointer<ffi.Uint8>, int)>('SendInput');
    return fn(count, inputs, size);
  }

  // INPUT 结构体（x64：40 字节 union + 24 头 = 实际 40；用 56 缓冲保险）
  static const _inputSize = 40;

  void _winMouse(int flags, int dx, int dy, int mouseData) {
    final buf = pffi.malloc<ffi.Uint8>(_inputSize);
    final p = buf.asTypedList(_inputSize);
    p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 0; // type = INPUT_MOUSE(0)
    // dx/dy (LONG, offset 4/8), mouseData (12), flags (16), time (20)
    final bd = ByteData.view(p.buffer, p.offsetInBytes, _inputSize);
    bd.setInt32(4, dx, Endian.little);
    bd.setInt32(8, dy, Endian.little);
    bd.setInt32(12, mouseData, Endian.little);
    bd.setUint32(16, flags, Endian.little);
    _sendInput(buf, 1, _inputSize);
    pffi.malloc.free(buf);
  }

  static const _mouseMove = 0x0001;
  static const _mouseLeftDown = 0x0002;
  static const _mouseLeftUp = 0x0004;
  static const _mouseRightDown = 0x0008;
  static const _mouseRightUp = 0x0010;
  static const _mouseWheel = 0x0800;
  static const _mouseAbsolute = 0x8000;

  Future<bool> _winTap(int x, int y, {bool right = false, int holdMs = 0}) async {
    _winMouse(_mouseMove | _mouseAbsolute, x, y, 0);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final down = right ? _mouseRightDown : _mouseLeftDown;
    final up = right ? _mouseRightUp : _mouseLeftUp;
    _winMouse(down, 0, 0, 0);
    if (holdMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: holdMs));
    }
    _winMouse(up, 0, 0, 0);
    return true;
  }

  Future<bool> _winSwipe(int x1, int y1, int x2, int y2) async {
    _winMouse(_mouseMove | _mouseAbsolute, x1, y1, 0);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    _winMouse(_mouseLeftDown, 0, 0, 0);
    // 分步移动模拟拖拽
    const steps = 20;
    for (var i = 1; i <= steps; i++) {
      final x = x1 + (x2 - x1) * i ~/ steps;
      final y = y1 + (y2 - y1) * i ~/ steps;
      _winMouse(_mouseMove | _mouseAbsolute, x, y, 0);
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    _winMouse(_mouseLeftUp, 0, 0, 0);
    return true;
  }

  Future<bool> _winScroll(String dir) async {
    const wheelUp = 120;
    _winMouse(_mouseWheel, 0, 0, dir == 'up' ? wheelUp : -wheelUp);
    return true;
  }

  void _winKey(int vk, bool down) {
    final buf = pffi.malloc<ffi.Uint8>(_inputSize);
    final p = buf.asTypedList(_inputSize);
    final bd = ByteData.view(p.buffer, p.offsetInBytes, _inputSize);
    p[0] = 1; // INPUT_KEYBOARD
    bd.setUint16(4, vk, Endian.little); // wVk
    bd.setUint32(8, down ? 0 : 2, Endian.little); // dwFlags: KEYEVENTF_KEYUP=2
    _sendInput(buf, 1, _inputSize);
    pffi.malloc.free(buf);
  }

  Future<bool> _winType(String text) async {
    // ToUnicode：逐字符 shift 状态太复杂，用 SendInput 的 KEYEVENTF_UNICODE
    final buf = pffi.malloc<ffi.Uint8>(_inputSize);
    final p = buf.asTypedList(_inputSize);
    final bd = ByteData.view(p.buffer, p.offsetInBytes, _inputSize);
    for (final rune in text.runes) {
      p[0] = 1;
      bd.setUint16(6, rune & 0xFFFF, Endian.little); // wScan
      bd.setUint32(8, 4, Endian.little); // KEYEVENTF_UNICODE
      _sendInput(buf, 1, _inputSize);
      bd.setUint32(8, 2 | 4, Endian.little); // KEYUP | UNICODE
      _sendInput(buf, 1, _inputSize);
    }
    pffi.malloc.free(buf);
    return true;
  }

  Future<bool> _winPress(String key) async {
    const vkBack = 0x08, vkReturn = 0x0D, vkEsc = 0x1B, vkHome = 0x4C; // Home 组合复杂，先只支持常用
    switch (key) {
      case 'enter':
        _winKey(vkReturn, true); _winKey(vkReturn, false);
        return true;
      case 'back':
        _winKey(vkBack, true); _winKey(vkBack, false);
        return true;
      case 'esc':
        _winKey(vkEsc, true); _winKey(vkEsc, false);
        return true;
      default:
        return false;
    }
  }

  // ---------------- macOS CGEvent ----------------

  static ffi.DynamicLibrary? _coreG;

  ffi.DynamicLibrary get _cg =>
      _coreG ??= ffi.DynamicLibrary.open('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics');

  // CGEventCreateMouseEvent(source, type, point, button) -> CGEventRef
  ffi.Pointer<ffi.Void> _cgMouse(int type, double x, double y, int button) {
    final fn = _cg.lookupFunction<
        ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Void>, ffi.Uint32, ffi.Double, ffi.Double, ffi.Uint32),
        ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Void>, int, double, double, int)>('CGEventCreateMouseEvent');
    return fn(ffi.nullptr, type, x, y, button);
  }

  void _cgPost(ffi.Pointer<ffi.Void> event) {
    // 【签名必须是 UInt32 不是 Pointer】
    //   CGEventPost(CGEventTapLocation tap, CGEventRef event)
    //   第一个参数是枚举（底层 uint32），kCGHIDEventTap = 0。
    //   写成 Pointer<Void> 会报
    //   "The argument type 'int' can't be assigned to Pointer<Void>"。
    final fn = _cg.lookupFunction<
        ffi.Void Function(ffi.Uint32, ffi.Pointer<ffi.Void>),
        void Function(int, ffi.Pointer<ffi.Void>)>('CGEventPost');
    fn(0 /* kCGHIDEventTap */, event);
  }

  static const _cgLeftDown = 1, _cgLeftUp = 2, _cgMouseMoved = 5;

  Future<bool> _macTap(int x, int y, {int holdMs = 0}) async {
    _cgPost(_cgMouse(_cgMouseMoved, x.toDouble(), y.toDouble(), 0));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    _cgPost(_cgMouse(_cgLeftDown, x.toDouble(), y.toDouble(), 0));
    if (holdMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: holdMs));
    }
    _cgPost(_cgMouse(_cgLeftUp, x.toDouble(), y.toDouble(), 0));
    return true;
  }

  Future<bool> _macSwipe(int x1, int y1, int x2, int y2) async {
    _cgPost(_cgMouse(_cgMouseMoved, x1.toDouble(), y1.toDouble(), 0));
    _cgPost(_cgMouse(_cgLeftDown, x1.toDouble(), y1.toDouble(), 0));
    const steps = 20;
    for (var i = 1; i <= steps; i++) {
      final x = x1 + (x2 - x1) * i ~/ steps;
      final y = y1 + (y2 - y1) * i ~/ steps;
      _cgPost(_cgMouse(_cgMouseMoved, x.toDouble(), y.toDouble(), 0));
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    _cgPost(_cgMouse(_cgLeftUp, x2.toDouble(), y2.toDouble(), 0));
    return true;
  }

  Future<bool> _macScroll(String dir) async {
    final fn = _cg.lookupFunction<
        ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, ffi.Uint32, ffi.Double, ffi.Double),
        ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, int, double, double)>(
        'CGEventCreateScrollWheelEvent');
    final delta = dir == 'up' ? 3.0 : -3.0;
    final ev = fn(ffi.nullptr, 0, 1, delta);
    _cgPost(ev);
    return true;
  }

  Future<bool> _macType(String text) async {
    // CGEventCreateKeyboardEvent 对 Unicode 不友好，走 pasteboard 粘贴
    // 简化：System Events keystroke 不行，直接用 osascript
    final r = await Process.run('osascript', [
      '-e', 'tell application "System Events" to keystroke "$text"',
    ]);
    return r.exitCode == 0;
  }

  Future<bool> _macPress(String key) async {
    final mapping = {
      'enter': 'return',
      'back': 'delete',
      'esc': 'escape',
    };
    final k = mapping[key];
    if (k == null) return false;
    final r = await Process.run('osascript', [
      '-e', 'tell application "System Events" to key code ${_macKeyCode(k)}',
    ]);
    return r.exitCode == 0;
  }

  int _macKeyCode(String k) {
    switch (k) {
      case 'return':
        return 36;
      case 'delete':
        return 51;
      case 'escape':
        return 53;
      default:
        return 36;
    }
  }

  // ---------------- Linux xdotool ----------------

  Future<bool> _xdotool(List<String> args) async {
    final r = await Process.run('xdotool', args);
    return r.exitCode == 0;
  }

  // ---------------- 统一分发 ----------------

  Future<bool> _tap(int x, int y, {bool right = false, int holdMs = 0}) async {
    await _ensureScreenSize();
    if (Platform.isWindows) return _winTap(x, y, right: right, holdMs: holdMs);
    if (Platform.isMacOS) return _macTap(x, y, holdMs: holdMs);
    if (Platform.isLinux) {
      final btn = right ? 3 : 1;
      await _xdotool(['mousemove', '$x', '$y']);
      if (holdMs > 0) {
        await _xdotool(['mousedown', '$btn']);
        await Future<void>.delayed(Duration(milliseconds: holdMs));
        return _xdotool(['mouseup', '$btn']);
      }
      return _xdotool(['click', '$btn']);
    }
    return false;
  }

  Future<bool> _longPress(int x, int y) =>
      _tap(x, y, holdMs: 800);

  Future<bool> _swipe(int x1, int y1, int x2, int y2) async {
    await _ensureScreenSize();
    if (Platform.isWindows) return _winSwipe(x1, y1, x2, y2);
    if (Platform.isMacOS) return _macSwipe(x1, y1, x2, y2);
    if (Platform.isLinux) {
      await _xdotool(['mousemove', '$x1', '$y1']);
      return _xdotool([
        'mousedown', '1', 'mousemove', '$x2', '$y2', 'mouseup', '1',
      ]);
    }
    return false;
  }

  Future<bool> _scroll(String dir) async {
    if (Platform.isWindows) return _winScroll(dir);
    if (Platform.isMacOS) return _macScroll(dir);
    if (Platform.isLinux) {
      final btn = dir == 'up' ? 4 : 5;
      return _xdotool(['click', '$btn']);
    }
    return false;
  }

  Future<bool> _type(String text) async {
    if (Platform.isWindows) return _winType(text);
    if (Platform.isMacOS) return _macType(text);
    if (Platform.isLinux) return _xdotool(['type', '--', text]);
    return false;
  }

  Future<bool> _press(String key) async {
    if (Platform.isWindows) return _winPress(key);
    if (Platform.isMacOS) return _macPress(key);
    if (Platform.isLinux) {
      final mapping = {
        'enter': 'Return',
        'back': 'BackSpace',
        'esc': 'Escape',
      };
      final k = mapping[key];
      if (k == null) return false;
      return _xdotool(['key', k]);
    }
    return false;
  }

  Future<bool> _openApp(String app) async {
    if (Platform.isWindows) {
      final r = await Process.run('cmd', ['/c', 'start', '', app]);
      return r.exitCode == 0;
    }
    if (Platform.isMacOS) {
      final r = await Process.run('open', ['-a', app]);
      return r.exitCode == 0;
    }
    if (Platform.isLinux) {
      final r = await Process.run('sh', ['-c', 'which $app >/dev/null 2>&1 && $app &']);
      return r.exitCode == 0;
    }
    return false;
  }

  String _observe() {
    // 桌面 observe：列出前台窗口（简化，P2 接 UI Automation 元素树）
    final sb = StringBuffer('{"success":true,"note":"桌面 observe 简化版：窗口列表。元素级 UI 树 P2 接入。","windows":[');
    try {
      if (Platform.isLinux) {
        final r = Process.runSync('wmctrl', ['-l']);
        if (r.exitCode == 0) {
          final lines = (r.stdout as String).trim().split('\n').where((l) => l.isNotEmpty);
          var i = 0;
          for (final l in lines.take(30)) {
            if (i > 0) sb.write(',');
            sb.write('{"index":$i,"label":"${l.replaceAll('"', "'")}"}');
            i++;
          }
        }
      } else if (Platform.isMacOS) {
        final r = Process.runSync('osascript', [
          '-e', 'tell application "System Events" to get name of every application process whose background only is false',
        ]);
        final lines = (r.stdout as String).trim().split(', ');
        var i = 0;
        for (final l in lines.take(30)) {
          if (i > 0) sb.write(',');
          sb.write('{"index":$i,"label":"$l"}');
          i++;
        }
      }
      // Windows: EnumWindows 绑定较重，P2 接入
    } catch (_) {}
    sb.write(']}');
    return sb.toString();
  }

  String _listApps() {
    // 桌面 list_apps：正在运行的进程名（前 50）
    final sb = StringBuffer('{"success":true,"apps":[');
    try {
      if (Platform.isLinux || Platform.isMacOS) {
        final r = Process.runSync('ps', ['-axo', 'comm=']);
        final names = (r.stdout as String)
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .toSet()
            .take(50);
        var i = 0;
        for (final n in names) {
          if (i > 0) sb.write(',');
          sb.write('{"name":"$n"}');
          i++;
        }
      }
    } catch (_) {}
    sb.write(']}');
    return sb.toString();
  }
}