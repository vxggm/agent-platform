// AI 我的应用工具 —— 让 AI 把任意 dex / so 组装成宿主内可运行的应用。
// 与 MyAppStore / BuildProfileStore / MyAppSandbox 共享同一份数据。
library;

import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/services.dart' show MethodChannel;

import '../data/my_app_store.dart';
import 'my_app_sandbox.dart';
import 'tool_types.dart';

class MyAppToolSpecs {
  static const specs = <ToolSpec>[
    ToolSpec(
      'my_app_manage',
      '管理「我的应用」（宿主内运行的非 APK 应用：dex + so + 宿主权限 + 编译方案 + 预览配置）。'
          'action=list|get|upsert|remove|activate|deactivate|launch|data_dir。'
          'upsert 时 permissions 只能选宿主已声明的权限；launch 会调宿主 IdePreviewActivity 运行 dex（并加载关联 so）。',
      '{"type":"object","properties":{"action":{"type":"string","enum":["list","get","upsert","remove","activate","deactivate","launch","data_dir"]},'
          '"id":{"type":"string"},"name":{"type":"string"},"description":{"type":"string"},'
          '"dexPath":{"type":"string"},"entryClass":{"type":"string"},"soPaths":{"type":"array","items":{"type":"string"}},'
          '"permissions":{"type":"array","items":{"type":"string"}},"buildProfileId":{"type":"string"},'
          '"previewConfig":{"type":"string"}},"required":["action"]}',
    ),
  ];
}

class MyAppToolHandler {
  final _store = MyAppStore.instance;

  String _s(Map<String, dynamic> a, String k) => (a[k] == null ? '' : '${a[k]}').trim();

  Future<String> run(Map<String, dynamic> a) async {
    final action = _s(a, 'action');
    try {
      switch (action) {
        case 'list':
          final list = await _store.load();
          return jsonEncode({
            'ok': true,
            'active_id': await _store.activeId(),
            'host_permissions': MyAppStore.hostPermissions,
            'apps': list.map((e) => e.toJson()).toList(),
          });
        case 'get':
          final id = _s(a, 'id');
          for (final app in await _store.load()) {
            if (app.id == id || app.name == id) {
              return jsonEncode({'ok': true, 'app': app.toJson()});
            }
          }
          return jsonEncode({'ok': false, 'error': '找不到应用：$id'});
        case 'upsert':
          final name = _s(a, 'name');
          if (name.isEmpty) return jsonEncode({'ok': false, 'error': 'name 不能为空'});
          final rawPerms = (a['permissions'] as List?)?.map((e) => '$e').toList() ?? <String>[];
          final invalid = rawPerms.where((p) => !MyAppStore.hostPermissions.contains(p)).toList();
          if (invalid.isNotEmpty) {
            return jsonEncode({'ok': false, 'error': '宿主未声明的权限：$invalid；可用权限见 host_permissions'});
          }
          final app = await _store.upsert(MyAppEntry(
            id: _s(a, 'id').isEmpty ? _store.newId() : _s(a, 'id'),
            name: name,
            description: _s(a, 'description'),
            dexPath: _s(a, 'dexPath'),
            entryClass: _s(a, 'entryClass').isEmpty ? 'GameMain' : _s(a, 'entryClass'),
            soPaths: (a['soPaths'] as List?)?.map((e) => '$e').toList() ?? const [],
            permissions: rawPerms,
            buildProfileId: _s(a, 'buildProfileId'),
            previewConfig: _s(a, 'previewConfig'),
          ));
          return jsonEncode({'ok': true, 'app': app.toJson()});
        case 'remove':
          final id = _s(a, 'id');
          if (id.isEmpty) return jsonEncode({'ok': false, 'error': 'id 不能为空'});
          await _store.remove(id);
          return jsonEncode({'ok': true, 'removed': id});
        case 'activate':
          final id = _s(a, 'id');
          if (id.isEmpty) return jsonEncode({'ok': false, 'error': 'id 不能为空'});
          await _store.setActive(id);
          return jsonEncode({'ok': true, 'active_id': id});
        case 'deactivate':
          await _store.setActive(null);
          return jsonEncode({'ok': true, 'active_id': null});
        case 'data_dir':
          final id = _s(a, 'id');
          if (id.isEmpty) return jsonEncode({'ok': false, 'error': 'id 不能为空'});
          final dir = await prepareDataDir(id);
          return jsonEncode({'ok': dir != null, 'data_dir': dir});
        case 'launch':
          final id = _s(a, 'id');
          MyAppEntry? app;
          for (final e in await _store.load()) {
            if (e.id == id || e.name == id) { app = e; break; }
          }
          if (app == null) return jsonEncode({'ok': false, 'error': '找不到应用：$id'});
          return jsonEncode(await _launch(app));
        default:
          return jsonEncode({'ok': false, 'error': '不支持的 action=$action'});
      }
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    }
  }

  Future<String?> prepareDataDir(String appId) async {
    if (!Platform.isAndroid) return null;
    // hostFilesDir 通过 MethodChannel 从宿主取（避免路径猜测）
    try {
      const ch = MethodChannel('workspace2/open_file');
      final hostDir = await ch.invokeMethod<String>('hostFilesDir');
      if (hostDir == null || hostDir.isEmpty) return null;
      return MyAppSandbox.instance.prepareDirs(hostDir, appId);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _launch(MyAppEntry app) async {
    if (!Platform.isAndroid) {
      return {'ok': false, 'error': '我的应用仅 Android 支持'};
    }
    final dataDir = await prepareDataDir(app.id);
    try {
      const ch = MethodChannel('workspace2/open_file');
      final msg = await ch.invokeMethod<String>('launchDexPreview', {
        'dexPath': app.dexPath,
        'entryClass': app.entryClass,
        'label': app.name,
        'soPaths': app.soPaths,
        'appDataDir': dataDir ?? '',
      });
      return {'ok': true, 'message': msg, 'data_dir': dataDir};
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }
}