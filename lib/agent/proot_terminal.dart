// ProotTerminal —— proot 容器内的共享终端执行器。
//
// 【调用链】
//   AI terminal 工具
//     → ProotTerminal.run()
//     → Process.start: proot -R <rootfs> -0 /bin/sh -c "<cmd>"
//   （用户手动开终端 UI 时才走 SharedTerminal 真 pty；
//    AI 工具负载是非交互的构建/编译/文本处理，Process 路径够用
//    且比 pty 轮询稳 —— 这是与一代 SandboxRunner 相同的取舍。）
//
// 【rootfs】
//   「下载环境」装好的用户态 rootfs。未安装时 isAvailable=false，
//   terminal 工具不暴露 —— 与一代一致：没装环境就没有终端工具。
//
// 【proot 参数】（一代 SandboxRunner 同款语义）
//   -R rootfs  : 根目录映射
//   -0         : fake root
//   -w /root   : 容器内起始目录
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'shared_pty_ffi.dart';
import 'tool_registry.dart' show TerminalExecutor;

class ProotTerminal implements TerminalExecutor {
  ProotTerminal({
    required this.prootPath,
    required this.rootfsPath,
    this.ptySoPath,
  });

  final String prootPath;
  final String rootfsPath;

  /// libshxpty.so 路径（保留引用：终端 UI 直接用 SharedTerminal）。
  final String? ptySoPath;

  SharedTerminal? _shared;

  /// 惰性加载共享终端 so（给终端 UI 用，非本执行器路径）。
  SharedTerminal? get shared {
    if (_shared == null && ptySoPath != null) {
      _shared = SharedTerminal.tryLoad(ptySoPath!);
    }
    return _shared;
  }

  @override
  bool get isAvailable {
    try {
      return File(prootPath).existsSync() &&
          Directory(rootfsPath).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// 组 proot 命令行。
  List<String> prootArgs(String command) => [
        prootPath,
        '-R', rootfsPath,
        '-0',
        '-w', '/root',
        '/bin/sh', '-c', command,
      ];

  @override
  Future<String> run(String command, {int timeoutMs = 30000}) =>
      _runViaProcess(command, timeoutMs);

  /// 进程路径：Process.start 起 proot，收集 stdout/stderr，超时 SIGKILL。
  Future<String> _runViaProcess(String command, int timeoutMs) async {
    final args = prootArgs(command);
    final p = await Process.start(
      args.first,
      args.sublist(1),
      environment: {
        // PROOT_TMP_DIR 必须落在 App 可写目录（默认 /tmp 不可写会炸）
        'PROOT_TMP_DIR':
            '${Directory.systemTemp.path}/proot-tmp',
        'HOME': '/root',
        'PATH':
            '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
        'LANG': 'C.UTF-8',
        'TERM': 'xterm-256color',
      },
    );

    final out = StringBuffer();
    final err = StringBuffer();
    // systemEncoding = UTF-8 宽松解码（dart:convert 内置，坏字节不炸）
    final so = p.stdout
        .transform(systemEncoding.decoder)
        .listen(out.write);
    final se = p.stderr
        .transform(systemEncoding.decoder)
        .listen(err.write);

    var killed = false;
    final timer = Timer(Duration(milliseconds: timeoutMs), () {
      killed = true;
      p.kill(ProcessSignal.sigkill);
    });

    final code = await p.exitCode;
    timer.cancel();
    await so.asFuture<void>();
    await se.asFuture<void>();
    so.cancel();
    se.cancel();

    final body = out.toString().trim();
    final errs = err.toString().trim();
    if (killed) {
      return '$body\n（超时 ${timeoutMs}ms 被终止）'
          '${errs.isEmpty ? '' : '\n[stderr] $errs'}';
    }
    if (code != 0 && errs.isNotEmpty) {
      return body.isEmpty
          ? '退出码 $code\n[stderr] $errs'
          : '$body\n[stderr] $errs（退出码 $code）';
    }
    return body.isEmpty ? '（无输出，退出码 $code）' : body;
  }
}