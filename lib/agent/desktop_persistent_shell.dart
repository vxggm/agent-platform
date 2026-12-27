// 桌面持久化 shell —— 一条长驻 bash/zsh/cmd 进程，cwd 与环境跨命令保留。
//
// 【为什么桌面不能直接用 PersistentShell】
//   PersistentShell 绑的是 PtySession（Android 的 libshxpty.so）。
//   桌面没有 PTY so，Dart 也没有内置 PTY。但桌面**不需要 PTY** 也能持久：
//   起一条 `bash -i`（或 cmd.exe）长驻进程，往它的 stdin 写命令，
//   读它的 stdout —— 进程不退出，cwd / export / 已装工具就都留着。
//
// 【怎么知道一条命令跑完了】
//   没有 PTY 就没有提示符可等，所以用「哨兵标记」：
//     写完命令后紧跟一行  echo __SHX_DONE_<n>__$?
//   读到这个标记 = 该命令结束，标记前的输出就是结果，$? 是退出码。
//   这是业界常见做法（VS Code 的 shell integration 同思路）。
//
// 【代价（诚实说明）】
//   管道模式没有 TTY：
//     · vim / htop / less 这类全屏交互程序无法正常工作
//     · 彩色输出可能被程序自动关掉（isatty=false）
//   这是 Dart 无 PTY 的物理上限，不是偷懒。桌面想要真 TTY 需引
//   package:pty（三平台各编一份原生），当前先不做。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'tool_registry.dart' show TerminalExecutor;

class DesktopPersistentShell implements TerminalExecutor {
  DesktopPersistentShell({this.workingDirectory});

  /// 初始工作目录（= 会话工作区）。
  final String? workingDirectory;

  Process? _proc;
  final _outCtrl = StreamController<String>.broadcast();
  StreamSubscription<String>? _outSub;
  StreamSubscription<String>? _errSub;

  /// 环形缓冲（重开终端页回放）。
  static const int _maxChars = 64 * 1024;
  final StringBuffer _buffer = StringBuffer();
  int _bufferLen = 0;

  /// 哨兵计数器。
  int _seq = 0;

  /// 当前等待的哨兵（null = 没在等）。
  String? _pendingSentinel;
  Completer<_CmdResult>? _pendingDone;
  final StringBuffer _pendingOut = StringBuffer();

  /// 当前 run() 的流式回调（IDE 打包日志逐行冒出）。
  void Function(String)? _onOutput;

  bool _starting = false;
  bool _alive = false;

  Stream<String> get outputStream => _outCtrl.stream;
  String get snapshot => _buffer.toString();
  bool get isAlive => _alive && _proc != null;

  String get _shell {
    if (Platform.isWindows) return 'cmd.exe';
    final env = Platform.environment['SHELL'];
    if (env != null && env.isNotEmpty) return env;
    return '/bin/bash';
  }

  void _append(String text) {
    if (text.isEmpty) return;
    _buffer.write(text);
    _bufferLen += text.length;
    if (_bufferLen > _maxChars) {
      final all = _buffer.toString();
      final keep = all.substring(all.length - _maxChars ~/ 2);
      _buffer
        ..clear()
        ..write(keep);
      _bufferLen = keep.length;
    }
    if (!_outCtrl.isClosed) _outCtrl.add(text);
    try {
      _onOutput?.call(text);
    } catch (_) {}
  }

  /// 启动常驻 shell（幂等）。
  Future<bool> ensureStarted() async {
    if (isAlive) return true;
    if (_starting) return false;
    _starting = true;
    try {
      final args = Platform.isWindows
          ? <String>['/Q'] // /Q = 关闭命令回显，避免输出里混入 "C:\path>"
          : <String>['-i'];
      final p = await Process.start(
        _shell,
        args,
        workingDirectory: workingDirectory,
        runInShell: false,
      );
      _proc = p;
      _alive = true;

      // stdout：逐块读，边喂缓冲边找哨兵
      _outSub = p.stdout
          .transform(utf8.decoder)
          .listen(_onData, onError: (Object e) => _append('\r\n[err] $e\r\n'));
      _errSub = p.stderr
          .transform(utf8.decoder)
          .listen((d) => _append(d));

      unawaited(p.exitCode.then((code) {
        _alive = false;
        _append('\r\n[shell 已退出，code=$code]\r\n');
        final done = _pendingDone;
        if (done != null && !done.isCompleted) {
          done.complete(_CmdResult('', code, true));
        }
      }));
      return true;
    } catch (e) {
      _append('\r\n\u001b[31m启动失败：$e\u001b[0m\r\n');
      return false;
    } finally {
      _starting = false;
    }
  }

  /// 收到一段输出：拆哨兵。
  void _onData(String chunk) {
    final sentinel = _pendingSentinel;
    if (sentinel == null) {
      _append(chunk);
      return;
    }
    final idx = chunk.indexOf(sentinel);
    if (idx < 0) {
      // 哨兵可能被切在两个 chunk 之间 → 先攒着不广播，避免半截泄漏
      _pendingOut.write(chunk);
      // 攒太多说明哨兵永远不来了（命令卡住），放出去免得内存涨
      if (_pendingOut.length > 2 * 1024 * 1024) {
        _append(_pendingOut.toString());
        _pendingOut.clear();
      }
      return;
    }
    // 哨兵前的部分是命令输出，哨兵后是下一段（通常是提示符）
    _pendingOut.write(chunk.substring(0, idx));
    final after = chunk.substring(idx + sentinel.length);
    final out = _pendingOut.toString();
    _pendingOut.clear();
    _append(out);
    if (after.isNotEmpty) _append(after);

    final done = _pendingDone;
    _pendingSentinel = null;
    _pendingDone = null;
    if (done != null && !done.isCompleted) {
      // 哨兵形如 __SHX_DONE_3_0__（末尾是退出码）
      final code = _parseExit(after) ?? 0;
      done.complete(_CmdResult(out, code, false));
    }
  }

  int? _parseExit(String after) {
    final m = RegExp(r'__SHX_EXIT_(\d+)__').firstMatch(after);
    return m != null ? int.tryParse(m.group(1)!) : null;
  }

  /// 写原始数据（用户按键）。
  void write(String data) {
    final p = _proc;
    if (p == null) return;
    try {
      p.stdin.add(utf8.encode(data));
      p.stdin.flush();
    } catch (_) {}
  }

  void interrupt() => write('\u0003');

  void resize(int cols, int rows) {
    // 管道模式无 TTY，尺寸无意义（保留接口）
  }

  /// 重启（杀掉旧进程再起一条）。
  Future<void> restart() async {
    _outSub?.cancel();
    _errSub?.cancel();
    final p = _proc;
    _proc = null;
    _alive = false;
    if (p != null) {
      try {
        p.stdin.close();
      } catch (_) {}
      p.kill();
    }
    _buffer.clear();
    _bufferLen = 0;
    _pendingSentinel = null;
    _pendingDone = null;
    _pendingOut.clear();
    await ensureStarted();
  }

  /// 执行一条命令并等哨兵（AI 工具用）。
  @override
  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    if (!isAlive) {
      final ok = await ensureStarted();
      if (!ok) return '错误：桌面 shell 启动失败';
    }
    final p = _proc;
    if (p == null) return '错误：桌面 shell 不可用';
    _onOutput = onOutput;
    try {
      final n = ++_seq;
      final sentinel = '__SHX_DONE_${n}__';
    final done = Completer<_CmdResult>();
    _pendingSentinel = sentinel;
    _pendingDone = done;
    _pendingOut.clear();

    // 哨兵行。
    //
    // 【Windows 的坑（2026-12-05 修）】
    //   cmd.exe 里 `echo X & echo %errorlevel%` 的 %errorlevel% 会在
    //   **整行解析时**就展开（在命令执行之前），拿到的永远是旧值。
    //   必须用 `call echo` 触发二次展开，或用 `%%errorlevel%%` 转义延迟。
    //   这里用 call echo（cmd 标准惯用法），保证拿到刚跑完那条命令的退出码。
    //
    //   Linux/macOS：$? 在 shell 里是执行时求值，没有这个问题，原样保留。
    final marker = Platform.isWindows
        ? 'echo $sentinel & call echo __SHX_EXIT_%%errorlevel%%__'
        : 'echo $sentinel; echo __SHX_EXIT_\$?__';
    try {
      p.stdin.writeln(command);
      p.stdin.writeln(marker);
      await p.stdin.flush();
    } catch (e) {
      _pendingSentinel = null;
      _pendingDone = null;
      return '错误：写命令失败 $e';
    }

    final res = await done.future.timeout(
      Duration(milliseconds: timeoutMs),
      onTimeout: () {
        _pendingSentinel = null;
        _pendingDone = null;
        return _CmdResult(_pendingOut.toString(), -1, true);
      },
    );
    final text = res.out.trim();
    if (res.timedOut) {
      return text.isEmpty ? '（超时 ${timeoutMs}ms）' : '$text\n（超时 ${timeoutMs}ms）';
    }
    if (res.exitCode != 0) {
      return text.isEmpty ? '退出码 ${res.exitCode}' : '$text\n（退出码 ${res.exitCode}）';
    }
    return text.isEmpty ? '（无输出，退出码 0）' : text;
    } finally {
      _onOutput = null;
    }
  }

  @override
  bool get isAvailable => Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  @override
  String get diagnostics {
    final b = StringBuffer();
    b.writeln('执行器: DesktopPersistentShell（桌面常驻 shell）');
    b.writeln('shell: $_shell');
    b.writeln('cwd: ${workingDirectory ?? "（继承）"}');
    b.writeln('isAlive: $isAlive');
    return b.toString();
  }

  void dispose() {
    _outSub?.cancel();
    _errSub?.cancel();
    _proc?.kill();
    _outCtrl.close();
  }
}

class _CmdResult {
  _CmdResult(this.out, this.exitCode, this.timedOut);
  final String out;
  final int exitCode;
  final bool timedOut;
}