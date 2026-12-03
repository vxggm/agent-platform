// 下载环境页 —— Cocoon AI OS rootfs 下载/安装入口。
//
// 【流程】解析小飞机直链 → 下载 zip → 解 zip 壳 → 系统 tar 解包 rootfs
// 【ABI 匹配】只显示本机架构的包（arm64 手机看不到 x86 包）
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_downloader/flutter_downloader.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';
import '../../ai/cocoon_env_catalog.dart';
import '../../ai/feijipan_parser.dart';
import '../../data/app_log.dart';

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

enum _Phase { idle, working, done, error }

class _DownloadEnvPageState extends State<DownloadEnvPage> {
  static const _system = MethodChannel('workspace2/system');

  _Phase _phase = _Phase.idle;
  String _status = '';
  double? _progress; // null = indeterminate 转圈；下载 0~1；解包恒 null
  int? _extractEntries; // 解包条目计数，独立显示，不碰进度条
  String? _error;
  bool _installed = false;

  EnvCard? get _card => CocoonEnvCatalog.cardForThisDevice();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _check();
      // 【主人 2026-12-03 指令】进页面就弹储存权限，不等点下载。
      _ensureStoragePermission();
    });
  }

  /// 储存权限（直接弹窗申请，不进文件管理器）。
  ///   Android 11+：MANAGE_EXTERNAL_STORAGE → ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION
  ///     系统直接弹「允许访问所有文件」确认框
  ///   Android 10-：WRITE_EXTERNAL_STORAGE 标准 runtime 弹窗
  Future<void> _ensureStoragePermission() async {
    try {
      var ok = await _system.invokeMethod<bool>('isManageStorageGranted') ?? false;
      if (ok) return;
      ok = await _system.invokeMethod<bool>('requestManageStorage') ?? false;
      if (ok) return;
      // Android 10- 走标准弹窗
      await _system.invokeMethod<bool>('requestLegacyStorage');
    } catch (_) {
      // 通道异常不阻塞页面（安装时还有一道校验）
    }
  }

  void _check() {
    final card = _card;
    if (card == null) return;
    setState(() {
      _installed = card.installed(CocoonEnvCatalog.rootfsDir(widget.workspaceDir));
    });
  }

  Future<void> _start() async {
    final card = _card;
    if (card == null || _phase == _Phase.working) return;
    try {
      setState(() { _phase = _Phase.working; _error = null; _progress = 0; _status = '解析直链…'; });

      // ① 小飞机解析（单分享多文件，按架构文件名挑包）
      final parser = FeijipanParser();
      final resolved = await parser.resolve(card.shareUrl,
          nameContains: card.fileMatch);
      final j = (jsonDecode(resolved) as Map).cast<String, dynamic>();
      final url = '${j['url'] ?? ''}';
      if (url.isEmpty) throw FeijipanException('直链为空');

      // ② 下载 tar.xz（主人 2026-12-03 整合版：裸包，无 zip 壳）
      setState(() { _status = '下载 rootfs…'; });
      final base = CocoonEnvCatalog.rootfsDir(widget.workspaceDir);
      final parentDir = Directory(base).parent;
      // 【闪退根因修复，run#108 latest.txt 堆栈实锤】flutter_downloader
      //   的 savedDir 不存在时，原生任务拿不到目录，tar 包落不下来，
      //   之后 tarFile.open() 抛 PathNotFoundException 直接闪退。
      //   入口处先建目录，一步根治。
      if (!parentDir.existsSync()) {
        await parentDir.create(recursive: true);
      }
      final tarFile = File('${parentDir.path}/cocoon-rootfs.tar.xz');
      await _download(url, tarFile);

      // ③ xz 魔数校验 + ④ 系统 toybox tar 解包（Android 8+ 自带，支持 -J）
      //   ⚠ 大文件不要 readAsBytes：141MB 全量读进内存再校验纯属浪费，
      //     只读前 6 字节验魔数。
      if (!tarFile.existsSync()) {
        throw Exception(
            '下载完成后 tar 包不存在：${tarFile.path}\n'
            '（原生下载器可能写去了别的目录，请上报此提示文案）');
      }
      final raf = await tarFile.open();
      try {
        final head = await raf.read(6);
        const xzMagic = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00];
        final magicOk = head.length >= 6 &&
            List.generate(6, (i) => head[i] == xzMagic[i]).every((e) => e);
        if (!magicOk) {
          throw Exception(
              '下载内容不是 tar.xz（魔数 ${head.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}，'
              '大小 ${(tarFile.lengthSync() / 1048576).toStringAsFixed(1)} MB）——'
              '直链签名可能过期，请重试');
        }
      } finally {
        await raf.close();
      }

      // 【解包全程可见，不再黑盒】之前 compute + Process.runSync 是
      //   黑盒：删旧 4 万文件 + tar 解 141MB 全程无进度无超时，
      //   慢或挂 = UI 永远停在 0.96（真机实测像卡死）。
      //   现在：① 分阶段状态文本 ② tar -v 逐条目计数刷进度
      //   ③ 15 分钟超时强杀并把 tar 输出抛出来，绝不无声卡死。
      final oldDir = Directory(base);
      if (oldDir.existsSync()) {
        setState(() { _status = '清理旧环境…'; });
        await oldDir.delete(recursive: true);
      }
      await Directory(base).create(recursive: true);

      setState(() {
        _status = '解包 rootfs…';
        _progress = null; // 解包无总进度，进度条转圈（indeterminate）
      });
      const totalEntries = 43091; // WEftisVb 包实测条目数
      final tarPath = tarFile.path;
      final proc = await Process.start('/system/bin/sh', ['-c',
        'toybox tar -xJvf "$tarPath" -C "$base" 2>&1 || '
        'busybox tar -xJvf "$tarPath" -C "$base" 2>&1 || '
        'tar -xJvf "$tarPath" -C "$base" 2>&1']);
      var entries = 0;
      final tail = StringBuffer();
      await for (final line in proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        entries++;
        tail
          ..clear()
          ..write(line);
        if (entries % 250 == 0 && mounted) {
          setState(() {
            _extractEntries = entries;
            _status = '解包 rootfs… $entries/$totalEntries 条';
          });
        }
      }
      // 超时看门狗：15 分钟没解完就杀掉，把已收到的输出抛出来
      final code = await proc.exitCode.timeout(
        const Duration(minutes: 15),
        onTimeout: () {
          proc.kill();
          return -99;
        },
      );
      if (code != 0) {
        throw Exception(
            'tar 解压失败（exit=$code，共 $entries 条）\n最后一行输出：$tail');
      }
      if (mounted) {
        setState(() {
          _status = '解包完成：$entries 条';
        });
      }
      // 确认 tar 包已删
      final tf = File(tarPath);
      if (tf.existsSync()) await tf.delete();

      setState(() { _status = '校验安装…'; });

      // ⑤ 校验
      if (!card.installed(base)) {
        throw FeijipanException('安装后校验失败（缺 shell 或 apt）');
      }
      setState(() { _phase = _Phase.done; _progress = 1; _status = 'Cocoon AI OS 就绪！'; _installed = true; });
      widget.onInstalled?.call();
    } catch (e, st) {
      // 【详细报错】标明死在哪一步 + 原始异常类型，不再只给一句 '$e'
      final step = _phase == _Phase.working ? _status : '准备';
      setState(() {
        _phase = _Phase.error;
        _error = '步骤「$step」失败\n${e.runtimeType}: $e';
        _status = '失败';
      });
      appLog.e('download_env', '安装失败 @ $step', e, st);
    }
  }

  Future<void> _download(String url, File target) async {
    // 【flutter_downloader 接管下载】原生 WorkManager 下载（断点/重连/
    //   连接管理全是原生逻辑，等价于浏览器下载器），彻底告别 Dart
    //   HttpClient 的 keep-alive 挂死问题。
    //   流程：enqueue → 轮询任务状态 → 完成 → 校验文件。
    //   ⚠ 下载到 target 所在目录（插件要求外部存储可读目录），
    //     文件名用 target 的文件名，完成后校验字节数。
    await FlutterDownloader.initialize(
      debug: false,
      ignoreSsl: false,
    );
    final dir = target.parent.path;
    final fileName = target.uri.pathSegments.last;
    // 残留清理：同名旧文件（含 .part 临时）先删，避免插件跳过
    final oldPart = File('$dir/$fileName.temp');
    if (oldPart.existsSync()) oldPart.deleteSync();
    if (target.existsSync()) target.deleteSync();

    final taskId = await FlutterDownloader.enqueue(
      url: url,
      savedDir: dir,
      fileName: fileName,
      headers: {
        'Referer': 'https://www.feijipan.com/',
        'User-Agent': 'Mozilla/5.0 (Linux; Android)',
      },
      showNotification: false,
      openFileFromNotification: false,
      requiresStorageNotLow: false,
    );
    if (taskId == null) {
      throw Exception('下载任务创建失败（flutter_downloader enqueue 返回空）');
    }

    // 轮询任务状态；总硬超时 20 分钟（141MB 即使 1MB/s 也够了）
    const pollInterval = Duration(seconds: 2);
    const hardTimeout = Duration(minutes: 20);
    final deadline = DateTime.now().add(hardTimeout);
    var lastProgress = -1;
    var lastBytes = 0;
    var status = '';
    while (true) {
      if (DateTime.now().isAfter(deadline)) {
        await FlutterDownloader.cancel(taskId: taskId);
        throw Exception('下载超时（20 分钟硬顶），已取消任务');
      }
      final tasks = await FlutterDownloader.loadTasks();
      final t = tasks?.where((x) => x.taskId == taskId).firstOrNull;
      if (t == null) {
        throw Exception('下载任务丢失（taskId=$taskId）');
      }
      status = t.status.toString();
      if (mounted) {
        setState(() {
          // progress 是 0..100 整数
          _progress = t.progress / 100.0;
          _status = '下载 rootfs… ${t.progress}%'
              '${t.savedDir.isNotEmpty && t.fileSize > 0 ? ' · ${(t.fileSize / 1048576).toStringAsFixed(1)} MB' : ''}';
        });
      }
      if (status == 'DownloadTaskStatus.complete') {
        lastProgress = t.progress;
        lastBytes = t.fileSize;
        break;
      }
      if (status == 'DownloadTaskStatus.failed' ||
          status == 'DownloadTaskStatus.canceled' ||
          status == 'DownloadTaskStatus.aborted') {
        throw Exception('下载失败（flutter_downloader status=$status）');
      }
      lastBytes = t.fileSize;
      lastProgress = t.progress;
      await Future.delayed(pollInterval);
    }
    // 完成校验：文件必须存在且非空
    final f = File('$dir/$fileName');
    if (!f.existsSync() || f.lengthSync() <= 0) {
      throw Exception('下载完成但文件缺失/为空（$dir/$fileName, $lastBytes 字节）');
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = _card;
    final busy = _phase == _Phase.working;
    return QScaffold(
      title: '下载环境',
      subtitle: 'Cocoon AI OS · rootfs',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(QSpace.page, 0, QSpace.page, QSpace.xxl),
        children: [
          const QSectionTitle('本机适用'),
          if (card == null)
            QCard(
              child: Column(children: [
                Icon(Icons.desktop_windows_outlined, size: 40, color: AColors.muted),
                SizedBox(height: QSpace.md),
                Text('当前平台不需要下载 rootfs（桌面走系统 shell）',
                    style: TextStyle(color: AColors.ink)),
              ]),
            )
          else
            QCard(
              padding: EdgeInsets.zero,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.all(QSpace.lg),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.memory_outlined, color: AColors.teal, size: 22),
                      const SizedBox(width: QSpace.sm),
                      Expanded(child: Text(card.title,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AColors.ink))),
                    ]),
                    const SizedBox(height: QSpace.md),
                    Text(card.desc, style: TextStyle(fontSize: 13, color: AColors.muted, height: 1.5)),
                    const SizedBox(height: QSpace.md),
                    Wrap(spacing: QSpace.sm, runSpacing: QSpace.sm, children: [
                      _chip('ABI: ${CocoonEnvCatalog.abiKey}'),
                      _chip(card.sizeText),
                      _chip(_installed ? '已安装' : '未安装',
                          color: _installed ? AColors.success : AColors.amber),
                    ]),
                  ]),
                ),
                if (busy)
                  Padding(
                    padding: const EdgeInsets.all(QSpace.lg),
                    child: Column(children: [
                      LinearProgressIndicator(
                        value: _progress, // null = indeterminate 转圈
                        backgroundColor: AColors.lineSoft,
                        color: AColors.accent,
                        minHeight: 6,
                      ),
                      const SizedBox(height: QSpace.sm),
                      Text(_status,
                          style: TextStyle(fontSize: 12, color: AColors.muted)),
                    ]),
                  )
                else if (_phase == _Phase.error)
                  Padding(
                    padding: const EdgeInsets.all(QSpace.lg),
                    child: Text('错误：$_error', style: TextStyle(fontSize: 13, color: AColors.danger)),
                  )
                else if (_phase == _Phase.done)
                  Padding(
                    padding: const EdgeInsets.all(QSpace.lg),
                    child: Row(children: [
                      Icon(Icons.check_circle, color: AColors.success, size: 20),
                      SizedBox(width: QSpace.sm),
                      Text('Cocoon AI OS 就绪！', style: TextStyle(color: AColors.success)),
                    ]),
                  ),
                Container(height: 1, color: AColors.lineSoft),
                Padding(
                  padding: const EdgeInsets.all(QSpace.md),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: _installed ? AColors.success : AColors.accent,
                        foregroundColor: Colors.white,
                      ),
                      icon: Icon(_installed ? Icons.refresh : Icons.download),
                      label: Text(_installed ? '重新安装' : '下载并安装'),
                      onPressed: busy ? null : _start,
                    ),
                  ),
                ),
              ]),
            ),
 const SizedBox(height: QSpace.lg),
          const QSectionTitle('说明'),
          QCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('· rootfs 是 AI 终端与 proot 容器的底层系统',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· 预装 Python3.13 / pip / Node / npm / gcc / g++ / make',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· apt 已放开沙箱限制，可直接安装任意软件包',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· 下载源：小飞机网盘（国内直连，无需 VPN）',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _chip(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: (color ?? AColors.muted).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(text, style: TextStyle(fontSize: 11, color: color ?? AColors.muted)),
      );
}
