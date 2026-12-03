// 下载环境页 —— Cocoon AI OS rootfs 下载/安装入口。
//
// 【流程】解析小飞机直链 → 下载 zip → 解 zip 壳 → 系统 tar 解包 rootfs
// 【ABI 匹配】只显示本机架构的包（arm64 手机看不到 x86 包）
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  double _progress = 0;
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
      final parent = Directory(base).parent.path;
      final tarFile = File('$parent/cocoon-rootfs.tar.xz');
      await _download(url, tarFile);

      // ③ xz 魔数校验 + ④ 系统 toybox tar 解包（Android 8+ 自带，支持 -J）
      //   ⚠ 大文件不要 readAsBytes：141MB 全量读进内存再校验纯属浪费，
      //     只读前 6 字节验魔数。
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
        _status = '解包 rootfs… 0 条';
        _progress = 0.92;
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
            _progress = 0.92 + 0.06 * (entries / totalEntries).clamp(0.0, 1.0);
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
          _progress = 0.98;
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
    // 【核心语义（照主人 dio 示例）：块间隔超时】
    //   CDN keep-alive 发完字节后既不关连接也不发数据，
    //   await for 会永远挂着（真机实测 141.4/141.4 卡死）。
    //   浏览器不卡是因为不等"服务器给结束信号"。
    //   落地：15 秒没有任何新 chunk → onTimeout 关流 → 循环正常退出；
    //   finally 强杀 client socket，不给 keep-alive 留活口。
    final client = HttpClient()..autoUncompress = false;
    try {
      final req = await client.openUrl('GET', Uri.parse(url));
      req.headers.set('User-Agent', 'Mozilla/5.0 (Linux; Android)');
      req.headers.set('Referer', 'https://www.feijipan.com/');
      final resp = await req.close();
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        throw Exception('下载 HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength; // 可能为 -1（chunked）
      final sink = target.openWrite();
      var got = 0;
      try {
        final stream = resp.timeout(
          const Duration(seconds: 15),
          onTimeout: (EventSink<List<int>> s) => s.close(),
        );
        await for (final chunk in stream) {
          sink.add(chunk);
          got += chunk.length;
          if (mounted) {
            setState(() {
              _progress = total > 0 ? (got / total).clamp(0.0, 0.9) : 0.5;
              _status = total > 0
                  ? '下载 rootfs… ${(got / 1048576).toStringAsFixed(1)}/${(total / 1048576).toStringAsFixed(1)} MB'
                  : '下载 rootfs… 已下 ${(got / 1048576).toStringAsFixed(1)} MB';
            });
          }
          // 【收满即断】有 total 时到了立刻退出，不等服务器
          if (total > 0 && got >= total) break;
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      // total 已知却没收满才是真失败；total 未知时由
      // xz 魔数校验 + tar 解包兜底验真伪。
      if (total > 0 && got < total) {
        throw Exception('下载不完整：$got / $total 字节');
      }
    } finally {
      client.close(force: true);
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
                        value: _progress > 0 ? _progress : null,
                        backgroundColor: AColors.lineSoft,
                        color: AColors.accent,
                        minHeight: 6,
                      ),
                      const SizedBox(height: QSpace.sm),
                      Text('$_status ${_progress > 0 && _progress < 0.9 ? '${(_progress * 100).toStringAsFixed(0)}%' : ''}',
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
