// 插件安装器 —— 一代 PluginStore.installFromZip / MarketActivity.installPluginFromMarket
// 的 Dart 移植。市场「一键自动安装」与 AI install_plugin / publish_plugin 共用。
//
// 【一代真源】
//   data/PluginStore.kt:145-179 installFromZip（解包 → 读 manifest → 覆盖安装 → 默认启用）
//   data/PluginStore.kt:231-247 packToZip（已装插件 → zip，供 AI 发布用）
//   MarketActivity.kt:181-196 installPluginFromMarket（下载 → 解包 → 刷新）
//
// 【二代落地形态】
//   装到 <appSupport>/skills/<id>/（与 SkillManager 共用目录），
//   这样「装完立即能用」——use_skill 立刻能 list/run，不用两套目录。
//   manifest 规范化：一代 format=agentpad-plugin + entry，二代 id/name/desc/main。
//   两者都认，写回时统一成二代 SkillManifest 能读的格式（补 main 字段）。
//   ⚠ 不硬编码任何 token / key；下载走公开接口，发布走回调注入的 MarketApi。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'skill_engine.dart';

/// 安装结果。
class PluginInstallResult {
  const PluginInstallResult({
    required this.ok,
    required this.message,
    this.id = '',
    this.name = '',
  });

  final bool ok;
  final String message;
  final String id;
  final String name;
}

/// 插件安装器（单例）。
class PluginInstaller {
  PluginInstaller._();
  static final PluginInstaller instance = PluginInstaller._();

  Future<String> _baseDir() async =>
      '${(await getApplicationSupportDirectory()).path}/skills';

  /// 从 URL 下载 zip 并安装（市场一键安装 / AI install_plugin(url)）。
  Future<PluginInstallResult> installFromUrl(String url) async {
    if (url.isEmpty) {
      return const PluginInstallResult(ok: false, message: '下载地址为空');
    }
    try {
      final uri = Uri.parse(url.startsWith('http') ? url : 'https://agentpad.ddns.ge$url');
      final resp = await http.get(uri).timeout(const Duration(minutes: 3));
      if (resp.statusCode != 200) {
        return PluginInstallResult(
          ok: false,
          message: '下载失败：HTTP ${resp.statusCode}',
        );
      }
      return installFromBytes(resp.bodyBytes);
    } catch (e) {
      return PluginInstallResult(ok: false, message: '下载失败：$e');
    }
  }

  /// 从本地 zip 路径安装（AI install_plugin 本地包）。
  Future<PluginInstallResult> installFromPath(String path) async {
    try {
      final f = File(path);
      if (!await f.exists()) {
        return PluginInstallResult(ok: false, message: '插件包不存在：$path');
      }
      return installFromBytes(await f.readAsBytes());
    } catch (e) {
      return PluginInstallResult(ok: false, message: '读取插件包失败：$e');
    }
  }

  /// 从 zip 字节安装（核心，照一代 installFromZip）。
  Future<PluginInstallResult> installFromBytes(List<int> bytes) async {
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      // 1) 找 manifest.json（兼容根目录直接放 / 单层子目录包裹）
      ArchiveFile? manifestFile;
      String manifestPrefix = '';
      for (final f in archive.files) {
        if (f.isFile && _baseName(f.name) == 'manifest.json') {
          manifestFile = f;
          final idx = f.name.lastIndexOf('manifest.json');
          manifestPrefix = idx > 0 ? f.name.substring(0, idx) : '';
          break;
        }
      }
      if (manifestFile == null) {
        return const PluginInstallResult(
          ok: false,
          message: '插件包缺少 manifest.json',
        );
      }
      final raw = manifestFile.content;
      final text = raw is List<int>
          ? utf8.decode(raw, allowMalformed: true)
          : '$raw';
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        return const PluginInstallResult(ok: false, message: 'manifest.json 格式错误');
      }
      final m = Map<String, dynamic>.from(decoded);
      // format 校验：一代要求 agentpad-plugin，但允许省略（二代自有技能包）。
      final format = '${m['format'] ?? ''}';
      if (format.isNotEmpty && format != 'agentpad-plugin') {
        return PluginInstallResult(
          ok: false,
          message: '清单格式不正确（format=$format）',
        );
      }
      final id = '${m['id'] ?? m['skill_id'] ?? ''}'.trim();
      if (id.isEmpty || id.contains('/') || id.contains('..')) {
        return const PluginInstallResult(ok: false, message: '清单缺少合法 id');
      }
      // 入口文件：一代 entry，二代 main，默认 main.js
      final entry = '${m['entry'] ?? m['main'] ?? 'main.js'}';
      // 规范化成二代 SkillManifest 能读的 JSON（补 main 字段）
      m['id'] = id;
      m['main'] = entry;
      final normalized = jsonEncode(m);

      // 2) 解包到临时目录（防路径穿越）
      final base = await _baseDir();
      final tmp = Directory('$base/.install-tmp-$id');
      if (await tmp.exists()) await tmp.delete(recursive: true);
      await tmp.create(recursive: true);
      for (final f in archive.files) {
        if (!f.isFile) continue;
        var rel = f.name;
        if (manifestPrefix.isNotEmpty && rel.startsWith(manifestPrefix)) {
          rel = rel.substring(manifestPrefix.length);
        }
        if (rel.isEmpty || rel.contains('..')) continue;
        final target = File('${tmp.path}/$rel');
        await target.parent.create(recursive: true);
        final content = f.content;
        if (content is List<int>) {
          await target.writeAsBytes(content, flush: true);
        } else {
          await target.writeAsString('$content', flush: true);
        }
      }
      // 写规范化 manifest
      await File('${tmp.path}/manifest.json').writeAsString(normalized, flush: true);

      // 3) 校验 JS 入口（type=js 时）
      final type = '${m['type'] ?? 'js'}';
      if (type == 'js' && !await File('${tmp.path}/$entry').exists()) {
        await tmp.delete(recursive: true);
        return PluginInstallResult(
          ok: false,
          message: '缺少 JS 入口文件：$entry',
        );
      }

      // 4) 覆盖安装到 skills/<id>/
      final dst = Directory('$base/$id');
      if (await dst.exists()) await dst.delete(recursive: true);
      await tmp.rename(dst.path);

      // 5) 让 use_skill 立刻看到（清缓存重扫）
      SkillManager.instance.reload();

      return PluginInstallResult(
        ok: true,
        message: '插件「${m['name'] ?? id}」已安装并启用，可立即用 use_skill 调用',
        id: id,
        name: '${m['name'] ?? id}',
      );
    } catch (e) {
      return PluginInstallResult(ok: false, message: '安装失败：$e');
    }
  }

  /// 从源码创建插件（AI create_skill 用，无需打包 zip）。
  Future<PluginInstallResult> installFromSource({
    required String manifestJson,
    required Map<String, String> files,
  }) async {
    try {
      final decoded = jsonDecode(manifestJson);
      if (decoded is! Map) {
        return const PluginInstallResult(ok: false, message: '清单必须是 JSON 对象');
      }
      final m = Map<String, dynamic>.from(decoded);
      final id = '${m['id'] ?? ''}'.trim();
      if (id.isEmpty || id.contains('/') || id.contains('..')) {
        return const PluginInstallResult(ok: false, message: '清单缺少合法 id');
      }
      final entry = '${m['main'] ?? m['entry'] ?? 'main.js'}';
      if ((files[entry] ?? '').trim().isEmpty) {
        return PluginInstallResult(ok: false, message: '缺少 JS 入口文件：$entry');
      }
      m['id'] = id;
      m['main'] = entry;
      final base = await _baseDir();
      final dst = Directory('$base/$id');
      if (await dst.exists()) await dst.delete(recursive: true);
      await dst.create(recursive: true);
      await File('${dst.path}/manifest.json')
          .writeAsString(jsonEncode(m), flush: true);
      for (final e in files.entries) {
        if (e.key.contains('..') || e.key.startsWith('/')) continue;
        final target = File('${dst.path}/${e.key}');
        await target.parent.create(recursive: true);
        await target.writeAsString(e.value, flush: true);
      }
      SkillManager.instance.reload();
      return PluginInstallResult(
        ok: true,
        message: '插件「${m['name'] ?? id}」已创建并启用',
        id: id,
        name: '${m['name'] ?? id}',
      );
    } catch (e) {
      return PluginInstallResult(ok: false, message: '创建插件失败：$e');
    }
  }

  /// 把已装插件打包成 zip 字节（AI publish_plugin 用）。
  Future<List<int>?> packToBytes(String id) async {
    try {
      final dir = Directory('${await _baseDir()}/$id');
      if (!await dir.exists()) return null;
      final archive = Archive();
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = e.path.substring(dir.path.length + 1).replaceAll('\\', '/');
        final bytes = await e.readAsBytes();
        archive.addFile(ArchiveFile(rel, bytes.length, bytes));
      }
      return ZipEncoder().encode(archive);
    } catch (_) {
      return null;
    }
  }

  /// 把已装插件打包成 zip 文件（供 MarketApi.upload）。
  Future<String?> packToPath(String id) async {
    final bytes = await packToBytes(id);
    if (bytes == null) return null;
    try {
      final tmp = await getTemporaryDirectory();
      final path = '${tmp.path}/plugin-$id-${DateTime.now().millisecondsSinceEpoch}.zip';
      await File(path).writeAsBytes(bytes, flush: true);
      return path;
    } catch (_) {
      return null;
    }
  }

  /// 列出本地已装插件（id — name vversion — main）。
  Future<String> listInstalled() async {
    final base = await _baseDir();
    final dir = Directory(base);
    if (!await dir.exists()) return '（没有已安装插件）';
    final out = <String>[];
    await for (final e in dir.list(followLinks: false)) {
      if (e is! Directory || e.path.endsWith('.install-tmp')) continue;
      final mf = File('${e.path}/manifest.json');
      if (!await mf.exists()) continue;
      try {
        final m = jsonDecode(await mf.readAsString());
        if (m is! Map) continue;
        out.add('${m['id'] ?? e.path.split(Platform.pathSeparator).last} — '
            '${m['name'] ?? '未命名'} v${m['version'] ?? '1.0.0'}');
      } catch (_) {}
    }
    return out.isEmpty ? '（没有已安装插件）' : out.join('\n');
  }

  /// 卸载本地插件。
  Future<bool> uninstall(String id) async {
    if (id.isEmpty || id.contains('/') || id.contains('..')) return false;
    try {
      final d = Directory('${await _baseDir()}/$id');
      if (await d.exists()) await d.delete(recursive: true);
      SkillManager.instance.reload();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _baseName(String path) {
    final i = path.lastIndexOf('/');
    final j = path.lastIndexOf('\\');
    final k = i > j ? i : j;
    return k >= 0 ? path.substring(k + 1) : path;
  }
}