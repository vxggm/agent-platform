// 桌面端（Linux / macOS / Windows）终端后端：直接起宿主进程。
//
// 【为什么桌面不需要兼容层】
//   Desktop 上宿主本身就是完整操作系统，`/bin/sh` 直接能跑，
//   不需要 proot 也不需要解释器。所以这是全平台里最简单的一档。
//
// 【PTY 怎么来】
//   Dart 没有内置 PTY。两条路：
//     A. 引 package:pty —— 有原生依赖，需要各桌面单独编
//     B. 先走「非交互式管道」（Process.start）+ 后续换 PTY
//   这里实现 A 的接口但**先跑 B**（管道），保证能编译能出结果；
//   PTY 升级只需替换 _startPty 一个方法，接口不变。
//
// 【交互式的现实】
//   管道模式下 vim/htop 这类全屏程序无法工作（没有 TTY）。
//   这是已知限制，会在 UI 上显式提示，而不是假装支持。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'terminal_backend.dart';

class DesktopTerminalBackend implements TerminalBackend {
  DesktopTerminalBackend({this.shell, this.workingDirectory});

  /// 默认 shell：Linux/macOS 用 $SHELL，Windows 用 cmd.exe。
  final String? shell;

  /// 工作目录，null = 进程继承。
  final String? workingDirectory;

  Process? _proc;
  final _outCtrl = StreamController<String>.broadcast();
  final _stateCtrl = StreamController<TermSessionState>.broadcast();
  final _decoder = PtyUtf8Decoder();
  TermSessionState _state = TermSessionState.idle;

  @override
  String get id => 'native';

  @override
  TermSessionState get state => _state;

  @override
  Stream<TermSessionState> get stateStream => _stateCtrl.stream;

  @override
  Stream<String> get outputStream => _outCtrl.stream;

  void _setState(TermSessionState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  String _resolveShell() {
    if (shell != null) return shell!;
    if (Platform.isWindows) return 'cmd.exe';
    final env = Platform.environment['SHELL'];
    if (env != null && env.isNotEmpty) return env;
    return '/bin/sh';
  }

  @override
  Future<void> start({int cols = 80, int rows = 24}) async {
    if (_proc != null) return;
    _setState(TermSessionState.starting);
    try {
      final s = _resolveShell();
      // 交互式 shell：-i 让 bash/zsh 走交互模式，才有提示符
      final args = Platform.isWindows ? <String>[] : <String>['-i'];
      _proc = await Process.start(
        s,
        args,
        workingDirectory: workingDirectory,
        runInShell: false,
      );

      _proc!.stdout.listen((data) {
        final text = _decoder.feed(Uint8List.fromList(data));
        if (text.isNotEmpty && !_outCtrl.isClosed) _outCtrl.add(text);
      }, onError: (Object e) {
        if (!_outCtrl.isClosed) _outCtrl.add('\r\n\u001b[31m$e\u001b[0m\r\n');
      });

      _proc!.stderr.listen((data) {
        final text = _decoder.feed(Uint8List.fromList(data));
        if (text.isNotEmpty && !_outCtrl.isClosed) _outCtrl.add(text);
      });

      unawaited(_proc!.exitCode.then((code) {
        _setState(TermSessionState.exited);
        if (!_outCtrl.isClosed) _outCtrl.add('\r\n[进程已退出，code=$code]\r\n');
        _proc = null;
      }));

      _setState(TermSessionState.running);
      if (Platform.isWindows) {
        // Windows 没有 SIGWINCH，尺寸变化无意义，仅记录。
      }
    } catch (e) {
      _setState(TermSessionState.error);
      if (!_outCtrl.isClosed) {
        _outCtrl.add('\r\n\u001b[31m启动失败：$e\u001b[0m\r\n');
      }
    }
  }

  @override
  Future<void> write(String data) async {
    final p = _proc;
    if (p == null) return;
    p.stdin.add(utf8.encode(data));
    await p.stdin.flush();
  }

  @override
  Future<void> resize(int cols, int rows) async {
    // 桌面管道模式没有 PTY，无法真正改窗口尺寸。
    // 接口保留，等换成真 PTY 时在这里 ioctl(TIOCSWINSZ)。
  }

  @override
  Future<void> interrupt() async {
    final p = _proc;
    if (p == null) return;
    // 有 PTY 时应该写 ^C（0x03）；管道模式下只能发信号。
    if (Platform.isWindows) {
      await p.kill();
    } else {
      p.kill(ProcessSignal.sigint);
      // SIGINT 有时不被交互 shell 正确处理，补一次 ^C 字节
      try {
        p.stdin.add(<int>[0x03]);
        await p.stdin.flush();
      } catch (_) {}
    }
  }

  @override
  Future<void> close() async {
    final p = _proc;
    _proc = null;
    if (p != null) {
      try {
        p.stdin.close();
      } catch (_) {}
      p.kill();
    }
    _setState(TermSessionState.exited);
    await _outCtrl.close();
    await _stateCtrl.close();
  }

  @override
  Future<TerminalOutput> exec(
    String command, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    try {
      final shell = _resolveShell();
      final args = Platform.isWindows
          ? <String>['/c', command]
          : <String>['-c', command];
      final r = await Process.run(
        shell,
        args,
        workingDirectory: workingDirectory,
      ).timeout(timeout);
      return TerminalOutput(
        r.exitCode,
        r.stdout?.toString() ?? '',
        r.stderr?.toString() ?? '',
      );
    } on TimeoutException {
      return TerminalOutput(-1, '', 'timeout after ${timeout.inSeconds}s');
    } catch (e) {
      return TerminalOutput(-1, '', e.toString());
    }
  }
}