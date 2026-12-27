// 共享终端 FFI 桥 —— 绑定 libshxpty.so（CI 编出的 bionic 动态库）。
//
// 【C 接口】见 native/shared_pty/shared_pty.c 头注释：
//   shx_pty_open / spawn / read / write / resize / kill
//
// 【铁律】一个会话一条 pty：用户交互终端与 AI terminal 工具共用
//   同一条流。本桥是唯一入口，谁要终端都从这里拿。
//
// 【加载策略】
//   Android: DynamicLibrary.open('libshxpty.so') —— so 已进 APK jniLibs/，
//     Android 按 ABI 自动给对应那份（不再需要 -arm64 后缀挑名）。
//   桌面: 尚未编译 so，open 失败时 terminal.isAvailable = false，
//     工具面如实降级，不硬凑。
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pffi;

import 'tool_registry.dart' show TerminalExecutor;

// ---------------- C 签名 ----------------

typedef _PtyOpenC = ffi.Int32 Function();
typedef _PtyOpenD = int Function();

typedef _PtySpawnC = ffi.Int32 Function(
    ffi.Int32, ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<ffi.Char>>,
    ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<ffi.Char>>);
typedef _PtySpawnD = int Function(
    int, ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<ffi.Char>>,
    ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<ffi.Char>>);

typedef _PtyReadWriteC = ffi.Int32 Function(
    ffi.Int32, ffi.Pointer<ffi.Uint8>, ffi.Int32);
typedef _PtyReadWriteD = int Function(
    int, ffi.Pointer<ffi.Uint8>, int);

typedef _PtyResizeC = ffi.Int32 Function(ffi.Int32, ffi.Int32, ffi.Int32);
typedef _PtyResizeD = int Function(int, int, int);

typedef _PtyKillC = ffi.Void Function(ffi.Int32);
typedef _PtyKillD = void Function(int);

/// 一个活着的 pty 会话。
class PtySession {
  PtySession._(this._bind, this.master, this.pid, this.lib);

  final _ShxBinds _bind;
  final int master;
  final int pid;
  final ffi.DynamicLibrary lib;

  bool _closed = false;

  /// 非阻塞读一轮输出。返回字节数（0 = 暂无数据，-1 = 出错/已关）。
  int read(Uint8List buf) {
    if (_closed) return -1;
    final p = pffi.malloc<ffi.Uint8>(buf.length);
    try {
      final n = _bind.read(master, p, buf.length);
      if (n > 0) {
        for (var i = 0; i < n; i++) {
          buf[i] = p[i];
        }
      }
      return n;
    } finally {
      pffi.malloc.free(p);
    }
  }

  /// 读全部可用输出为字符串（丢掉无效 UTF-8 尾巴）。
  String? readText() {
    final buf = Uint8List(8192);
    final n = read(buf);
    if (n <= 0) return null;
    return utf8.decode(buf.sublist(0, n), allowMalformed: true);
  }

  void write(String text) {
    if (_closed) return;
    final bytes = utf8.encode(text);
    final p = pffi.malloc<ffi.Uint8>(bytes.length);
    try {
      for (var i = 0; i < bytes.length; i++) {
        p[i] = bytes[i];
      }
      _bind.write(master, p, bytes.length);
    } finally {
      pffi.malloc.free(p);
    }
  }

  void resize(int rows, int cols) {
    if (!_closed) _bind.resize(master, rows, cols);
  }

  void kill() {
    if (!_closed) {
      _bind.kill(pid);
      _closed = true;
    }
  }
}

/// 【进程启动器：必须由调用方注入，绝不允许 SharedTerminal 自己猜】
///
/// [executable] 要 exec 的程序（Android = libproot.so 绝对路径）
/// [args]       参数，**不含 argv[0]**
/// [cwd]        子进程工作目录
/// [env]        环境变量（null = 继承宿主）
///
/// 【2026-12-04 为什么必须外置】
///   旧版 _runOneShot 硬写 `/bin/sh -c "<cmd>"`，spawn 出来的是
///   **Android 宿主 shell**（uid=u0_a616、PATH 只有 /system/bin）。
///   AI 执行命令后拿到的是「没有 python3、没有 curl、内存紧张」——
///   那是**手机本身**，不是 Cocoon。主人明明装好了系统，却被告知
///   环境不全，极具误导性。
///   现在「怎么起进程」完全由 ProotTerminal 的 prootArgs 决定，
///   本类只做 pty 读写，没有任何自己拼命令的代码。
typedef TerminalLauncher = ({
  String executable,
  List<String> args,
  String cwd,
  Map<String, String>? env,
});

/// C 函数绑定集合。
class _ShxBinds {
  _ShxBinds._(ffi.DynamicLibrary lib)
      : open = lib.lookupFunction<_PtyOpenC, _PtyOpenD>('shx_pty_open'),
        spawn =
            lib.lookupFunction<_PtySpawnC, _PtySpawnD>('shx_pty_spawn'),
        read = lib
            .lookupFunction<_PtyReadWriteC, _PtyReadWriteD>('shx_pty_read'),
        write = lib
            .lookupFunction<_PtyReadWriteC, _PtyReadWriteD>('shx_pty_write'),
        resize =
            lib.lookupFunction<_PtyResizeC, _PtyResizeD>('shx_pty_resize'),
        kill = lib.lookupFunction<_PtyKillC, _PtyKillD>('shx_pty_kill');

  final _PtyOpenD open;
  final _PtySpawnD spawn;
  final _PtyReadWriteD read;
  final _PtyReadWriteD write;
  final _PtyResizeD resize;
  final _PtyKillD kill;
}

/// 共享终端执行器（TerminalExecutor 的 so 实现）。
///
/// 【为什么 terminal 工具走 pty 而不是 Process.start】
///   一代就是这么干的：AI 的命令打进与用户相同的那条 pty，
///   用户在终端 UI 里能看到 AI 在跑什么、可以打断；输出镜像
///   同时喂给模型 —— 这是「共享」的全部意义。
class SharedTerminal implements TerminalExecutor {
  SharedTerminal._(this._lib, this._bind, this._launcher);

  /// 【诊断】共享 pty 终端状态。
  ///   注意：不要引用不存在的字段（2026-12-04 曾误写 _opened 导致编译失败）。
  ///   这里只报确定存在的信息。
  @override
  String get diagnostics {
    final b = StringBuffer();
    b.writeln('执行器: SharedTerminal（libshxpty.so 共享 pty）');
    b.writeln('so 已加载: true');
    b.writeln('isAvailable: $isAvailable');
    return b.toString();
  }

  final ffi.DynamicLibrary _lib;
  final _ShxBinds _bind;

  /// 进程启动器（由 ProotTerminal 注入；null = 无法启动，直接报错不降级）。
  final TerminalLauncher Function(String command)? _launcher;

  static SharedTerminal? _instance;

  /// 尝试加载。失败返回 null（平台不支持 / so 未部署）。
  ///
  /// [launcher] 必须由 ProotTerminal 注入（把 prootArgs 包一层）。
  ///   传 null = 能读写已有会话但无法新建 —— run() 会明确报错，
  ///   **绝不退回宿主 shell**。
  static SharedTerminal? tryLoad(
    String soPath, {
    TerminalLauncher Function(String command)? launcher,
  }) {
    if (_instance != null) return _instance;
    try {
      final lib = ffi.DynamicLibrary.open(soPath);
      _instance = SharedTerminal._(lib, _ShxBinds._(lib), launcher);
      return _instance;
    } catch (_) {
      return null;
    }
  }

  @override
  bool get isAvailable => true;

  /// 当前前台会话（用户正在看的那个）。null = 没开。
  PtySession? foreground;

  /// 启动一条**交互式** shell 的常驻 pty（持久化终端用）。
  ///
  /// 【和 _runOneShot 的区别】
  ///   _runOneShot 传的是「命令」→ 跑完就退出；
  ///   这里传空命令 → init-sandbox.sh 起交互 shell，pty 一直活着。
  ///   调用方（PersistentShell）持有返回的 PtySession 直到主动 restart。
  ///
  /// 返回 null = 启动器未注入 / pty 开失败。
  PtySession? spawnInteractive({
    int cols = 80,
    int rows = 24,
    TerminalLauncher Function(String command)? launcherOverride,
  }) {
    // 【B 方案】每个窗口可绑自己的系统：传了 override 就用它（含不同 rootfs），
    // 否则退回全局 launcher（兼容旧调用点 / 默认系统）。
    final mk = launcherOverride ?? _launcher;
    if (mk == null) return null;
    final TerminalLauncher l;
    try {
      l = mk(''); // 空命令 = 交互 shell 模式
    } catch (_) {
      return null;
    }
    final master = _bind.open();
    if (master < 0) return null;

    final exe = _cStr(l.executable);
    final argv = _cPtrArray([
      _cStr(l.executable),
      for (final a in l.args) _cStr(a),
      ffi.nullptr,
    ]);
    final cwd = _cStr(l.cwd);
    final env = l.env == null
        ? ffi.nullptr
        : _cPtrArray([
            for (final e in l.env!.entries) _cStr('${e.key}=${e.value}'),
            ffi.nullptr,
          ]);

    final pid = _bind.spawn(master, exe, argv, cwd, env);
    if (pid < 0) return null;

    final s = PtySession._(_bind, master, pid, _lib);
    s.resize(rows, cols);
    // 让 run() 的旧路径也复用这条会话（AI 与用户同一条 shell）
    foreground = s;
    return s;
  }

  @override
  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    final session = foreground;
    if (session == null || session._closed) {
      // 没有交互会话时：临时开一条一次性 pty 跑命令
      return _runOneShot(command, timeoutMs, onOutput: onOutput);
    }
    // 共享模式：打进前台 pty，轮询收集输出直到安静或超时
    session.write('$command\n');
    return _collectOutput(session, timeoutMs, onOutput: onOutput);
  }

/// 一次性会话：用注入的 launcher 起进程，轮询读，超时或退出即返回。
  ///
  /// 【2026-12-04 关键修复：必须用 _launcher，不能硬写 /bin/sh】
  ///   旧代码：
  ///     final sh = _cStr('/bin/sh');
  ///     final argv = _cPtrArray([sh, _cStr('-c'), _cStr(command), nullptr]);
  ///     _bind.spawn(master, sh, argv, _cStr('/'), nullptr);
  ///   spawn 出来的是 **Android 宿主 /bin/sh** —— uid=u0_a616、
  ///   PATH 只有 /system/bin、没有 python3/curl/git。AI 执行命令后
  ///   拿到的是手机本身的信息，然后当成「用户的环境」报告，
  ///   主人明明装好了 Cocoon 却被告知环境不全。这就是那个 bug。
  ///
  ///   现在用 _launcher：ProotTerminal 提供的启动参数是
  ///     exec(/system/bin/sh, [init-sandbox.sh, PREFIX, ROOTFS, NATIVELIB, WS, cmd])
  ///   由 init-sandbox.sh 做 11 个系统 bind + proot -r rootfs -0
  ///   --link2symlink --sysvipc -L，命令真正跑在容器里。
  ///
  ///   launcher 为 null（未注入）→ 明确报错，**绝不降级**。
  Future<String> _runOneShot(String command, int timeoutMs,
      {void Function(String)? onOutput}) async {
    final mk = _launcher;
    if (mk == null) {
      return '错误：共享终端未配置启动器，无法执行命令。\n'
          '（内部配置问题：TerminalLauncher 未注入。'
          '请把本行反馈给开发者。）';
    }

    final TerminalLauncher l;
    try {
      l = mk(command);
    } catch (e) {
      return '错误：构造启动参数失败：$e';
    }

    final master = _bind.open();
    if (master < 0) return '错误：pty open 失败';

    // ---- 组 argv：executable 作 argv[0]，后面跟 launcher 给的 args ----
    final exe = _cStr(l.executable);
    final argv = _cPtrArray([
      _cStr(l.executable), // argv[0]
      for (final a in l.args) _cStr(a),
      ffi.nullptr,
    ]);
    final cwd = _cStr(l.cwd);
    final env = l.env == null
        ? ffi.nullptr
        : _cPtrArray([
            for (final e in l.env!.entries) _cStr('${e.key}=${e.value}'),
            ffi.nullptr,
          ]);

    final pid = _bind.spawn(master, exe, argv, cwd, env);
    if (pid < 0) {
      return '错误：pty spawn 失败（exec ${l.executable}）';
    }

    final session = PtySession._(_bind, master, pid, _lib);
    final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
    final out = StringBuffer();
    var quietMs = 0;

    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final text = session.readText();
      if (text != null) {
        out.write(text);
        try {
          onOutput?.call(text);
        } catch (_) {}
        quietMs = 0;
      } else {
        quietMs += 50;
        // 连续 600ms 无输出且进程已退出 → 结束
        if (quietMs >= 600 && _processExited(pid)) break;
        // 连续 1200ms 无输出但进程还活着（交互式命令）→ 也结束本次收集
        if (quietMs >= 1200) break;
      }
    }
    session.kill();
    return out.toString().isEmpty ? '（无输出）' : out.toString();
  }

  /// 从共享 pty 收集输出直到安静或超时。
  Future<String> _collectOutput(PtySession session, int timeoutMs,
      {void Function(String)? onOutput}) async {
    final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
    final out = StringBuffer();
    var quietMs = 0;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final text = session.readText();
      if (text != null) {
        out.write(text);
        try {
          onOutput?.call(text);
        } catch (_) {}
        quietMs = 0;
      } else if (++quietMs >= 800) {
        break; // 800ms 无新输出 → 认为命令执行完
      }
    }
    return out.toString().isEmpty ? '（无输出）' : out.toString();
  }

  bool _processExited(int pid) {
    // waitpid WNOHANG：0 = 还在跑，pid = 已退出，-1 = 不是我们的子进程
    final r = _waitpidNoHang(pid);
    return r != 0;
  }

  int _waitpidNoHang(int pid) {
    // waitpid 不直接绑 so，用原生 waitpid（dart:ffi 不能调 libc？
    // 可以：DynamicLibrary.process() 里有）
    try {
      final libc = ffi.DynamicLibrary.process();
      final wp = libc.lookupFunction<
          ffi.Int32 Function(ffi.Int32, ffi.Pointer<ffi.Int32>, ffi.Int32),
          int Function(int, ffi.Pointer<ffi.Int32>, int)>('waitpid');
      final status = pffi.malloc<ffi.Int32>();
      try {
        return wp(pid, status, 1 /* WNOHANG */);
      } finally {
        pffi.malloc.free(status);
      }
    } catch (_) {
      return 0;
    }
  }

  // ---------------- C 字符串助手 ----------------

  ffi.Pointer<ffi.Char> _cStr(String s) {
    final units = utf8.encode(s);
    final p = pffi.malloc<ffi.Uint8>(units.length + 1);
    for (var i = 0; i < units.length; i++) {
      p[i] = units[i];
    }
    p[units.length] = 0;
    return p.cast<ffi.Char>();
  }

  ffi.Pointer<ffi.Pointer<ffi.Char>> _cPtrArray(List<ffi.Pointer<ffi.Char>> l) {
    final p = pffi.malloc<ffi.Pointer<ffi.Char>>(l.length);
    for (var i = 0; i < l.length; i++) {
      p[i] = l[i];
    }
    return p;
  }
}

/// 当前 so 文件名（jniLibs 方案：Android 按运行时 ABI 自动选，
///   固定叫 libshxpty.so，不再带 -arm64 后缀）。
String shxPtySoName() => 'libshxpty.so';