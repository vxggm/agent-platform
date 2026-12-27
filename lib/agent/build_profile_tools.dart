// AI 编译方案工具 —— 照角色卡/记忆形态，让 AI 管理可复用的编译脚本配方。
// 与 BuildProfileStore 共享同一份数据，UI 管理页与 AI 工具双向同步。
library;

import 'dart:convert';

import '../data/build_profile_store.dart';
import 'tool_types.dart';

class BuildProfileToolSpecs {
  static const specs = <ToolSpec>[
    ToolSpec(
      'build_profile_manage',
      '管理 IDE 编译方案（可复用的 .ide-build.sh 脚本配方）。action=list|get|upsert|remove|activate|deactivate。'
          '激活后 IDE「完整预览」/「打包 APK」直接按该方案的脚本编译，选中即生效。'
          '脚本可用绝对路径指定任意工具与调用方式，须打印 IDE_DEX_OK: 或 IDE_APK_OK:。',
      '{"type":"object","properties":{"action":{"type":"string","enum":["list","get","upsert","remove","activate","deactivate"]},'
          '"id":{"type":"string"},"name":{"type":"string"},"description":{"type":"string"},"script":{"type":"string"}},'
          '"required":["action"]}',
    ),
  ];
}

class BuildProfileToolHandler {
  final _store = BuildProfileStore.instance;

  String _s(Map<String, dynamic> a, String k) => (a[k] == null ? '' : '${a[k]}').trim();

  Future<String> run(Map<String, dynamic> a) async {
    final action = _s(a, 'action');
    try {
      switch (action) {
        case 'list':
          final list = await _store.load();
          final active = await _store.activeId();
          return jsonEncode({
            'ok': true,
            'active_id': active,
            'profiles': list.map((p) => {
                  'id': p.id,
                  'name': p.name,
                  'description': p.description,
                  'builtin': p.builtin,
                  'script_chars': p.script.length,
                }).toList(),
          });
        case 'get':
          final id = _s(a, 'id');
          for (final p in await _store.load()) {
            if (p.id == id || p.name == id) {
              return jsonEncode({'ok': true, 'profile': p.toJson()});
            }
          }
          return jsonEncode({'ok': false, 'error': '找不到编译方案：$id'});
        case 'upsert':
          final name = _s(a, 'name');
          final script = '${a['script'] ?? ''}';
          if (name.isEmpty) return jsonEncode({'ok': false, 'error': 'name 不能为空'});
          if (script.trim().isEmpty) return jsonEncode({'ok': false, 'error': 'script 不能为空'});
          final p = await _store.upsert(BuildProfile(
            id: _s(a, 'id').isEmpty ? _store.newId() : _s(a, 'id'),
            name: name,
            description: _s(a, 'description'),
            script: script,
          ));
          return jsonEncode({'ok': true, 'profile': p.toJson()});
        case 'remove':
          final id = _s(a, 'id');
          if (id.isEmpty) return jsonEncode({'ok': false, 'error': 'id 不能为空'});
          await _store.remove(id);
          return jsonEncode({'ok': true, 'removed': id});
        case 'activate':
          final id = _s(a, 'id');
          if (id.isEmpty) return jsonEncode({'ok': false, 'error': 'id 不能为空'});
          final exists = (await _store.load()).any((p) => p.id == id || p.name == id);
          if (!exists) return jsonEncode({'ok': false, 'error': '找不到编译方案：$id'});
          final realId = (await _store.load()).firstWhere((p) => p.id == id || p.name == id).id;
          await _store.setActive(realId);
          return jsonEncode({'ok': true, 'active_id': realId});
        case 'deactivate':
          await _store.setActive(null);
          return jsonEncode({'ok': true, 'active_id': null});
        default:
          return jsonEncode({'ok': false, 'error': '不支持的 action=$action'});
      }
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    }
  }
}