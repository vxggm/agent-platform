// IDE 运行 / 预览引擎（Android 手机本地跑，桌面走 Web/HTML/布局直渲）。
//
// 【三种模式】
//   1. Web（HTML/CSS/JS）：直接起本地静态 HTTP 服务（127.0.0.1）返回项目文件，
//      IDE 内嵌 WebView 打开 → 改代码点 ▶ 0.1s 刷新，完全不用构建。
//   2. Android 布局（res/layout/*.xml 或 *.java）：先用 Dart XML 解析布局生成预览节点
//      在手机预览框直出界面（不跑 aapt、不签名、不装 APK）；若开启完整构建则走
//      现有 /toolchain 的 aapt2 + ecj + d8 + apksigner 打出真 APK 并拉起安装。
//   3. Markdown / 文本：直接在预览面板渲染。
//
// 【AI 联动】run() 返回结构化 JSON（ok / mode / message / errors），AI 拿到报错可自动修。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;

import '../data/build_profile_store.dart' show BuildProfileStore;
import '../ui/ide/ide_controller.dart';
import 'tool_registry.dart' show TerminalExecutor;

class IdeRunResult {
  IdeRunResult({
    required this.ok,
    required this.mode,
    required this.message,
    this.errors = const [],
    this.durationMs = 0,
  });
  final bool ok;
  final String mode;
  final String message;
  final List<IdeBuildError> errors;
  final int durationMs;

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'mode': mode,
        'message': message,
        'duration_ms': durationMs,
        'errors': errors.map((e) => e.toJson()).toList(),
      };
}

class IdeRunner {
  IdeRunner({required this.controller, this.terminal, this.toolchainDir = ''});

  final IdeController controller;
  final TerminalExecutor? terminal;
  final String toolchainDir;

  HttpServer? _server;
  String? _serverRoot;
  String? _serverUrl;

  /// 停止本地预览 HTTP 服务。
  Future<void> dispose() async {
    await _stopServer();
  }

  Future<void> _stopServer() async {
    final s = _server;
    _server = null;
    _serverUrl = null;
    _serverRoot = null;
    if (s != null) {
      await s.close(force: true);
    }
  }

  /// 启动（或复用）本地静态服务，根目录 = 当前对话工作区。
  Future<String> ensureServer() async {
    final root = controller.effectiveProjectRoot;
    if (_server != null && _serverRoot == root && _serverUrl != null) {
      return _serverUrl!;
    }
    await _stopServer();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _serverRoot = root;
    _serverUrl = 'http://127.0.0.1:${server.port}/';
    controller.log('本地预览服务已启动：$_serverUrl');
    server.listen((req) async {
      try {
        await _serve(req);
      } catch (_) {
        req.response.statusCode = 500;
        await req.response.close();
      }
    }, onError: (_) {});
    return _serverUrl!;
  }

  Future<void> _serve(HttpRequest req) async {
    final rawPath = Uri.decodeComponent(req.uri.path);
    final root = _serverRoot ?? controller.effectiveProjectRoot;
    var rel = rawPath.startsWith('/') ? rawPath.substring(1) : rawPath;
    if (rel.isEmpty) rel = 'index.html';
    var full = '$root/$rel';
    var f = File(full);
    if (!f.existsSync()) {
      // 尝试 index.html / web/index.html
      final alt = File('$root/web/$rel');
      if (alt.existsSync()) f = alt;
    }
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Cache-Control', 'no-store');
    if (!f.existsSync()) {
      res.statusCode = 404;
      res.headers.contentType = ContentType.html;
      res.write('<html><body style="font-family:sans-serif;padding:24px"><h3>404 找不到页面</h3><p>${req.uri.path}</p><p>请在项目根目录创建 index.html 或 html/ 目录。</p></body></html>');
      await res.close();
      return;
    }
    final ext = f.path.split('.').last.toLowerCase();
    switch (ext) {
      case 'html':
      case 'htm':
        res.headers.contentType = ContentType.html;
        break;
      case 'css':
        res.headers.contentType = ContentType('text', 'css', charset: 'utf-8');
        break;
      case 'js':
        res.headers.contentType = ContentType('application', 'javascript', charset: 'utf-8');
        break;
      case 'json':
        res.headers.contentType = ContentType.json;
        break;
      case 'png':
        res.headers.contentType = ContentType('image', 'png');
        break;
      case 'jpg':
      case 'jpeg':
        res.headers.contentType = ContentType('image', 'jpeg');
        break;
      case 'svg':
        res.headers.contentType = ContentType('image', 'svg+xml');
        break;
      default:
        res.headers.contentType = ContentType.text;
    }
    await res.addStream(f.openRead());
    await res.close();
  }

  Future<void> _saveOpenDirtyFiles() async {
    for (final t in controller.tabs) {
      if (t.isPreviewTab) continue; // 临时预览 Tab 永不写盘
      if (t.dirty) {
        final f = File(t.path);
        await f.parent.create(recursive: true);
        await f.writeAsString(t.controller.text);
        t.savedText = t.controller.text;
      }
    }
    if (controller.tabs.isNotEmpty) controller.refreshUi();
  }

  /// 主入口：构建并运行。
  Future<IdeRunResult> run({
    bool openPreview = true,
    bool fullApkBuild = false,
    bool dexPreview = false,
    String? entryHtml,
  }) async {
    final sw = Stopwatch()..start();
    if (controller.workspaceDir.isEmpty) {
      return IdeRunResult(ok: false, mode: 'none', message: '尚未绑定当前对话工作区');
    }
    controller.building = true;
    controller.lastErrors = const [];
    controller.refreshUi();

    try {
      await _saveOpenDirtyFiles();
      final root = controller.effectiveProjectRoot;

      // 1) 按当前激活编辑文件判定预览类型（用户正在编辑 main.xml 时
      //    即使工作区里同时有 index.html，也绝不能跳去网页预览）。
      final active = controller.activeTab;
      final activeRel = active == null ? '' : controller.relOf(active.path);
      final activeLower = activeRel.toLowerCase();
      controller.log('当前预览目标文件：${activeRel.isEmpty ? '（未打开文件，按项目入口判定）' : activeRel}');

      if (!fullApkBuild && activeLower.endsWith('.html')) {
        final url = await ensureServer();
        final fullUrl = '$url${Uri.encodeComponent(activeRel)}';
        controller.showWebPreview(fullUrl);
        controller.log('网页预览已刷新（0 构建）：$fullUrl');
        return IdeRunResult(
          ok: true,
          mode: 'web',
          message: '已刷新实时网页预览（无需打包）',
          durationMs: sw.elapsedMilliseconds,
        );
      }
      if (!fullApkBuild && (activeLower.endsWith('.xml') || activeLower.endsWith('.java'))) {
        final layout = await _findLayoutXml();
        if (layout != null) {
          final xml = await layout.readAsString();
          controller.showLayoutPreview(xml);
          controller.log('布局预览已生成（直出界面，未打包 APK）：${layout.path}');
          return IdeRunResult(
            ok: true,
            mode: 'layout',
            message: '布局实时预览已更新（未打包 APK）',
            durationMs: sw.elapsedMilliseconds,
          );
        }
      }
      if (!fullApkBuild && activeLower.endsWith('.md')) {
        controller.showFilePreview(await File(active!.path).readAsString(), 'markdown');
        return IdeRunResult(
          ok: true,
          mode: 'markdown',
          message: 'Markdown 预览已刷新',
          durationMs: sw.elapsedMilliseconds,
        );
      }

      // 2) 无构建完整预览：AI 自定义脚本优先，内置 ecj → d8 兜底
      if (dexPreview) {
        return await _buildDexPreview(sw);
      }

      // 3) 完整 APK 构建：AI 自定义脚本优先，内置 aapt2 → ecj → d8 → apksigner 兜底
      if (fullApkBuild) {
        return await _buildApk(sw);
      }

      // 3) 未打开明确文件时回退项目入口判定
      final webEntry = await _findWebEntry(entryHtml);
      if (webEntry != null) {
        final url = await ensureServer();
        final fullUrl = '$url${Uri.encodeComponent(webEntry)}';
        controller.showWebPreview(fullUrl);
        controller.log('网页预览已刷新（0 构建）：$fullUrl');
        return IdeRunResult(
          ok: true,
          mode: 'web',
          message: '已刷新实时网页预览（无需打包）',
          durationMs: sw.elapsedMilliseconds,
        );
      }
      final layout = await _findLayoutXml();
      if (layout != null) {
        final xml = await layout.readAsString();
        controller.showLayoutPreview(xml);
        controller.log('布局预览已生成（直出界面，未打包 APK）：${layout.path}');
        return IdeRunResult(
          ok: true,
          mode: 'layout',
          message: '布局实时预览已更新（未打包 APK）',
          durationMs: sw.elapsedMilliseconds,
        );
      }

      final md = await _firstFileByExt('.md');
      if (md != null) {
        controller.showFilePreview(await md.readAsString(), 'markdown');
        return IdeRunResult(
          ok: true,
          mode: 'markdown',
          message: 'Markdown 预览已刷新',
          durationMs: sw.elapsedMilliseconds,
        );
      }

      final javaFiles = await controller.findFilesByExt('.java');
      if (javaFiles.isNotEmpty) {
        final names = javaFiles.take(8).map((f) => controller.relOf(f.path)).join('、');
        controller.showFilePreview(
          '# Java 项目源码\n\n已发现 ${javaFiles.length} 个 Java 文件：\n\n'
              '${javaFiles.map((f) => '- `${controller.relOf(f.path)}`').take(30).join('\n')}\n\n'
              '> 点顶栏「完整打包」按钮（或 AI 调 ide_build_run(full_apk=true)）即可用 aapt2 + ecj + d8 编译成 APK 安装到手机。',
          'markdown',
        );
        return IdeRunResult(
          ok: true,
          mode: 'preview',
          message: '当前工作区是 Java 项目（$names），已展示源码概览；要生成独立 APK 请用「打包 APK」',
          durationMs: sw.elapsedMilliseconds,
        );
      }

      controller.log('工作区内暂无可预览的 HTML / XML / Markdown 文件');
      return IdeRunResult(
        ok: false,
        mode: 'none',
        message: '工作区没有可预览的入口文件（可新建网页模板 index.html 或安卓布局 res/layout/main.xml）',
        durationMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      controller.log('运行异常：$e');
      return IdeRunResult(
        ok: false,
        mode: 'error',
        message: '运行异常：$e',
        durationMs: sw.elapsedMilliseconds,
      );
    } finally {
      controller.building = false;
      controller.refreshUi();
    }
  }

  Future<String?> _findWebEntry(String? explicit) async {
    if (explicit != null && explicit.isNotEmpty) {
      if (File('${controller.effectiveProjectRoot}/$explicit').existsSync()) return explicit;
    }
    const candidates = ['index.html', 'web/index.html', 'html/index.html', 'app/index.html'];
    for (final c in candidates) {
      if (File('${controller.effectiveProjectRoot}/$c').existsSync()) return c;
    }
    final htmls = await controller.findFilesByExt('.html', maxDepth: 3);
    if (htmls.isEmpty) return null;
    return controller.relOf(htmls.first.path);
  }

  Future<File?> _findLayoutXml() async {
    final root = controller.effectiveProjectRoot;
    final candidates = [
      '$root/res/layout/main.xml',
      '$root/res/layout/activity_main.xml',
      '$root/src/main/res/layout/activity_main.xml',
    ];
    for (final p in candidates) {
      final f = File(p);
      if (f.existsSync()) return f;
    }
    final xmls = await controller.findFilesByExt('.xml', maxDepth: 4);
    for (final f in xmls) {
      if (f.path.contains('/layout/')) return f;
    }
    return null;
  }

  Future<File?> _firstFileByExt(String ext) async {
    final list = await controller.findFilesByExt(ext, maxDepth: 3);
    return list.isEmpty ? null : list.first;
  }

  Future<String> _tcDir() async {
    if (toolchainDir.isNotEmpty) return toolchainDir;
    if (!kIsWeb && Platform.isAndroid) return '/toolchain';
    // 桌面端：依次探测常见 toolchain 位置
    final candidates = <String>[
      if (Platform.environment['COCOON_TOOLCHAIN'] != null)
        Platform.environment['COCOON_TOOLCHAIN']!,
      '${Platform.environment['HOME'] ?? ''}/.cocoon/toolchain',
      '${Platform.environment['USERPROFILE'] ?? ''}\\.cocoon\\toolchain',
      '/opt/cocoon/toolchain',
    ];
    for (final c in candidates) {
      if (c.isEmpty) continue;
      if (File('$c/android.jar').existsSync() && File('$c/ecj.jar').existsSync()) {
        return c;
      }
    }
    return candidates.firstWhere((c) => c.isNotEmpty, orElse: () => '/toolchain');
  }

  /// [_tcDir] 的同步版本（供自定义脚本调用传参）。
  String _tcDirSync() {
    if (toolchainDir.isNotEmpty) return toolchainDir;
    if (!kIsWeb && Platform.isAndroid) return '/toolchain';
    final env = Platform.environment['COCOON_TOOLCHAIN'];
    if (env != null && env.isNotEmpty && File('$env/android.jar').existsSync()) return env;
    final home = Platform.environment['HOME'] ?? '';
    final c = '$home/.cocoon/toolchain';
    if (File('$c/android.jar').existsSync()) return c;
    return '/toolchain';
  }

  /// 找 AI 自定义编译脚本：.ide-build.sh 优先，其次 .ide/build.sh。
  /// 脚本可用绝对路径指定任意工具及调用方式；输出约定：
  ///   · dex 预览：打印 `IDE_DEX_OK: <classes.dex 绝对路径>`
  ///   · APK 打包：打印 `IDE_APK_OK: <app-debug.apk 绝对路径>`
  Future<File?> _findCustomBuildScript(String root) async {
    // 全局激活的编译方案优先（照角色卡激活即生效），落盘为工作区脚本后统一执行。
    final activeProfile = await BuildProfileStore.instance.active();
    if (activeProfile != null && activeProfile.script.trim().isNotEmpty) {
      final profileScript = File('$root/.ide-build.sh');
      await profileScript.writeAsString(activeProfile.script);
      controller.log('使用激活的编译方案：${activeProfile.name}');
      return profileScript;
    }
    for (final rel in ['.ide-build.sh', '.ide/build.sh']) {
      final f = File('$root/$rel');
      if (await f.exists()) return f;
    }
    return null;
  }

  /// 执行 AI 自定义编译脚本，流式回显；返回 stdout 与是否成功（IDE_OK 标记或退出码 0）。
  Future<(String, bool)?> _runCustomBuildScript(
    File script,
    String root,
    String mode,
    Stopwatch sw,
  ) async {
    final term = terminal;
    if (term == null || !term.isAvailable) return null;
    final okMarker = mode == 'dex' ? 'IDE_DEX_OK:' : 'IDE_APK_OK:';
    controller.log('使用 AI 自定义编译脚本：${controller.relOf(script.path)}');
    void feed(String text) {
      final clean = text
          .replaceAll(RegExp(r'\x1b\[[0-9;]*[A-Za-z]'), '')
          .replaceAll('\r', '');
      for (final line in clean.split('\n')) {
        if (line.trim().isNotEmpty) controller.log(line.trim());
      }
    }
    final modeArg = mode == 'dex' ? 'dex' : 'apk';
    final out = await term.run(
      "sh -c ${_shQuote(script.path)} $modeArg ${_shQuote(root)} ${_shQuote(_tcDirSync())}",
      timeoutMs: 300000,
      onOutput: feed,
    );
    final ok = out.contains(okMarker);
    if (!ok) {
      final errs = <IdeBuildError>[];
      for (final line in out.split('\n')) {
        final m = RegExp(r'([^:\s]+\.(java|kt|cpp|c)):(\d+)').firstMatch(line);
        if (m != null) {
          errs.add(IdeBuildError(file: m.group(1)!, line: int.tryParse(m.group(3)!) ?? 0, message: line.trim()));
        } else if (line.contains('IDE_ERROR')) {
          errs.add(IdeBuildError(file: '', line: 0, message: line.trim()));
        }
      }
      controller.lastErrors = errs;
      controller.log('自定义脚本未产出 $okMarker，共 ${errs.length} 个错误');
    }
    return (out, ok);
  }

  /// 无构建完整预览：AI 自定义脚本优先，内置 ecj 编 Java → d8 转 dex → 宿主 IdePreviewActivity 反射执行。
  /// 跳过 aapt2 / 资源打包 / apksigner / 安装，秒级跑起游戏逻辑。
  Future<IdeRunResult> _buildDexPreview(Stopwatch sw) async {
    final root0 = controller.effectiveProjectRoot;
    final custom = await _findCustomBuildScript(root0);
    if (custom != null) {
      final res = await _runCustomBuildScript(custom, root0, 'dex', sw);
      if (res != null) {
        final (out, ok) = res;
        if (!ok) {
          return IdeRunResult(ok: false, mode: 'dex-preview',
              message: '自定义脚本构建失败，可在「日志」面板查看详情', durationMs: sw.elapsedMilliseconds);
        }
        final dexPath = RegExp(r'IDE_DEX_OK:\s*(\S+)').firstMatch(out)?.group(1);
        if (dexPath != null && dexPath.isNotEmpty) {
          final entryClass = _findEntryClass(root0);
          try {
            const ch = MethodChannel('workspace2/open_file');
            final msg = await ch.invokeMethod<String>('launchDexPreview', {
              'dexPath': dexPath,
              'entryClass': entryClass,
              'label': controller.activeTab?.name ?? '完整预览',
            });
            controller.log('完整预览已启动：$msg（入口 $entryClass）');
            return IdeRunResult(ok: true, mode: 'dex-preview',
                message: '完整预览已启动：$entryClass（自定义脚本 dex 热加载）', durationMs: sw.elapsedMilliseconds);
          } catch (e) {
            return IdeRunResult(ok: false, mode: 'dex-preview',
                message: '拉起宿主预览 Activity 失败：$e', durationMs: sw.elapsedMilliseconds);
          }
        }
      }
    }
    final term = terminal;
    if (term == null || !term.isAvailable) {
      return IdeRunResult(
        ok: false,
        mode: 'dex-preview',
        message: '终端环境未就绪，无法编译 dex。请先到「设置 → 下载环境」安装工具链与 JRE17。',
        durationMs: sw.elapsedMilliseconds,
      );
    }
    final root = controller.effectiveProjectRoot;
    final tc = await _tcDir();
    final javaBin = Platform.environment['COCOON_JAVA'] ??
        (Platform.environment['JAVA_HOME'] != null
            ? '${Platform.environment['JAVA_HOME']}/bin/java'
            : 'java');
    if (!File('$tc/android.jar').existsSync() || !File('$tc/ecj.jar').existsSync() || !File('$tc/d8.jar').existsSync()) {
      return IdeRunResult(
        ok: false,
        mode: 'dex-preview',
        message: '编译工具链未就绪（$tc）：需要 android.jar / ecj.jar / d8.jar。请到「设置 → 下载环境」安装。',
        durationMs: sw.elapsedMilliseconds,
      );
    }
    final script = r'''
set -u
ROOT="$1"
TC="$2"
JAVA="$3"
"$JAVA" -version >/dev/null 2>&1 || { echo "IDE_ERROR: 找不到 java（需要 JDK 17）" >&2; exit 10; }
cd "$ROOT" || exit 1
BUILD="$ROOT/.ide-build"
mkdir -p "$BUILD/classes" "$BUILD/dex-preview"
rm -rf "$BUILD/classes" "$BUILD/dex-preview"
mkdir -p "$BUILD/classes" "$BUILD/dex-preview"

find "$ROOT/src" "$ROOT/gen" "$BUILD/gen" -name '*.java' 2>/dev/null > "$BUILD/sources.txt"
if [ ! -s "$BUILD/sources.txt" ]; then
  find "$ROOT" -name '*.java' -not -path "$BUILD/*" 2>/dev/null > "$BUILD/sources.txt"
fi
if [ ! -s "$BUILD/sources.txt" ]; then
  echo "IDE_ERROR: 工作区没有 .java 源文件" >&2
  exit 11
fi
echo "[IDE] 1/2 Java 编译（ecj）..."
"$JAVA" -jar "$TC/ecj.jar" -source 1.8 -target 1.8 -encoding UTF-8 \
  -cp "$TC/android.jar" -d "$BUILD/classes" @"$BUILD/sources.txt" \
  || { echo "IDE_ERROR: Java 编译失败" >&2; exit 12; }

echo "[IDE] 2/2 转 DEX（d8）..."
find "$BUILD/classes" -name '*.class' > "$BUILD/classes.txt"
"$JAVA" -cp "$TC/d8.jar" com.android.tools.r8.D8 --release --lib "$TC/android.jar" \
  --output "$BUILD/dex-preview" @"$BUILD/classes.txt" \
  || { echo "IDE_ERROR: d8 转换失败" >&2; exit 13; }
echo "IDE_DEX_OK: $BUILD/dex-preview/classes.dex"
''';
    controller.log('开始无构建完整预览（ecj → d8 → 宿主加载，不打包不签名）…');
    void feed(String text) {
      final clean = text
          .replaceAll(RegExp(r'\x1b\[[0-9;]*[A-Za-z]'), '')
          .replaceAll('\r', '');
      for (final line in clean.split('\n')) {
        if (line.trim().isNotEmpty) controller.log(line.trim());
      }
    }
    final out = await term.run(
      "sh -c ${_shQuote(script)} ide-dex ${_shQuote(root)} ${_shQuote(tc)} ${_shQuote(javaBin)}",
      timeoutMs: 120000,
      onOutput: feed,
    );
    if (!out.contains('IDE_DEX_OK:')) {
      final errs = <IdeBuildError>[];
      for (final line in out.split('\n')) {
        final m = RegExp(r'([^:\s]+\.java):(\d+)').firstMatch(line);
        if (m != null) {
          errs.add(IdeBuildError(file: m.group(1)!, line: int.tryParse(m.group(2)!) ?? 0, message: line.trim()));
        } else if (line.contains('IDE_ERROR')) {
          errs.add(IdeBuildError(file: '', line: 0, message: line.trim()));
        }
      }
      controller.lastErrors = errs;
      return IdeRunResult(
        ok: false,
        mode: 'dex-preview',
        message: 'dex 编译失败，共 ${errs.length} 个错误，可在「日志」面板查看详情',
        errors: errs,
        durationMs: sw.elapsedMilliseconds,
      );
    }
    final dexFile = File('$root/.ide-build/dex-preview/classes.dex');
    final entryClass = _findEntryClass(root);
    try {
      const ch = MethodChannel('workspace2/open_file');
      final msg = await ch.invokeMethod<String>('launchDexPreview', {
        'dexPath': dexFile.path,
        'entryClass': entryClass,
        'label': controller.activeTab?.name ?? '完整预览',
      });
      controller.log('完整预览已启动：$msg（入口 $entryClass）');
      return IdeRunResult(
        ok: true,
        mode: 'dex-preview',
        message: '完整预览已启动：$entryClass（dex 热加载，无需打包安装）',
        durationMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      return IdeRunResult(
        ok: false,
        mode: 'dex-preview',
        message: '拉起宿主预览 Activity 失败：$e',
        durationMs: sw.elapsedMilliseconds,
      );
    }
  }

  /// 探测入口类名：优先 GameMain，其次含 createView(Activity) 的 public class。
  String _findEntryClass(String root) {
    const preferred = 'GameMain';
    final srcDir = Directory('$root/src');
    if (!srcDir.existsSync()) return preferred;
    String? fallback;
    for (final f in srcDir.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.java')) continue;
      final text = f.readAsStringSync();
      final pkg = RegExp(r'^\s*package\s+([\w.]+)\s*;', multiLine: true)
          .firstMatch(text)?.group(1);
      for (final m in RegExp(r'public\s+class\s+(\w+)').allMatches(text)) {
        final cls = m.group(1)!;
        final full = pkg == null || pkg.isEmpty ? cls : '$pkg.$cls';
        if (cls == preferred) return full;
        if (text.contains('createView') && fallback == null) fallback = full;
      }
    }
    return fallback ?? preferred;
  }

  /// 完整增量 APK 构建：AI 自定义脚本优先，内置 aapt2 + ecj + d8 + apksigner 兜底。
  Future<IdeRunResult> _buildApk(Stopwatch sw) async {
    final rootCustom = controller.effectiveProjectRoot;
    final custom = await _findCustomBuildScript(rootCustom);
    if (custom != null) {
      final res = await _runCustomBuildScript(custom, rootCustom, 'apk', sw);
      if (res != null) {
        final (out, ok) = res;
        if (!ok) {
          return IdeRunResult(ok: false, mode: 'apk',
              message: '自定义脚本构建失败，可在「日志」面板查看详情', durationMs: sw.elapsedMilliseconds);
        }
        final apkPath = RegExp(r'IDE_APK_OK:\s*(\S+)').firstMatch(out)?.group(1);
        return IdeRunResult(
          ok: true,
          mode: 'apk',
          message: 'APK 打包成功（自定义脚本）：${apkPath ?? 'app-debug.apk'}',
          durationMs: sw.elapsedMilliseconds,
        );
      }
    }
    final term = terminal;
    if (term == null || !term.isAvailable) {
      return IdeRunResult(
        ok: false,
        mode: 'apk',
        message: '本机终端环境未就绪，无法执行完整 APK 打包。请先到「设置 → 下载环境」安装工具链与 JRE17，或用实时网页预览。',
        durationMs: sw.elapsedMilliseconds,
      );
    }
    final root = controller.effectiveProjectRoot;
    final tc = await _tcDir();
    // 桌面端 toolchain 未就绪时给明确中文指引（不盲目跑 sh -c）
    if (!kIsWeb && Platform.isWindows) {
      return IdeRunResult(
        ok: false,
        mode: 'apk',
        message: 'Windows 端完整 APK 打包需要：① JDK 17（java 在 PATH）② 工具链 jar 包（android.jar/ecj.jar/d8.jar/apksigner.jar/aapt2.exe，'
            '放到 %USERPROFILE%\\.cocoon\\toolchain 或设置环境变量 COCOON_TOOLCHAIN）。'
            '网页 / 布局实时预览不需要这些，可直接点 ▶ 使用。',
        durationMs: sw.elapsedMilliseconds,
      );
    }
    final javaBin = Platform.environment['COCOON_JAVA'] ??
        (Platform.environment['JAVA_HOME'] != null
            ? '${Platform.environment['JAVA_HOME']}/bin/java'
            : 'java');
    final pyBin = Platform.environment['COCOON_PYTHON'] ?? 'python3';
    if (!File('$tc/android.jar').existsSync() || !File('$tc/ecj.jar').existsSync()) {
      final hint = kIsWeb || Platform.isAndroid
          ? '请到「设置 → 下载环境」安装编译工具链与 JRE17'
          : '桌面端请把工具链放到 ~/.cocoon/toolchain（或设置 COCOON_TOOLCHAIN），并确保 JDK 17 可用';
      return IdeRunResult(
        ok: false,
        mode: 'apk',
        message: '完整 APK 打包工具链未就绪（$tc）：$hint。实时预览不需工具链，可直接点 ▶ 使用。',
        durationMs: sw.elapsedMilliseconds,
      );
    }
    // 在会话工作区内建 .ide-build 缓存目录（bin/classes, gen）
    final script = r'''
set -u
ROOT="$1"
TC="$2"
JAVA="$3"
PY="$4"
"$JAVA" -version >/dev/null 2>&1 || { echo "IDE_ERROR: 找不到 java（需要 JDK 17），请安装或设置 COCOON_JAVA" >&2; exit 10; }
cd "$ROOT" || exit 1
BUILD="$ROOT/.ide-build"
mkdir -p "$BUILD/classes" "$BUILD/gen" "$BUILD/res-compiled" "$BUILD/dex"
[ -f "$BUILD/debug.keystore" ] || cp "$TC/debug.keystore" "$BUILD/debug.keystore"

# 1) 找 AndroidManifest.xml 与资源目录
MANIFEST="$ROOT/AndroidManifest.xml"
[ -f "$MANIFEST" ] || MANIFEST="$ROOT/app/src/main/AndroidManifest.xml"
[ -f "$MANIFEST" ] || MANIFEST="$ROOT/src/main/AndroidManifest.xml"
if [ ! -f "$MANIFEST" ]; then
  echo "IDE_ERROR: 找不到 AndroidManifest.xml，无法打包独立 APK" >&2
  exit 11
fi
RES="$ROOT/res"
[ -d "$RES" ] || RES="$ROOT/app/src/main/res"
[ -d "$RES" ] || RES="$ROOT/src/main/res"

echo "[IDE] 1/5 编译资源 aapt2..."
if [ -d "$RES" ]; then
  "$TC/aapt2" compile --dir "$RES" -o "$BUILD/res.zip" || { echo "IDE_ERROR: aapt2 compile 失败" >&2; exit 12; }
fi

echo "[IDE] 2/5 链接资源生成 R.java..."
if [ -d "$RES" ]; then
  "$TC/aapt2" link -o "$BUILD/resources.ap_" -I "$TC/android.jar" \
    --manifest "$MANIFEST" --java "$BUILD/gen" --auto-add-overlay "$BUILD/res.zip" \
    || { echo "IDE_ERROR: aapt2 link 失败" >&2; exit 13; }
else
  "$TC/aapt2" link -o "$BUILD/resources.ap_" -I "$TC/android.jar" \
    --manifest "$MANIFEST" --java "$BUILD/gen" || { echo "IDE_ERROR: aapt2 link 失败" >&2; exit 13; }
fi

echo "[IDE] 3/5 Java 编译（ecj）..."
find "$ROOT/src" "$ROOT/gen" "$BUILD/gen" -name '*.java' 2>/dev/null > "$BUILD/sources.txt"
if [ ! -s "$BUILD/sources.txt" ]; then
  find "$ROOT" -name '*.java' -not -path "$BUILD/*" 2>/dev/null > "$BUILD/sources.txt"
fi
"$JAVA" -jar "$TC/ecj.jar" -source 1.8 -target 1.8 -encoding UTF-8 \
  -cp "$TC/android.jar" -d "$BUILD/classes" @"$BUILD/sources.txt" \
  || { echo "IDE_ERROR: Java 编译失败" >&2; exit 14; }

echo "[IDE] 4/5 转 DEX（d8）..."
find "$BUILD/classes" -name '*.class' > "$BUILD/classes.txt"
"$JAVA" -cp "$TC/d8.jar" com.android.tools.r8.D8 --release --lib "$TC/android.jar" \
  --output "$BUILD/dex" @"$BUILD/classes.txt" \
  || { echo "IDE_ERROR: d8 转换失败" >&2; exit 15; }

echo "[IDE] 5/5 打包并签名 APK..."
"$PY" - "$BUILD/resources.ap_" "$BUILD/dex/classes.dex" "$BUILD/unsigned.apk" <<'PY'
import sys, zipfile
src, dex, out = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(src, 'r') as zin, zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as zout:
    for item in zin.infolist():
        if item.filename == 'classes.dex':
            continue
        zout.writestr(item, zin.read(item.filename))
    zout.write(dex, 'classes.dex')
PY
[ -f "$BUILD/unsigned.apk" ] || cp "$BUILD/resources.ap_" "$BUILD/unsigned.apk"
"$JAVA" -jar "$TC/apksigner.jar" sign --ks "$BUILD/debug.keystore" --ks-pass pass:android "$BUILD/unsigned.apk" \
  || "$JAVA" -cp "$TC/apksigner.jar" com.android.apksigner.ApkSignerTool sign --ks "$BUILD/debug.keystore" --ks-pass pass:android "$BUILD/unsigned.apk" \
  || { echo "IDE_ERROR: APK 签名失败" >&2; exit 16; }
cp "$BUILD/unsigned.apk" "$ROOT/app-debug.apk"
echo "IDE_APK_OK: $ROOT/app-debug.apk"
''';
    controller.log('开始完整打包 APK（aapt2 → ecj → d8 → apksigner）…');
    void feed(String text) {
      final clean = text
          .replaceAll(RegExp(r'\x1b\[[0-9;]*[A-Za-z]'), '')
          .replaceAll('\r', '');
      for (final line in clean.split('\n')) {
        if (line.trim().isNotEmpty) controller.log(line.trim());
      }
    }

    final out = await term.run(
      "sh -c ${_shQuote(script)} ide-build ${_shQuote(root)} ${_shQuote(tc)} ${_shQuote(javaBin)} ${_shQuote(pyBin)}",
      timeoutMs: 180000,
      onOutput: feed,
    );
    if (out.contains('IDE_APK_OK:')) {
      controller.log('APK 打包成功：$root/app-debug.apk');
      return IdeRunResult(
        ok: true,
        mode: 'apk',
        message: 'APK 已打包成功：app-debug.apk（可在文件管理或下载目录安装，或用 install_apk 工具安装）',
        durationMs: sw.elapsedMilliseconds,
      );
    }
    final errs = <IdeBuildError>[];
    for (final line in out.split('\n')) {
      // ecj 错误格式：文件名:行号 或 文件名 (line) / file:///...:line:col
      final m = RegExp(r'([^:\s]+\.java):(\d+)').firstMatch(line);
      if (m != null) {
        errs.add(IdeBuildError(
          file: m.group(1)!,
          line: int.tryParse(m.group(2)!) ?? 0,
          message: line.trim(),
        ));
      } else if (line.contains('IDE_ERROR')) {
        errs.add(IdeBuildError(file: '', line: 0, message: line.trim()));
      }
    }
    controller.lastErrors = errs;
    return IdeRunResult(
      ok: false,
      mode: 'apk',
      message: 'APK 打包失败，共 ${errs.length} 个错误，可在「日志」面板查看详情',
      errors: errs,
      durationMs: sw.elapsedMilliseconds,
    );
  }

  static String _shQuote(String s) => "'" + s.replaceAll("'", "'\\''") + "'";
}

// 结束