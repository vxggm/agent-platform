// 编译方案存储 —— 照角色卡/记忆的「可管理 + 可激活」形态。
// 一个方案 = 名称 + 说明 + 一段 .ide-build.sh 脚本正文。
// 激活后 IDE 的「完整预览」/「打包 APK」直接跑激活方案的脚本；
// 未激活时回退工作区 .ide-build.sh / .ide/build.sh / 共享模板 / 内置链。
// 存 SharedPreferences JSON，跨会话/重启保留，纯 Dart 六端通吃。
library;

import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

class BuildProfile {
  const BuildProfile({
    required this.id,
    required this.name,
    this.description = '',
    this.script = '',
    this.builtin = false,
  });

  final String id;
  final String name;
  final String description;
  final String script;
  final bool builtin;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'script': script,
        'builtin': builtin,
      };

  static BuildProfile fromJson(Map m) => BuildProfile(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        description: '${m['description'] ?? ''}',
        script: '${m['script'] ?? ''}',
        builtin: m['builtin'] == true,
      );
}

class BuildProfileStore {
  BuildProfileStore._();
  static final BuildProfileStore instance = BuildProfileStore._();

  static const _kProfiles = 'build_profiles_v1';
  static const _kActive = 'build_profile_active_v1';
  static const _kDefaultId = 'default-java-dex-apk';

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 默认方案 = 共享工具链 build.sh 模板（随 App 资产内置）。
  Future<BuildProfile> defaultProfile() async {
    String script = '';
    try {
      script = await rootBundle.loadString('assets/toolchain/build.sh');
    } catch (_) {}
    return BuildProfile(
      id: _kDefaultId,
      name: '默认 Java / dex / APK',
      description: 'ecj → d8 → aapt2 → apksigner，内置兜底编译链',
      script: script,
      builtin: true,
    );
  }

  Future<List<BuildProfile>> load() async {
    final raw = (await _prefs).getString(_kProfiles);
    final list = <BuildProfile>[await defaultProfile()];
    if (raw != null && raw.isNotEmpty) {
      try {
        final d = jsonDecode(raw);
        if (d is List) {
          for (final e in d.whereType<Map>()) {
            final p = BuildProfile.fromJson(Map<String, dynamic>.from(e));
            if (p.id != _kDefaultId && p.name.isNotEmpty) list.add(p);
          }
        }
      } catch (_) {}
    }
    return list;
  }

  Future<void> _save(List<BuildProfile> profiles) async {
    final user = profiles.where((p) => !p.builtin).map((p) => p.toJson()).toList();
    await (await _prefs).setString(_kProfiles, jsonEncode(user));
  }

  Future<String?> activeId() async => (await _prefs).getString(_kActive);

  Future<BuildProfile?> active() async {
    final id = await activeId();
    if (id == null || id.isEmpty) return null;
    for (final p in await load()) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<void> setActive(String? id) async {
    final sp = await _prefs;
    if (id == null || id.isEmpty) {
      await sp.remove(_kActive);
    } else {
      await sp.setString(_kActive, id);
    }
  }

  Future<BuildProfile> upsert(BuildProfile profile) async {
    if (profile.builtin) return profile;
    final list = (await load()).where((p) => p.id != profile.id).toList();
    list.add(profile);
    await _save(list);
    return profile;
  }

  Future<void> remove(String id) async {
    if (id == _kDefaultId) return;
    await _save((await load()).where((p) => p.id != id).toList());
    if (await activeId() == id) await setActive(null);
  }

  String newId() => 'profile-${DateTime.now().microsecondsSinceEpoch}';
}