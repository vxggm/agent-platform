// 下载环境页 —— Cocoon AI OS rootfs 下载/安装入口。
//
// 【状态 2026-12-04】下载/解包链路已重做并接线完成。
//   · 数据通道：lib/ai/rootfs_installer.dart（唯一实现，别在页面里再写一遍）
//   · 直链解析：lib/ai/feijipan_parser.dart（小飞机网盘，一代同构 Dart 移植）
//   · 卡片/URL：lib/ai/cocoon_env_catalog.dart
//   · 工单：docs/交接文档-2026-12-04-下载器重做.md
//
// 【四条红线】绝不闪退 / 绝不永久挂起 / 下载必须能结束 / 解包必须能结束。
//   全在 RootfsInstaller 里实现，本页只负责「把状态画出来 + 不让异常漏出去」。
import 'dart:io' show File, Directory;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../ai/cocoon_env_catalog.dart';
import '../../ai/cocoon_toolchain_catalog.dart';
import '../../ai/rootfs_installer.dart';
import '../../ai/toolchain_installer.dart';
import '../../agent/native_deployer.dart';
import '../design/q_design.dart';
import '../design/snake_progress.dart';
import '../../theme/theme_store.dart';

class DownloadEnvPage extends StatefulWidget {
  const DownloadEnvPage({
    super.key,
    required this.workspaceDir,
    this.onBack,
    this.onInstalled,
  });

  final String workspaceDir;
  final VoidCallback? onBack;
  final VoidCallback? onInstalled;

  @override
  State<DownloadEnvPage> createState() => _DownloadEnvPageState();
}

class _DownloadEnvPageState extends State<DownloadEnvPage> {
  bool _installed = false;
  bool _cancelRequested = false;

  InstallPhase _phase = InstallPhase.idle;
  double? _progress;
  int _received = 0;
  int _total = 0;
  String _status = '';
  String? _error;

  /// 进入当前阶段的时刻（蛇形进度条无真实进度阶段用它算蠕动爬升）。
  DateTime _phaseStart = DateTime.now();

  EnvCard? get _card => CocoonEnvCatalog.cardForThisDevice();

  bool get _busy =>
      _phase == InstallPhase.resolving ||
      _phase == InstallPhase.downloading ||
      _phase == InstallPhase.extracting;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 先拿 App 私有支持目录（rootfs 的全局落点）
      try {
        final d = await getApplicationSupportDirectory();
        _supportDir = d.path;
      } catch (_) {}
       await _resolveToolchainBase();
       _check();
       _checkToolchain();
    });
  }

  void _check() async {
    final card = _card;
    if (card == null) return;
    final dir = _rootfsDir;

    // 【真实诊断】不靠猜，把关键事实摆到页面上。
    //   主人没有 root，看不到 /data/user/0/... 里的东西，
    //   所以页面必须自己把「路径 + 有几个文件 + shell 在不在
    //   + proot 原生库在不在」写出来。
    //
    //   【为什么必须查 proot】2026-12-04 主人实测：
    //   rootfs 完全正常（shell/apt/dpkg 全在），但工具仍报「没环境」。
    //   原因是 ProotTerminal.isAvailable 的第一道检查是
    //   File(prootPath).existsSync()，而 prootPath 来自 nativeLibraryDir。
    //   之前页面只显示 rootfs 状态，压根看不到这一项 → 只能瞎猜。
    String diag;
    try {
      final d = Directory(dir);
      if (!d.existsSync()) {
        diag = 'rootfs 目录不存在';
      } else {
        final n = d.listSync(followLinks: false).length;
        final hasSh = File('$dir/usr/bin/dash').existsSync() ||
            File('$dir/usr/bin/bash').existsSync() ||
            File('$dir/bin/sh').existsSync();
        diag = 'rootfs 顶层 $n 项 · shell ${hasSh ? "已就位" : "缺失"}';
      }
    } catch (e) {
      diag = 'rootfs 读取失败：$e';
    }

    // 原生库（proot / pty）状态 —— isAvailable 的第一道门槛
    String nativeDiag = '';
    try {
      final r = await NativeDeployer.deploy();
      if (r == null) {
        nativeDiag = '· 原生库：Deployer 返回 null（非 Android 或通道失败）';
      } else {
        final prootOk = File(r.prootPath).existsSync();
        final ptyOk = r.ptySoPath != null && File(r.ptySoPath!).existsSync();
        nativeDiag = '· proot: ${prootOk ? "✅" : "❌ 缺失"}'
            '${prootOk ? "" : " (${r.prootPath})"}'
            ' · pty: ${ptyOk ? "✅" : "❌ 缺失"}';
      }
    } catch (e) {
      nativeDiag = '· 原生库检查失败：$e';
    }

    setState(() {
      _installed = card.installed(dir);
      _diagText = '$diag\n$nativeDiag';
    });
  }

  String _diagText = '';

  // ---------------- 编译工具链（第二全局共享目录）----------------
  bool _toolchainInstalled = false;
  bool _aapt2Installed = false;
  bool _jreInstalled = false;
  bool _toolchainBusy = false;
  String _toolchainStatus = '';
  String? _toolchainError;

  String? _supportDir;
  String? _toolchainBase; // 桌面端探测出来的可写基目录；Android = supportDir
  String get _toolchainDir => _toolchainBase == null
      ? ''
      : CocoonToolchainCatalog.globalToolchainDir(_toolchainBase!);

  Future<void> _resolveToolchainBase() async {
    if (_supportDir == null) return;
    // Android 固定用 appSupport（私有 ext4）；桌面探测可写持久目录
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    if (isAndroid) {
      _toolchainBase = _supportDir;
      return;
    }
    final candidates =
        CocoonToolchainCatalog.desktopBaseCandidates(_supportDir!);
    _toolchainBase = await CocoonToolchainCatalog.probeWritableBase(candidates);
  }

  void _checkToolchain() {
    if (_toolchainDir.isEmpty) return;
    final ok = CocoonToolchainCatalog.isInstalled(_toolchainDir);
    final aapt2 = File('$_toolchainDir/aapt2').existsSync();
    final jre = _rootfsDir.isNotEmpty &&
        (File('$_rootfsDir/usr/local/bin/java').existsSync() ||
         Directory('$_rootfsDir/usr/local/jre17').existsSync());
    if (mounted) {
      setState(() {
        _toolchainInstalled = ok;
        _aapt2Installed = aapt2;
        _jreInstalled = jre;
      });
    }
  }

  /// 安装工具链（kind='jar' 或 'aapt2'）。自动筛选 ABI + 自动解压 jar。
  Future<void> _installToolchain(String kind) async {
    if (_toolchainBusy || _supportDir == null) return;
    setState(() {
      _toolchainBusy = true;
      _toolchainStatus = '准备中…';
      _toolchainError = null;
    });
    String? cacheDir;
    String? xzPath;
    try {
      cacheDir = (await getTemporaryDirectory()).path;
      xzPath = (await NativeDeployer.deploy())?.xzPath;
    } catch (_) {}
    try {
      await ToolchainInstaller.install(
        kind: kind,
        appSupportDir: _toolchainBase ?? _supportDir!,
        rootfsDir: _rootfsDir.isEmpty ? null : _rootfsDir,
        cacheDir: cacheDir,
        xzToolPath: xzPath,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            if (p.message.isNotEmpty) _toolchainStatus = p.message;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _toolchainStatus = '';
      });
      _checkToolchain();
    } on RootfsInstallException catch (e) {
      if (!mounted) return;
      setState(() {
        _toolchainBusy = false;
        _toolchainError = e.message;
        _toolchainStatus = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _toolchainBusy = false;
        _toolchainError = '安装失败：$e';
        _toolchainStatus = '';
      });
    }
    if (mounted) setState(() => _toolchainBusy = false);
  }

  /// rootfs 是**全局共享**的（App 私有 ext4），与当前工作区无关。
  String get _rootfsDir => _supportDir == null
      ? ''
      : CocoonEnvCatalog.globalRootfsDir(_supportDir!);

  /// 【主流程】下载 → 校验 → 解包 → 安装校验。
  ///
  /// 整体 try/catch：RootfsInstaller 只会抛 RootfsInstallException（人话），
  /// 其它异常一并兜成红字 —— 绝不让异常冒到 Flutter 层导致闪退。
  Future<void> _start() async {
    final card = _card;
    if (card == null || _busy) return;

    setState(() {
      _cancelRequested = false;
      _phase = InstallPhase.resolving;
      _phaseStart = DateTime.now();
      _progress = null;
      _received = 0;
      _total = 0;
      _status = '准备中…';
      _error = null;
    });

    // xz 解码器（可选）：jniLibs 里有 libxz.so 才能解 tar.xz。
    // 没有它就只能解 tar.gz / tar（rootfs 包已改 tar.gz，正常用不到）。
    String? xzPath;
    try {
      final d = await NativeDeployer.deploy();
      xzPath = d?.xzPath;
    } catch (_) {}

    // 下载包暂存目录：App 私有缓存，绝不放进 workspace
    String? cacheDir;
    try {
      final tmp = await getTemporaryDirectory();
      cacheDir = tmp.path;
    } catch (_) {}

    try {
      await RootfsInstaller.install(
        shareUrl: card.shareUrl,
        fileMatch: card.fileMatch,
        workspaceDir: widget.workspaceDir,
        appSupportDir: _supportDir,
        xzToolPath: xzPath,
        cacheDir: cacheDir,
        isCancelled: () => _cancelRequested,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            // 阶段切换时重置蠕动起点（蛇头在新区间从头爬）
            if (p.phase != _phase) _phaseStart = DateTime.now();
            _phase = p.phase;
            // 进度条语义：下载给真实 0~1，其它阶段转圈（null）。
            _progress = p.phase == InstallPhase.downloading ? p.progress : null;
            _received = p.received;
            _total = p.total;
            if (p.message.isNotEmpty) _status = p.message;
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _phase = InstallPhase.done;
        _progress = 1;
        _status = 'Cocoon AI OS 就绪！';
        _installed = true;
      });
      widget.onInstalled?.call();
    } on RootfsInstallException catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = InstallPhase.idle;
        _progress = null;
        _error = e.message;
        _status = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = InstallPhase.idle;
        _progress = null;
        _error = '安装失败：$e';
        _status = '';
      });
    }
  }

  void _cancel() {
    setState(() {
      _cancelRequested = true;
      _status = '正在取消…';
    });
  }

  @override
  Widget build(BuildContext context) {
    final card = _card;
    return QScaffold(
      title: '下载环境',
      subtitle: 'Cocoon AI OS · rootfs',
      onBack: widget.onBack,
      child: ListView(
        padding:
            const EdgeInsets.fromLTRB(QSpace.page, 0, QSpace.page, QSpace.xxl),
        children: [
          const QSectionTitle('本机适用'),
          if (card == null)
            QCard(
              child: Column(children: [
                Icon(Icons.desktop_windows_outlined,
                    size: 40, color: AColors.muted),
                const SizedBox(height: QSpace.md),
                Text('当前平台不需要下载 rootfs（桌面走系统 shell）',
                    style: TextStyle(color: AColors.ink)),
              ]),
            )
          else
            QCard(
              padding: EdgeInsets.zero,
              child:
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.all(QSpace.lg),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Icon(Icons.memory_outlined,
                              color: AColors.teal, size: 22),
                          const SizedBox(width: QSpace.sm),
                          Expanded(
                            child: Text(card.title,
                                style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: AColors.ink)),
                          ),
                        ]),
                        const SizedBox(height: QSpace.md),
                        Text(card.desc,
                            style: TextStyle(
                                fontSize: 13,
                                color: AColors.muted,
                                height: 1.5)),
                        const SizedBox(height: QSpace.md),
                        Wrap(spacing: QSpace.sm, runSpacing: QSpace.sm, children: [
                          _chip('ABI: ${CocoonEnvCatalog.abiKey}'),
                          _chip(card.sizeText),
                          _chip(_installed ? '已安装' : '未安装',
                              color: _installed ? AColors.success : AColors.amber),
                          if (_busy) _chip(_phaseLabel(), color: AColors.accent),
                        ]),
                      ]),
                ),

                // ---------------- 进度 / 错误区 ----------------
                if (_busy || _status.isNotEmpty || _error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        QSpace.lg, 0, QSpace.lg, QSpace.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_busy)
                          // 蛇形进度条：一条像蛇一样扭动的线，蛇头沿轨道
                          // 从解析→下载→解包平滑爬到终点；各阶段换色过渡。
                          Container(
                            height: 30,
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: SnakeProgress(
                              progress: _snakeProgress,
                              color: _snakeColor,
                            ),
                          ),
                        if (_busy) const SizedBox(height: QSpace.sm),
                        if (_status.isNotEmpty)
                          Text(_status,
                              style:
                                  TextStyle(fontSize: 12, color: AColors.muted)),
                        if (_phase == InstallPhase.downloading && _received > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              _total > 0
                                  ? '${_fmt(_received)} / ${_fmt(_total)}'
                                  : _fmt(_received),
                              style:
                                  TextStyle(fontSize: 11, color: AColors.faint),
                            ),
                          ),
                        if (_error != null)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(top: QSpace.sm),
                            padding: const EdgeInsets.all(QSpace.md),
                            decoration: BoxDecoration(
                              color: AColors.dangerSoft,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.error_outline,
                                    size: 16, color: AColors.danger),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: SelectableText(
                                    _error!,
                                    style: TextStyle(
                                        fontSize: 12,
                                        height: 1.4,
                                        color: AColors.danger),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),

                // ---------------- 按钮 ----------------
                Padding(
                  padding: const EdgeInsets.all(QSpace.md),
                  child: Row(children: [
                    Expanded(
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                _busy ? AColors.muted : AColors.accent,
                            foregroundColor: Colors.white,
                          ),
                          icon: Icon(_busy
                              ? Icons.hourglass_top
                              : (_installed ? Icons.refresh : Icons.download)),
                          label: Text(_buttonLabel(),
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          onPressed: _busy ? null : _start,
                        ),
                      ),
                    ),
                    if (_busy) ...[
                      const SizedBox(width: QSpace.sm),
                      OutlinedButton(
                        onPressed: _cancelRequested ? null : _cancel,
                        child: const Text('取消'),
                      ),
                    ],
                  ]),
                ),
               ]),
             ),
           const SizedBox(height: QSpace.lg),
           const QSectionTitle('编译工具链（全局共享 · 编译 APK 用）'),
          QCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.build_circle_outlined, color: AColors.violet, size: 22),
                const SizedBox(width: QSpace.sm),
                Expanded(
                  child: Text('Cocoon AI 编译工具链',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink)),
                ),
              ]),
              const SizedBox(height: QSpace.sm),
              Text('ecj / d8 / apksigner + android.jar(API35) + 当前 ABI 的 aapt2，'
                  '全局共享一份，AI 可用 /toolchain 路径访问。',
                  style: TextStyle(fontSize: 13, color: AColors.muted, height: 1.5)),
              const SizedBox(height: QSpace.md),
              Wrap(spacing: QSpace.sm, runSpacing: QSpace.sm, children: [
                _chip('编译工具 ${_toolchainInstalled ? "已装" : "未装"}',
                    color: _toolchainInstalled ? AColors.success : AColors.amber),
                _chip('aapt2 ${_aapt2Installed ? "已装" : "未装"}',
                    color: _aapt2Installed ? AColors.success : AColors.amber),
                _chip('JRE17 ${_jreInstalled ? "已装" : "未装"}',
                    color: _jreInstalled ? AColors.success : AColors.amber),
                if (_toolchainBusy) _chip('安装中…', color: AColors.accent),
              ]),
              if (_toolchainStatus.isNotEmpty) ...[
                const SizedBox(height: QSpace.sm),
                Text(_toolchainStatus,
                    style: TextStyle(fontSize: 12, color: AColors.muted)),
              ],
              if (_toolchainError != null) ...[
                const SizedBox(height: QSpace.sm),
                Text(_toolchainError!,
                    style: TextStyle(fontSize: 12, color: AColors.danger)),
              ],
              const SizedBox(height: QSpace.md),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AColors.violet,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.inventory_2_outlined, size: 18),
                  label: const Text('安装编译工具（Java 编译/签名 + android.jar）',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: _toolchainBusy ? null : () => _installToolchain('jar'),
                ),
              ),
              const SizedBox(height: QSpace.sm),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AColors.teal,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.build_outlined, size: 18),
                  label: const Text('安装 aapt2（当前架构 · Cocoon AI 版）',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: _toolchainBusy ? null : () => _installToolchain('aapt2'),
                ),
              ),
              const SizedBox(height: QSpace.sm),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AColors.accent,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.code, size: 18),
                  label: const Text('安装运行环境（Java 17 · JRE）',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: _toolchainBusy ? null : () => _installToolchain('jre'),
                ),
              ),
            ]),
          ),
          const SizedBox(height: QSpace.lg),
          const QSectionTitle('说明'),
          QCard(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('· rootfs 是 AI 终端与 proot 容器的底层系统',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              const SizedBox(height: QSpace.sm),
              Text('· 下载约 141 MB，解包 4 万+ 文件，全程 1~5 分钟',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              const SizedBox(height: QSpace.sm),
              Text('· 下载与解包均可中断，失败只在页内提示，不会闪退',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
            ]),
          ),
        ],
      ),
    );
  }

  /// 蛇头总进度（0~1）：把 4 个阶段映射到一条轨道上。
  ///   解析 0~0.12 / 下载 0.12~0.72（真实进度）/ 解包 0.72~0.97 / 完成 1.0。
  ///   解析、解包无真实进度，用「进入该阶段的时长」做缓慢爬升，
  ///   蛇头会一直往前蠕动而不是卡死。
  double get _snakeProgress {
    switch (_phase) {
      case InstallPhase.resolving:
        return 0.04 + _crawl(0.12, 0.08);
      case InstallPhase.downloading:
        final p = _progress ?? 0;
        return 0.12 + p.clamp(0.0, 1.0) * 0.60;
      case InstallPhase.extracting:
        return 0.72 + _crawl(0.25, 0.18);
      case InstallPhase.done:
        return 1.0;
      case InstallPhase.idle:
        return 0.0;
    }
  }

  /// 无真实进度阶段：按进入时长在 [start, start+span] 内缓动爬升，
  /// 到 90% 就停住等阶段结束（不会抢跑）。
  double _crawl(double start, double span) {
    final secs = DateTime.now().difference(_phaseStart).inMilliseconds / 1000.0;
    final t = (1 - math.exp(-secs / 2.5)); // 指数趋近
    return span * t * 0.9;
  }

  /// 各阶段颜色：解析蓝 → 下载主色 → 解包紫 → 完成绿。
  Color get _snakeColor {
    switch (_phase) {
      case InstallPhase.resolving:
        return AColors.teal;
      case InstallPhase.downloading:
        return AColors.accent;
      case InstallPhase.extracting:
        return AColors.violet;
      case InstallPhase.done:
        return AColors.success;
      case InstallPhase.idle:
        return AColors.accent;
    }
  }

  String _phaseLabel() {
    switch (_phase) {
      case InstallPhase.resolving:
        return '解析直链';
      case InstallPhase.downloading:
        return '下载中';
      case InstallPhase.extracting:
        return '解包中';
      case InstallPhase.done:
        return '已完成';
      case InstallPhase.idle:
        return '空闲';
    }
  }

  String _buttonLabel() {
    if (_busy) return _status.isEmpty ? '处理中…' : _status;
    if (_installed) return '重新下载并覆盖安装';
    return '下载并安装';
  }

  String _fmt(int bytes) {
    if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  Widget _chip(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: (color ?? AColors.muted).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(text,
            style: TextStyle(fontSize: 11, color: color ?? AColors.muted)),
      );
}
