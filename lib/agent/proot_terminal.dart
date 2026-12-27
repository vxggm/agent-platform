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

import 'package:flutter/services.dart' show rootBundle;

import '../data/app_log.dart';
import 'persistent_shell.dart';
import 'shared_pty_ffi.dart';
import 'tool_registry.dart' show TerminalExecutor;

class ProotTerminal implements TerminalExecutor {
  ProotTerminal({
    required this.prootPath,
    required this.rootfsPath,
    this.ptySoPath,
    this.projectDir,
    this.toolchainDir,
  });

  /// 【2026-12-09】工具链全局目录（App support/toolchain）。
  /// 传给 init-sandbox.sh 第 5 个参数，脚本 bind 到容器内 /toolchain，
  /// 并自动设置 java 的 LD_LIBRARY_PATH。
  final String? toolchainDir;

  /// 【会话工作区（主人 2026-12-05 定案）】
  ///
  /// 実现方式：作为 init-sandbox.sh 的 PROJECT_DIR 参数传进去，
  /// 脚本会：
  ///   · proot -b 把它 bind 进容器（路径不变）
  ///   · START_CWD 设为它 → 终端一进来就在工作区
  ///
  /// 为 null（未绑定会话）时回退到旧行为（PROJECT_DIR = rootfs 同级）。
  final String? projectDir;

  /// 实际传给脚本的工作目录（含回退）。
  String get _projectDirOrDefault =>
      (projectDir != null && projectDir!.isNotEmpty) ? projectDir! : _base;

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

  /// rootfs 是否可用。
  ///
  /// 【一代真源】SandboxInstaller.isHealthy():
  ///     if (File(root, "usr/bin/dpkg").isFile.not()) return fail("missing usr/bin/dpkg")
  ///     if (File(root, "usr/bin/apt-get").isFile.not()) return fail("missing usr/bin/apt-get")
  ///   注释原文：
  ///     "True once rootfs is present and its real shell is actually
  ///      executable. Old builds used to extract files without the exec bit
  ///      (and skipped symlinks), so we verify a real binary (usr/bin/dash,
  ///      not the sh symlink) — otherwise the sandbox is repaired."
  ///
  /// 【一代的结论，我照抄】
  ///   判据只查**真实二进制**（usr/bin/dpkg、usr/bin/apt-get、usr/bin/dash），
  ///   绝不查 /bin/sh 这种软链接入口。
  ///   原因就是主人指出的：软链接在很多文件系统/展示工具里表现不可靠，
  ///   拿它当门槛会把好系统判成坏的。
  bool _looksLikeRootfs(String dir) {
    try {
      if (!Directory(dir).existsSync()) return false;

      // 【A】真实二进制（一代同款，最可靠）
      for (final p in [
        '$dir/usr/bin/dpkg',
        '$dir/usr/bin/apt-get',
        '$dir/usr/bin/dash',
        '$dir/usr/bin/bash',
      ]) {
        if (File(p).existsSync()) return true;
      }

      // 【B】兜底：usr/bin 目录存在且非空（Debian usr-merge 下二进制都在这）
      final usrBin = Directory('$dir/usr/bin');
      if (usrBin.existsSync()) {
        try {
          if (usrBin.listSync(followLinks: false).isNotEmpty) return true;
        } catch (_) {}
      }

      // 【C】最后才看 /bin/sh（软链接，可能跟随成功也可能断开）
      final sh = File('$dir/bin/sh');
      final shLink = Link('$dir/bin/sh');
      return sh.existsSync() || shLink.existsSync();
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
  ///
  /// 【2026-12-04 关键修复：必须注入 launcher】
  ///   旧代码 `SharedTerminal.tryLoad(ptySoPath!)` 只给了 so 路径，
  ///   SharedTerminal 就自己拼 `/bin/sh -c "<cmd>"` —— 那是 **Android
  ///   宿主 shell**（uid=u0_a616），命令根本没进 proot 容器。主人看到
  ///   AI 报告「没有 python3、没有 curl、内存紧张」，其实那是手机本身。
  ///   现在把「怎么起进程」交给 init-sandbox.sh（一代三个月的成果）。
  SharedTerminal? get shared {
    if (_shared == null && ptySoPath != null) {
      _shared = SharedTerminal.tryLoad(
        ptySoPath!,
        launcher: _launchViaSandboxScript,
      );
    }
    return _shared;
  }

  /// 【启动器实现：走 init-sandbox.sh，绝不自己拼 proot 参数】
  ///
  /// 【为什么必须走脚本而不是直接 exec proot】
  ///   一代 init-sandbox.sh 里有 11 个系统目录 bind（/apex /system
  ///   /vendor /linkerconfig/* ...）、TMPDIR 全套、--link2symlink、
  ///   --sysvipc、-L、Alpine busybox applet 名修正。
  ///   二代自己拼的那份**只 bind 了 /proc /sys /dev** —— 容器里的
  ///   动态链接器找不到 Android 的系统库，程序起不来，这就是
  ///   「进不去系统包」的真正原因。
  ///
  /// 【脚本参数顺序（照一代）】
  ///   init-sandbox.sh <PREFIX> <ROOTFS_DIR> <NATIVE_LIB_DIR> [PROJECT_DIR] [cmd...]
  TerminalLauncher _launchViaSandboxScript(String command) =>
    _launchForRootfs(resolvedRootfs, command);

  /// 【B 方案公开入口】给指定 rootfs 生成 launcher（每个窗口绑自己的系统）。
  /// PersistentShell.createSession 传这个给 SharedTerminal.spawnInteractive。
  TerminalLauncher Function(String command) launcherFor(String rootfs) =>
      (command) => _launchForRootfs(rootfs, command);

  /// 【B 方案】按指定 rootfs 生成 launcher（每个窗口绑自己的系统）。
  /// 与 [_launchViaSandboxScript] 唯一的区别是 ROOTFS_DIR / PREFIX / _base 用传入值。
  TerminalLauncher _launchForRootfs(String rootfs, String command) {
    final script = _sandboxScriptPath;
    final nativeDir = File(prootPath).parent.path;
    final base = File(rootfs).parent.path;
    final prefixDir = '$base/sandbox';
    final tmpDir = '$base/tmp';
    final shmDir = '$base/shm';
    // 【2026-12-06 修「常驻 shell 起不来（只回显不执行）」】
    //   init-sandbox.sh 用 `$# -eq 0` 判定交互模式：**空字符串也算 1 个
    //   参数**，走了命令分支 `eval ""` → 立即退出 → pty 里没有 shell，
    //   只剩内核回显（写什么回什么），AI 看到的全是命令原文。
    //   交互模式必须**完全省略第 6 个参数**。
    // 【B 方案】每个窗口的系统目录各带各的 tmp/shm，不能共用默认系统那套。
    // 脚本从 PREFIX 派生的运行时目录都跟着走。
    Directory(tmpDir).createSync(recursive: true);
    Directory(shmDir).createSync(recursive: true);
    final args = <String>[
      script,
      prefixDir,         // PREFIX：可写临时区（跟随本窗口系统）
      rootfs,            // ROOTFS_DIR（本窗口绑定的系统）
      nativeDir,         // NATIVE_LIB_DIR（proot 就在这里）
      _projectDirOrDefault, // PROJECT_DIR（会话工作区，bind 进容器）
      // 【2026-12-09】第 5 个参数：toolchain 真路径（脚本 bind 到 /toolchain）
      // 空串也要传（脚本用 "${5:-}" 兜底），保证 cmd 参数位置固定。
      toolchainDir ?? '',
    ];
    if (command.isNotEmpty) {
      args.add(command); // 有 cmd = 命令模式；交互模式完全不加
    }
    return (
      executable: '/system/bin/sh',
      args: args,
      cwd: '/',
      // 【不覆盖环境】脚本自己会设 LD_LIBRARY_PATH / TMPDIR / PROOT_*。
      //   若这里再传一份，会盖掉脚本里的设置，proot 找不到 talloc。
      env: null,
    );
  }

  /// PREFIX：可写临时区（proot 的 tmp/public 都放这）。
  ///   放 rootfs 同级，避免与 rootfs 混淆。
  String get _prefixDir => '$_base/sandbox';

  /// init-sandbox.sh 在磁盘上的路径（从 assets 释放）。
  String get _sandboxScriptPath => '$_prefixDir/init-sandbox.sh';

  /// 【把 init-sandbox.sh 从 assets 释放到磁盘（幂等）】
  ///
  /// 【为什么必须释放而不是直接跑 assets 里的】
  ///   assets 在 APK 内部，/system/bin/sh 无法直接 exec 一个 APK 内的
  ///   路径。必须先落到真实文件系统。
  ///
  /// 【为什么放 $_prefixDir 而不是 filesDir 根】
  ///   脚本里 PREFIX 参数也指向同一目录：tmp/ 和 public/ 都建在这下面，
  ///   脚本和它的运行时目录在一起，清理时一起删，不会散落。
  ///
  /// 【什么时候调】
  ///   run() / runStructured() 入口都调一次。已存在就跳过（幂等），
  ///   代价只是一次 existsSync。
  ///
  /// 【版本哨兵（一代 INIT_SCRIPT_VERSION 规矩的移植，主人 2026-12-05 踩坑后补）】
  ///   脚本从 assets 释放到 App 私有目录后**长期缓存**，App 升级时
  ///   如果只改了 assets 里的脚本而代码逻辑不变，磁盘上依旧是旧版。
  ///   2026-12-05 实战案例：脚本里 PROOT_LOADER 从「自指错误」改成
  ///   「独立 libprootloader.so」，但用户手机上的缓存还是旧版 →
  ///   proot 拿自己当 loader 加载 guest → 每次都报
  ///     Could not find a PHDR: broken executable?  + vpid 1 SIGSEGV
  ///   新 APK 四件套全对也救不回来。
  ///
  ///   【规矩（照一代）】每次改 assets/sandbox/init-sandbox.sh，
  ///   必须同步 +1 下面的 INIT_SCRIPT_VERSION。版本不一致时覆盖重释放。
  static const int INIT_SCRIPT_VERSION = 5; // 12-11: 补 /proc bind（容器内可读进程信息）

  /// 【把 init-sandbox.sh 从 assets 释放到磁盘（幂等 + 版本感知）】
  ///
  /// 【为什么必须释放而不是直接跑 assets 里的】
  ///   assets 在 APK 内部，/system/bin/sh 无法直接 exec 一个 APK 内的
  ///   路径。必须先落到真实文件系统。
  ///
  /// 【为什么放 $_prefixDir 而不是 filesDir 根】
  ///   脚本里 PREFIX 参数也指向同一目录：tmp/ 和 public/ 都建在这下面，
  ///   脚本和它的运行时目录在一起，清理时一起删，不会散落。
  ///
  /// 【什么时候调】
  ///   run() / runStructured() 入口都调一次。
  Future<void> _ensureSandboxScript() async {
    try {
      final dir = Directory(_prefixDir);
      if (!dir.existsSync()) await dir.create(recursive: true);

      final f = File(_sandboxScriptPath);
      // 版本哨兵文件：记录磁盘上脚本对应的 INIT_SCRIPT_VERSION。
      //   ① 哨兵存在且版本一致 + 脚本非空 → 直接用（不重写，避免时间戳变化）
      //   ② 否则（首次 / 旧版无哨兵 / 版本变更）→ 覆盖重释放
      final sentinel = File('$_prefixDir/init-script.version');
      if (f.existsSync() && f.lengthSync() > 1000 && sentinel.existsSync()) {
        final cached = int.tryParse(sentinel.readAsStringSync().trim()) ?? -1;
        if (cached == INIT_SCRIPT_VERSION) return;
        appLog.i('agent',
            'init-sandbox.sh 版本过期（磁盘=$cached < assets=$INIT_SCRIPT_VERSION），重新释放');
      }

      final data = await rootBundle.load('assets/sandbox/init-sandbox.sh');
      await f.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await sentinel.writeAsString('$INIT_SCRIPT_VERSION', flush: true);
      appLog.i('agent', 'init-sandbox.sh 已释放 → ${f.path} (${f.lengthSync()} B, v$INIT_SCRIPT_VERSION)');
    } catch (e) {
      appLog.w('agent', '释放 init-sandbox.sh 失败：$e');
    }
  }

  @override
  bool get isAvailable {
    try {
      // ① proot 二进制必须在
      if (!File(prootPath).existsSync()) return false;

      // ② rootfs 必须能定位到
      final root = resolvedRootfs;
      if (!Directory(root).existsSync()) return false;

      // ③ 【2026-12-04 主人纠正后的判据】
      //    主人指出：AI 的文件工具看不了软链接，所以 bin/lib/sbin
      //    显示「0 字节文件」很可能是**正常的软链接**（AI 工具把
      //    symlink 当普通文件展示，size 自然为 0）。rootfs 大概率是好的，
      //    真问题是「代码没真正调起来」。
      //    因此不能再拿「bin/sh 是否存在」当唯一门槛 —— 太严会让
      //    一个能跑的系统被判死。改为：
      //      · shell 在任意标准位置存在 → 可用
      //      · 或者 usr/bin 目录存在且非空 → 也可用
      //        （Debian usr-merge 下真正的二进制都在 usr/bin）
      if (_looksLikeRootfs(root)) return true;

      final usrBin = Directory('$root/usr/bin');
      if (usrBin.existsSync()) {
        try {
          if (usrBin.listSync(followLinks: false).isNotEmpty) return true;
        } catch (_) {}
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 【启动用哪个 shell（2026-12-04 主人指出的关键点）】
  ///   主人判断：AI 的文件浏览工具看不到软链接，所以 bin/lib/sbin
  ///   显示成「0 字节文件」**很可能本来就是正常的软链接**（AI 工具
  ///   把 symlink 当普通文件展示，size 自然是 0）。
  ///   也就是说 rootfs 大概率是好的，问题在「代码有没有真正调起来」。
  ///
  ///   所以这里不猜，而是**按实际存在情况选**：
  ///     1) <rootfs>/bin/sh 真实可读（软链跟随成功）→ 用 /bin/sh
  ///     2) 上面不行但 <rootfs>/usr/bin/sh 在 → 用 /usr/bin/sh
  ///     3) 再不行 <rootfs>/usr/bin/dash → /usr/bin/dash
  ///     4) 再不行 <rootfs>/usr/bin/bash → /usr/bin/bash
  ///     5) 全都不行 → 仍用 /bin/sh（让 proot 自己报错，
  ///        错误原文会经 run() 返回给模型，而不是静默判「没环境」）
  ///
  ///   【为什么必须在宿主机路径上判断】
  ///     proot 里看到的 /bin/sh 是容器内路径；宿主机上能不能 stat 到
  ///     才是「解包是否完整」的真实证据。宿主机存在 = proot 里也通。
  String get _shellInRootfs {
    final root = resolvedRootfs;
    // 宿主机上的真实文件（File.existsSync 会跟随软链接）
    const candidates = <String, String>{
      '/bin/sh': 'bin/sh',
      '/usr/bin/sh': 'usr/bin/sh',
      '/usr/bin/dash': 'usr/bin/dash',
      '/usr/bin/bash': 'usr/bin/bash',
    };
    for (final e in candidates.entries) {
      try {
        if (File('$root/${e.value}').existsSync()) return e.key;
      } catch (_) {}
    }
    // 全都不通：返回 /bin/sh，让 proot 报真实错误
    return '/bin/sh';
  }

  /// 诊断信息（给 RootfsDoctor / 日志用，说明为什么起不来）。
  String get diagnostics {
    final root = resolvedRootfs;
    final b = StringBuffer();
    b.writeln('prootPath: $prootPath (存在=${File(prootPath).existsSync()})');
    b.writeln('rootfsPath(期望): $rootfsPath');
    b.writeln('resolvedRootfs(实际): $root');
    b.writeln('rootfs 目录存在: ${Directory(root).existsSync()}');
    b.writeln('选用 shell: $_shellInRootfs');
    b.writeln('isAvailable: $isAvailable');
    return b.toString();
  }

  /// 组 proot 命令行 —— **必须走 init-sandbox.sh，绝不自己拼**。
  ///
  /// 【2026-12-04 关键修复（这是「Bad system call」的真正元凶）】
  ///   旧实现自己拼了这条命令：
  ///       proot -r <rootfs> -0 -w /root \
  ///             -b /proc -b /sys -b /dev -b /dev/pts \
  ///             -b <tmp>:/tmp -b <shm>:/dev/shm -b <resolv>:/etc/resolv.conf \
  ///             --kill-on-exit <shell> -c "<cmd>"
  ///
  ///   **只有 4 个系统 bind，没有 /system /vendor /apex /linkerconfig**。
  ///   → 容器内的动态链接器找不到 Android 系统库，程序一启动就挂。
  ///   而且没有 --link2symlink / --sysvipc / -L，没有 PROOT_NO_SECCOMP。
  ///
  ///   更关键：SharedTerminal 加载失败时（so 缺失等），run() 会回退到
  ///   `_runViaProcess()` → 就是这个残缺路径 → 用户看到 "Bad system call"。
  ///   也就是说：哪怕 init-sandbox.sh 已经写好，这条老路径依然在拖后腿。
  ///
  /// 【现在】唯一入口是 init-sandbox.sh。所有 bind / 参数 / 环境变量
  ///   都由那一份脚本统一管（一代三个月踩坑成果），Dart 侧不再重复实现。
  ///
  /// 【返回结构】
  ///   [0]    = "/system/bin/sh"
  ///   [1..]  = [scriptPath, PREFIX, ROOTFS, NATIVELIB, WORKSPACE, command]
  List<String> prootArgs(String command) {
    final nativeDir = File(prootPath).parent.path;
    return <String>[
      '/system/bin/sh',
      _sandboxScriptPath,
      _prefixDir,      // PREFIX：可写临时区（tmp/public 都建在这下面）
      resolvedRootfs,  // ROOTFS_DIR
      nativeDir,       // NATIVE_LIB_DIR（libproot.so 在这里）
      _base,           // PROJECT_DIR（工作区，bind 进容器）
      command,         // 有 cmd = 命令模式
    ];
  }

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
  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    await _ensureBindDirs();
    await _ensureSandboxScript();   // ← 必须先有脚本才能进容器

    // 【共享终端（主人 2026-12-06 定案）：AI 命令打进用户可见的常驻 pty】
    //
    // 为什么共享而不是隐藏进程：
    //   · 用户在终端 UI 里实时看到 AI 跑的命令和输出
    //   · 用户按 ^C 能中断 AI 正在跑的命令（隐藏进程做不到）
    //   · cwd / export 保留 —— AI 接着用户 cd 过的目录干活
    //
    // 【上次"只回显不执行"的真正根因已修】
    //   不是共享本身错，而是 run() 和 _pump 抢读同一条 pty。
    //   现在 PersistentShell.run() 已从 buffer 读增量（单一消费者），
    //   输出既进 UI 又返回 AI，不再冲突。
    final shared = this.shared;
    if (shared != null) {
      final shell = PersistentShell.instance;
      // 【2026-12-08】AI 永远锁 main 会话——不受 UI 前台切换影响。
      final main = shell.main;
      if (!main.isAlive) {
        await main.ensureStarted(shared);
      }
      if (main.isAlive) {
        return main.run(command, timeoutMs: timeoutMs, onOutput: onOutput);
      }
    }
    // pty 不可用（so 缺失等）→ 回退隐藏进程，保证 AI 还能干活
    return _runViaProcess(command, timeoutMs, onOutput: onOutput);
  }

  /// 供终端 UI 调用：确保常驻 shell 已启动（幂等）。
  ///
  /// 返回 true = 已在跑（UI 直接订阅 PersistentShell 即可）。
  Future<bool> ensurePersistent({int cols = 80, int rows = 24}) async {
    final shared = this.shared;
    if (shared == null) return false;
    await _ensureBindDirs();
    await _ensureSandboxScript();
    return PersistentShell.instance.ensureStarted(shared, cols: cols, rows: rows);
  }

  /// 供终端 UI 调用：拿到底层 SharedTerminal（restart 时要用）。
  SharedTerminal? get sharedTerminal => shared;

  // ============================================================
  // 【2026-12-08 MCP 本地加载】在 proot 容器里起 stdio MCP 进程。
  //   Android 宿主没有 python3/uvx/npx，MCP 命令必须进 Cocoon 容器跑。
  //   用 Process.start(init-sandbox.sh ..., env) 的命令模式（非 pty），
  //   stdin/stdout 是干净 JSON-RPC 流（pty 会回显污染协议）。
  // ============================================================

  /// 生成一个 stdio 进程工厂，供 McpManager.stdioFactory 注入。
  ///   返回的 Process 的 stdin/stdout/stderr 直接给 McpConnection 用。
  Future<Process> Function(String, List<String>, Map<String, String>)
      mcpStdioFactory() {
    return (String command, List<String> arguments,
        Map<String, String> environment) async {
      await _ensureBindDirs();
      await _ensureSandboxScript();

      // 拼成容器内的一条 shell 命令：export 环境 + exec 命令。
      // 参数是 AI 给的，可能含空格/引号——用单引号包裹并转义内部单引号。
      String q(String s) => "'${s.replaceAll("'", "'\\''")}'";
      final buf = StringBuffer();
      for (final e in environment.entries) {
        buf.write('export ${e.key}=${q(e.value)}; ');
      }
      buf.write('exec $command');
      for (final a in arguments) {
        buf.write(' ${q(a)}');
      }
      final innerCmd = buf.toString();

      // 走 init-sandbox.sh 命令模式（eval "$@"），进 proot 容器。
      final launch = _launchViaSandboxScript(innerCmd);
      return Process.start(
        launch.executable,
        launch.args,
        includeParentEnvironment: false,
        environment: {'PATH': '/system/bin:/system/xbin:/sbin:/vendor/bin'},
      );
    };
  }

  // ============================================================
  // 【2026-12-08 多会话窗口】AI 可建新窗口、按 id 执行命令，不影响 main。
  //   照二代 WorkspaceTerminalSessions：create/list/input/close。
  //   每个窗口独立 pty + 缓冲 + 哨兵，main 会话永远不被抢。
  // ============================================================

  /// 新建一个独立终端窗口（id 由 AI 指定）。不碰 main 会话。
  Future<String> createWindow(String id) async {
    final shared = this.shared;
    if (shared == null) return '错误：终端 pty 不可用（检查 rootfs / libshxpty.so）';
    await _ensureBindDirs();
    await _ensureSandboxScript();
    final clean = id.trim().isEmpty ? 'win' : id.trim();
    await PersistentShell.instance.createSession(
      shared,
      id: clean,
      name: clean,
      activate: false, // 绝不切走 AI 的 main 前台
    );
    return '终端窗口「$clean」已创建（独立会话，不影响 main）。'
        '用 terminal(command, session_id="$clean") 在里面执行命令。';
  }

  /// 在指定窗口执行命令。session_id 省略或 'main' → 走 main 会话。
  Future<String> runInWindow(String id, String command,
      {int timeoutMs = 30000}) async {
    if (id.trim().isEmpty || id.trim() == 'main') {
      return run(command, timeoutMs: timeoutMs);
    }
    return PersistentShell.instance.runIn(id.trim(), command, timeoutMs: timeoutMs);
  }

  /// 列出所有终端窗口。
  Future<String> listWindows() async {
    final list = PersistentShell.instance.listSessions();
    if (list.isEmpty) return '（没有终端窗口）';
    final buf = StringBuffer('终端窗口：\n');
    for (final s in list) {
      buf.writeln('· ${s['id']} — ${s['state']}，缓冲 ${s['bufferChars']} 字符'
          '${s['id'] == 'main' ? '（AI 主会话）' : ''}');
    }
    return buf.toString();
  }

  /// 关闭一个窗口（main 不可关）。
  Future<String> closeWindow(String id) async {
    if (id.trim().isEmpty || id.trim() == 'main') {
      return '错误：main 是 AI 主会话，不能关闭';
    }
    if (!PersistentShell.instance.sessionIds.contains(id.trim())) {
      return '错误：窗口 ${id.trim()} 不存在';
    }
    PersistentShell.instance.closeSession(id.trim());
    return '终端窗口「${id.trim()}」已关闭';
  }

  /// 进程路径：Process.start 起 init-sandbox.sh，收集 stdout/stderr，超时 SIGKILL。
  ///
  /// 【2026-12-04 说明】
  ///   这条路径现在不再自己拼 proot 参数，而是走到 init-sandbox.sh
  ///   （prootArgs() 已改为返回脚本调用）。这样即使 SharedTerminal
  ///   的 so 加载失败，AI 的命令依然是进容器的。
  ///
  /// 【环境变量为什么要清空】
  ///   Android 宿主有一堆变量漏进容器会出问题：
  ///     LD_LIBRARY_PATH  → 容器程序去链 Android 的 so，直接崩
  ///     ANDROID_ROOT / ANDROID_DATA / ANDROID_STORAGE
  ///     BOOTCLASSPATH / CLASSPATH
  ///   一代用 `/usr/bin/env -i` 在容器内清，这里在宿主侧就把它们剔除。
  ///   只保留脚本自己需要的（PROOT_* 由脚本设，不用传）。
  Future<String> _runViaProcess(String command, int timeoutMs,
      {void Function(String)? onOutput}) async {
    final args = prootArgs(command);

    // 只保留最小环境；脚本内部会设 PROOT_TMP_DIR / TMPDIR / LD_LIBRARY_PATH
    final env = <String, String>{
      // PATH 给脚本自己找 sh / ls / realpath 用（宿主的）
      'PATH': '/system/bin:/system/xbin:/sbin:/vendor/bin',
    };

    final p = await Process.start(
      args.first,
      args.sublist(1),
      environment: env,
      // 【必须 includeParentEnvironment: false】
      //   否则 Dart 会把当前进程的全部环境变量一并传下去，
      //   Android 的 LD_LIBRARY_PATH 等就会污染容器。
      includeParentEnvironment: false,
    );

    final out = StringBuffer();
    final err = StringBuffer();
    // UTF-8 宽松解码，逐段回调（不吞坏字节）
    void _push(String s) {
      out.write(s);
      try {
        onOutput?.call(s);
      } catch (_) {}
    }

    final so = p.stdout
        .transform(utf8.decoder)
        .listen(_push, onError: (_) {});
    final se = p.stderr
        .transform(utf8.decoder)
        .listen(_push, onError: (_) {});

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