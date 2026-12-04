// ProotTerminal —— proot 容器内的共享终端执行器。
//
// 【调用链】
//   AI terminal 工具
//     → ProotTerminal.run()
//     → Process.start: proot -r <rootfs> -0 -b ... /bin/sh -c "<cmd>"
//   （用户手动开终端 UI 时才走 SharedTerminal 真 pty；
//    AI 工具负载是非交互的构建/编译/文本处理，Process 路径够用
//    且比 pty 轮询稳 —— 这是与一代 SandboxRunner 相同的取舍。）
//
// 【rootfs】
//   「下载环境」装好的用户态 rootfs。未安装时 isAvailable=false，
//   terminal 工具不暴露 —— 与一代一致：没装环境就没有终端工具。
//
// 【为什么不用 -R（重要）】
//   proot 的 -R = -r + 一串「推荐 bind」，但那串是给 Termux 这种
//   「rootfs 缺文件」场景设计的，会把宿主的 /etc/hosts、
//   /etc/passwd、/etc/group 盖到容器里 —— 我们的 Cocoon AI OS 是
//   完整 Debian，用户表和主机名都是自己的，被 Android 覆盖会出问题。
//   所以这里用 -r 自己逐个 -b，精确控制哪些该来自宿主。
//
// 【/proc 怎么处理（主人 2026-12-02 追问 + 实测修正）】
//   /proc 是内核虚拟文件系统，rootfs 里放空目录毫无意义。
//   必须把宿主的 /proc bind 进来，服务才能拿到 /proc/self/*、
//   /proc/cpuinfo、/proc/meminfo 这些。
//
//   【Android 上的真实权限边界（2026-12-02 本机实测，不是推测）】
//     /proc/1/            → Permission denied（Android init，SELinux 拦）
//     /proc/[0-9]*        → 只有 9 个目录（hidepid + 同 uid 隔离）
//     这 9 个的 cmdline   → 全部可读
//     /proc/self/         → 49 个条目全部可读
//     /proc/loadavg       → 可读
//     /proc/stat          → 可读（全局 CPU 时间）
//     /proc/uptime        → 可读
//     /proc/meminfo       → 可读（MemTotal 3.57GB）
//     /proc/cpuinfo       → 可读（8 核）
//
//   【所以容器里的实际效果】
//     nproc        → 8          ✅ 真实核数，编译能并行
//     free -h      → 真实内存    ✅
//     ps aux       → 只有容器自己的进程（干净，看不到整个 Android）
//     cat /proc/1/ → Permission denied（正常，容器里也没有 PID 1）
//
//   做不到的：写 /proc/sys/*（无权限）、cgroup 隔离、PID namespace
//   —— 这是 proot 的物理上限，不是配置问题。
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

  /// 【已安装判定：全盘搜索，不猜路径】
  ///   2026-12-04 主人反馈「我下载了环境，它还说没下载」。
  ///   上一版只扫 rootfsPath 的**兄弟目录**，命中不了更深的
  ///   <support>/workspaces/wsXXX/rootfs 。所以改成：
  ///     1) 先看 rootfsPath（<support>/rootfs，本轮正确位置）
  ///     2) 再在 <support> 下**递归两层**找任何叫 rootfs 且真有 shell 的目录
  ///   代价：一次最多几百个目录项，isAvailable 只在建 registry 时调，
  ///   不影响流式性能。
  List<String> get _candidates {
    final out = <String>[rootfsPath];

    void tryAdd(String p) {
      if (p != rootfsPath && !out.contains(p) && _looksLikeRootfs(p)) {
        out.add(p);
      }
    }

    try {
      // rootfsPath 的父目录（一般是 <support>）
      final support = File(rootfsPath).parent;
      if (support.existsSync()) {
        // 第一层：<support>/*/rootfs
        for (final e in support.listSync(followLinks: false)) {
          if (e is! Directory) continue;
          tryAdd('${e.path}/rootfs');
          // 第二层：<support>/*/*/rootfs（workspaces/wsXXX/rootfs 在这里）
          try {
            for (final e2 in e.listSync(followLinks: false)) {
              if (e2 is! Directory) continue;
              tryAdd('${e2.path}/rootfs');
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
    return out;
  }

  /// 实际生效的 rootfs（优先 rootfsPath，其次旧路径）。
  String get resolvedRootfs {
    for (final p in _candidates) {
      if (_looksLikeRootfs(p)) return p;
    }
    return rootfsPath;
  }

  /// rootfs 是否有真 shell（不只看目录存在，避免装了半截也当可用）。
  bool _looksLikeRootfs(String dir) {
    try {
      if (!Directory(dir).existsSync()) return false;
      final sh = File('$dir/bin/sh');
      final dash = File('$dir/usr/bin/dash');
      final bash = File('$dir/usr/bin/bash');
      return sh.existsSync() || dash.existsSync() || bash.existsSync();
    } catch (_) {
      return false;
    }
  }

  /// libshxpty.so 路径（保留引用：终端 UI 直接用 SharedTerminal）。
  final String? ptySoPath;

  SharedTerminal? _shared;

  /// rootfs 的父目录（= workspace）。/tmp /dev/shm 的替身放这里。
  ///   必须用 resolvedRootfs：旧路径生效时，tmp/shm 也要落在旧目录旁边，
  ///   否则 proot 起来后 /tmp 指向一个不存在的父目录。
  String get _base => File(resolvedRootfs).parent.path;

  /// Android 没有 /tmp，用 App 私有目录顶替容器内的 /tmp。
  String get _tmpDir => '$_base/tmp';

  /// Android 没有 /dev/shm，同上。
  String get _shmDir => '$_base/shm';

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
      // 【必须是 resolvedRootfs，不能只看 rootfsPath】
      //   工具列表是否暴露 terminal / terminal_screen 完全取决这一句。
      //   旧版 APK 装在 <workspace>/rootfs，新代码期望 <support>/rootfs，
      //   只判 rootfsPath 会让「装了环境但没 terminal」（2026-12-04 实测）。
      return File(prootPath).existsSync() && _looksLikeRootfs(resolvedRootfs);
    } catch (_) {
      return false;
    }
  }

  /// 组 proot 命令行。
  ///
  /// 【bind 策略 —— 每一行都有理由】
  ///   /proc /sys /dev /dev/pts  ← 内核虚拟文件系统，必须来自宿主
  ///   $_tmpDir → /tmp           ← Android 无 /tmp
  ///   $_shmDir → /dev/shm       ← Android 无 /dev/shm
  ///   /etc/resolv.conf          ← DNS，不绑就解析不了域名
  ///
  /// 【故意不绑的】
  ///   /etc/hosts    → 用 Cocoon 自己的（hostname = cocoon）
  ///   /etc/passwd   → 用 Cocoon 自己的（root 用户表完整）
  ///   /etc/group    → 同上
  ///   /etc/hostname → 同上
  List<String> prootArgs(String command) => [
        prootPath,
        '-r', resolvedRootfs, // ← 不用 -R，见文件头说明；用 resolved 兼容旧路径
        '-0',
        '-w', '/root',

        // ① 内核虚拟文件系统
        '-b', '/proc',
        '-b', '/sys',
        '-b', '/dev',
        '-b', '/dev/pts',

        // ② Android 缺失的挂载点，用 App 私有目录顶替
        '-b', '$_tmpDir:/tmp',
        '-b', '$_shmDir:/dev/shm',

        // ③ DNS（不绑的话 curl/wget/apt 全部 "Temporary failure
        //    in name resolution"）
        //    路径由 _ensureBindDirs() 动态决定：
        //    宿主有 /etc/resolv.conf 就绑宿主的，没有就绑自造的。
        '-b', '$_resolvPath:/etc/resolv.conf',

        // ④ 进程退出时连带清理，避免 App 被杀后留一堆僵尸 proot
        '--kill-on-exit',

        '/bin/sh', '-c', command,
      ];

  /// 确保 bind 用的替身目录存在（幂等，每次 run 前调一次）。
  ///
  /// 【resolv.conf 为什么要单独处理（血泪坑）】
  ///   Android 的 DNS 由 netd 管，**通常根本没有 /etc/resolv.conf**。
  ///   直接 `-b /etc/resolv.conf` 会让 proot 报
  ///   「bind source does not exist」然后整个容器起不来。
  ///   所以：宿主有就绑宿主的；没有就自己造一个放在 workspace，
  ///   绑自己造的。两条路都必须能走通。
  Future<void> _ensureBindDirs() async {
    for (final p in [_tmpDir, _shmDir]) {
      try {
        final d = Directory(p);
        if (!d.existsSync()) await d.create(recursive: true);
      } catch (_) {
        // 创建失败不阻塞，proot 会因为 bind 源不存在而报错，
        // 错误会正常回显给 AI，不用在这里吞掉。
      }
    }

    // 宿主的 resolv.conf 在就不管，直接用
    final hostResolv = File('/etc/resolv.conf');
    if (hostResolv.existsSync()) {
      _resolvPath = '/etc/resolv.conf';
      return;
    }

    // 宿主没有 → 自己造一份（国内可用 DNS + 一个公共备用）
    final local = File('$_base/resolv.conf');
    try {
      if (!local.existsSync() ||
          local.lengthSync() == 0) {
        await local.writeAsString(
          'nameserver 223.5.5.5\n'
          'nameserver 119.29.29.29\n'
          'nameserver 8.8.8.8\n',
          flush: true,
        );
      }
    } catch (_) {
      // 写不出来也不阻塞：proot 会因为源不存在而报错，
      // 报错会回显给 AI，比在这里静默吞掉更有用。
    }
    _resolvPath = local.path;
  }

  /// 实际要 bind 的 resolv.conf 路径（宿主 or 自造）。
  String _resolvPath = '/etc/resolv.conf';

  @override
  Future<String> run(String command, {int timeoutMs = 30000}) async {
    await _ensureBindDirs();

    // 【主通道：共享 pty（照一代 TerminalService.executeOnSharedPty）】
    //   AI 的命令打进与用户终端 UI 相同的那条 pty：
    //     · cwd 保留 —— 用户 cd 过后 AI 在同一目录，一代语义
    //     · 用户实时看到 AI 在跑什么，可打断
    //   没开过终端 UI / so 未部署 → 回退一次性 Process（旧路径）
    final shared = this.shared;
    if (shared != null) {
      return shared.run(command, timeoutMs: timeoutMs);
    }
    return _runViaProcess(command, timeoutMs);
  }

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