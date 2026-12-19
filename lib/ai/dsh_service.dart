// DshService —— DeepSeek Harness（dsh 0.3.0-rc.4）部署服务（Dart 移植）。
//
// 【来源】一代 com.agentpad.workspace.ai.DshService.kt + 本工作区
//   交接文档-2026-12-18-dsh新版离线包.md。按二代架构重写：
//   · 下载/解压复用 FeijipanParser + dart:io（store zip 用 package:archive）
//   · 启动走 init-sandbox.sh（和 ProotTerminal 同一套）进 proot
//   · WebView 可见页交给 browser_webview 的 EnhancedInAppBrowser（自动换 cookie）
//
// 【0.3.0 与一代 0.2.1 的差异（写死，别改错）】
//   1) 命令是 `web` 子命令，不是 `--profile web`
//   2) 必须 export NARB_BACKEND=napi —— 否则 node-addon-require-builtin
//      在 auto 模式挑 nodeabi（包里没该 .node）直接崩。
//
// 【离线包】一个分享含两包：https://share.feijipan.com/s/vkhZAzgS
//   part1=node+run.sh+常规依赖，part2=@deepseek-ai/*；均 store zip，解压合并。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';

import '../agent/distro_manager.dart';
import '../agent/native_deployer.dart';
import '../data/app_log.dart';
import 'cocoon_env_catalog.dart';
import 'feijipan_parser.dart';

class DshStatus {
  const DshStatus({
    required this.installed,
    required this.running,
    required this.port,
    required this.url,
    required this.message,
  });
  final bool installed;
  final bool running;
  final int port;
  final String url;
  final String message;
}

class DshService {
  DshService._();

  static const String host = '127.0.0.1';
  static const int defaultPort = 3080;

  /// 原生流式解压通道（java.util.zip.ZipFile，零内存峰值；Dart ZipDecoder 会 OOM）
  static const MethodChannel _unzipChannel = MethodChannel('workspace2/dsh_unzip');

  // 离线包（已上传实测：免登录直链、Content-Length 与本地一致）
  static const String shareUrl = 'https://share.feijipan.com/s/vkhZAzgS';
  static const String fileMatch1 = 'dshenv-part1.zip';
  static const String fileMatch2 = 'dshenv-part2.zip';
  static const String sha1 =
      '1c999d0a135943e2e7a3b7438551d0bed32e87e8f21d9eee432eb57161515777';
  static const String sha2 =
      '64d056e088b20cbcb297a07bba1b72b5b2ae6f6914871abb8f255554527fb4a6';

  // guest 内安装根（对应宿主 <rootfs>/opt/dshenv）
  static const String envGuest = '/opt/dshenv';
  static const String nodeGuest = '$envGuest/bin/node';
  static const String dshBinGuest = '$envGuest/lib/node_modules/@deepseek-ai/dsh/lib/bin.js';

  static final RegExp _tokenRe = RegExp(r'http://127\.0\.0\.1:(\d+)/\?token=([A-Za-z0-9_-]{43})');

  static Process? _process;
  static String? _startupUrl; // 带 token 的启动链接（给可见浏览器/外部浏览器）
  static bool _ready = false;
  static String _cleanUrl = 'http://$host:$defaultPort';
  static int _port = defaultPort;
  static final List<String> _log = [];
  static void Function(String)? _listener;

  /// 日志推送（部署页实时日志窗复用）。
  static void setLogListener(void Function(String)? cb) => _listener = cb;
  static List<String> recentLog() => List.unmodifiable(_log);
  static void clearLog() => _log.clear();
  static void _emit(String line) {
    final s = line.trimRight();
    if (s.isEmpty) return;
    _log.add(s);
    while (_log.length > 400) _log.removeAt(0);
    _listener?.call(s);
    appLog.d('dsh', s);
  }

  /// 带 token 的启动链接（浏览器内核访问它会自动 303 换 cookie）。
  static String? tokenUrl() => _startupUrl;

  /// 安装根（宿主路径）：默认系统的 rootfs/opt/dshenv。
  static Future<String> _envRoot() async {
    final dm = DistroManager.instance;
    String rootfs;
    if (dm.isReady && await dm.defaultInstalled()) {
      rootfs = await dm.defaultRootfsPath();
    } else {
      final support = await getApplicationSupportDirectory();
      rootfs = CocoonEnvCatalog.globalRootfsDir(support.path);
    }
    return '$rootfs/opt/dshenv';
  }

  static Future<bool> installed() async {
    try {
      final root = await _envRoot();
      return File('$root/bin/node').existsSync() &&
          File('$root/lib/node_modules/@deepseek-ai/dsh/lib/bin.js').existsSync();
    } catch (_) {
      return false;
    }
  }

  static Future<DshStatus> status() async {
    final inst = await installed();
    final run = _process != null && _ready && _startupUrl != null;
    return DshStatus(
      installed: inst,
      running: run,
      port: _port,
      url: _cleanUrl,
      message: !inst
          ? '未安装 dsh 运行环境'
          : run
              ? '运行中 $_cleanUrl'
              : '已安装，未运行',
    );
  }

  /// 下载 + SHA 校验 + store zip 解压（两包合并到同一 rootfs/opt/dshenv）。
  static Future<bool> install(void Function(int, String)? onProgress) async {
    if (await installed()) {
      _emit('[dsh] 运行环境已存在，跳过下载');
      onProgress?.call(100, '已安装');
      return true;
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      _emit('[dsh] 仅 Android 支持（需要 proot 沙箱）');
      return false;
    }

    try {
      final root = await _envRoot();

      // 【就地迁移】zip 内根是 dshenv/，上一版误解到 root 里形成
      //   opt/dshenv/dshenv/bin/node，这里上移一层，老用户不必重下 850MB。
      final nested = Directory('$root/dshenv');
      if (File('${nested.path}/bin/node').existsSync()) {
        _emit('[dsh] 检测到嵌套目录 opt/dshenv/dshenv，就地迁移…');
        await for (final e in nested.list()) {
          final name = e.path.split('/').last;
          final target = '$root/$name';
          if (FileSystemEntity.typeSync(target) != FileSystemEntityType.notFound) {
            if (Directory(target).existsSync()) {
              await Directory(target).delete(recursive: true);
            } else {
              await File(target).delete();
            }
          }
          await e.rename(target);
        }
        nested.deleteSync(recursive: true);
        _emit('[dsh] 迁移完成');
        // 【2026-12-19】迁移已把文件上移一层，重新检查：完整就跳过下载，
        // 否则明明装好了还白下 850MB（真机实测踩坑）。
        if (await installed()) {
          _emit('[dsh] 迁移后运行环境已完整，跳过下载');
          onProgress?.call(100, '迁移完成');
          return true;
        }
      }

      final cache = await getTemporaryDirectory();
      final p1 = File('${cache.path}/dshenv-part1.zip');
      final p2 = File('${cache.path}/dshenv-part2.zip');

      for (final spec in [
        (p1, shareUrl, fileMatch1, sha1, 0, 45, 'part1'),
        (p2, shareUrl, fileMatch2, sha2, 50, 88, 'part2'),
      ]) {
        final file = spec.$1;
        final match = spec.$3;
        final sha = spec.$4;
        final from = spec.$5;
        final to = spec.$6;
        final label = spec.$7;
        onProgress?.call(from, '解析 $label 直链…');
        _emit('[dsh] 解析 $label ← $shareUrl');
        final direct = await FeijipanParser().resolve(shareUrl, nameContains: match);
        final url = jsonDecode(direct)['url'] as String;
        _emit('[dsh] 直链已取得，开始下载 $label');
        await _download(url, file, (pct) {
          onProgress?.call(from + (to - from) * pct ~/ 100, '下载 $label $pct%');
        });
        if (!file.existsSync() || file.lengthSync() == 0) {
          _emit('[dsh] $label 下载为空');
          return false;
        }
        final got = await _sha256File(file);
        if (got.toLowerCase() != sha.toLowerCase()) {
          _emit('[dsh] $label SHA256 失败\n  期望 $sha\n  实际 $got');
          return false;
        }
        _emit('[dsh] $label SHA256 通过（${file.lengthSync()} B）');

        onProgress?.call(to + 1, '解压 $label（2.3万文件，约 1-2 分钟）…');
        // zip 内根是 dshenv/，解到 opt/ 下 → opt/dshenv/bin/node（不是 opt/dshenv/dshenv/）
        final optDir = Directory(root).parent.path;
        _emit('[dsh] 解压 $label → $optDir（原生流式解压，请稍候）');
        await _unzipStore(file, optDir);
      }

      // 补执行位（解压常丢 x 位；Dart 没有 setPermissionsSync，走 /system/bin/chmod）
      for (final bin in ['$root/bin/node', '$root/run.sh']) {
        if (File(bin).existsSync()) {
          try {
            await Process.run('/system/bin/chmod', ['755', bin]);
          } catch (_) {}
        }
      }

      if (!await installed()) {
        _emit('[dsh] 解压后结构不符：缺 bin/node 或 dsh/lib/bin.js');
        return false;
      }
      _emit('[dsh] 安装完成（两包合并 OK）');
      onProgress?.call(100, '安装完成');
      return true;
    } catch (e) {
      _emit('[dsh] 安装异常：$e');
      return false;
    }
  }

  static Future<void> _download(String url, File dest, void Function(int) onPct) async {
    final client = HttpClient();
    client.userAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('Referer', 'https://www.feijipan.com/');
      final resp = await req.close();
      final total = resp.contentLength;
      final sink = dest.openWrite();
      var done = 0;
      var last = -1;
      await for (final chunk in resp) {
        sink.add(chunk);
        done += chunk.length;
        if (total > 0) {
          final pct = (done * 100 ~/ total).clamp(0, 100);
          if (pct != last) { last = pct; onPct(pct); }
        }
      }
      await sink.close();
    } finally {
      client.close();
    }
  }

  /// store zip 解压 —— 走原生 java.util.zip.ZipFile 流式解压。
  /// 【2026-12-19】Dart ZipDecoder.decodeBytes 把 484MB/2.3万文件全解进内存 → OOM 卡死；
  /// 原生 ZipFile 逐条拷贝零内存峰值，也不依赖目标目录预先存在。
  static Future<void> _unzipStore(File archive, String dest) async {
    await Directory(dest).create(recursive: true);
    final r = await _unzipChannel.invokeMethod<String>('unzipStore', {
      'zip': archive.path,
      'dest': dest,
    });
    _emit('[dsh] 解压完成 $r');
  }

  /// 流式 SHA-256：边读边算，不把 484MB 整读进内存（真机 OOM 根因之一）。
  static Future<String> _sha256File(File f) async {
    // sha256.bind(stream) 直接流式算完返回 Digest，一行搞定，零整读。
    final digest = await sha256.bind(f.openRead()).first;
    return digest.toString(); // crypto Digest.toString() = 小写 hex
  }

  /// 启动 dsh（走 init-sandbox.sh 进 proot）。
  static Future<bool> start() async {
    if (_process != null && _ready && _startupUrl != null) {
      _emit('[dsh] 已在运行');
      return true;
    }
    if (!await installed()) {
      _emit('[dsh] 未安装，先安装');
      return false;
    }
    final native = await NativeDeployer.deploy();
    if (native == null) {
      _emit('[dsh] 无法解析 native 库（非 Android）');
      return false;
    }
    final dm = DistroManager.instance;
    String rootfs;
    if (dm.isReady && await dm.defaultInstalled()) {
      rootfs = await dm.defaultRootfsPath();
    } else {
      final support = await getApplicationSupportDirectory();
      rootfs = CocoonEnvCatalog.globalRootfsDir(support.path);
    }
    final nativeDir = File(native.prootPath).parent.path;
    final base = File(rootfs).parent.path;
    final prefix = '$base/sandbox';
    final supportDir = File(rootfs).parent.parent.path;
    final initScript = '$prefix/init-sandbox.sh';
    if (!File(initScript).existsSync()) {
      _emit('[dsh] 沙箱不完整：init-sandbox.sh 未释放（先开一次终端）');
      return false;
    }

    // guest 命令：NARB_BACKEND=napi（0.3.0 必需）+ V8 缓存 + web 子命令。
    // Kotlin 字符串无插值问题，但这里 $ 全部是 Dart 变量或 shell 变量，注意区分。
    final guestCmd = 'cd /root && mkdir -p $envGuest/v8cache && '
        'export NARB_BACKEND=napi && '
        'export NODE_COMPILE_CACHE=$envGuest/v8cache && '
        'exec $nodeGuest --expose-internals $dshBinGuest '
        'web --no-open --host $host --port $defaultPort';

    // init-sandbox.sh <PREFIX> <ROOTFS> <NATIVE> <PROJECT> <TOOLCHAIN> <cmd...>
    final argv = <String>[
      '/system/bin/sh', initScript,
      prefix, rootfs, nativeDir, supportDir, '', guestCmd,
    ];
    _emit('[dsh] exec ${argv.join(' ')}');
    try {
      _process = await Process.start(argv[0], argv.sublist(1), workingDirectory: prefix);
    } catch (e) {
      _emit('[dsh] 启动失败：$e');
      return false;
    }
    _ready = false;
    _startupUrl = null;

    _process!.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      _emit(line);
      if (!_ready) {
        final m = _tokenRe.firstMatch(line);
        if (m != null) {
          _startupUrl = line.contains('dsh web:')
              ? line.substring(line.indexOf('http://'))
              : 'http://$host:${m.group(1)}/?token=${m.group(2)}';
          _port = int.tryParse(m.group(1)!) ?? defaultPort;
          _cleanUrl = 'http://$host:$_port';
          _ready = true;
          _emit('[dsh] READY $_cleanUrl（带 token 链接已就绪，打开浏览器将自动换 cookie）');
        }
      }
    });
    _process!.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(_emit);
    _process!.exitCode.then((code) {
      _emit('[dsh] 进程退出 code=$code');
      _process = null;
      _ready = false;
      _startupUrl = null;
    });
    return true;
  }

  static bool stop() {
    final p = _process;
    if (p == null) return false;
    _emit('[dsh] 停止');
    p.kill();
    _process = null;
    _ready = false;
    _startupUrl = null;
    return true;
  }
}
