// 「我的应用」存储 —— 宿主内运行的非 APK 应用条目（dex + so + 权限 + 脚本/预览配置）。
// 不安装完整 APK，直接在宿主 APK 的权限范围内运行动态 dex 与 so。
// AI 通过 my_app_manage 工具组装，IDE 与设置页提供可视化管理入口。
// 存 SharedPreferences JSON，跨会话/重启保留。
library;

import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class MyAppEntry {
  const MyAppEntry({
    required this.id,
    required this.name,
    this.description = '',
    this.dexPath = '',
    this.entryClass = 'GameMain',
    this.soPaths = const [],
    this.permissions = const [],
    this.buildProfileId = '',
    this.previewConfig = '',
    this.workspaceDir = '',
  });

  final String id;
  final String name;
  final String description;
  /// 动态 dex 绝对路径（可留空，由编译方案脚本产出）
  final String dexPath;
  /// 反射入口类名（createView(Activity) 所在类）
  final String entryClass;
  /// 随宿主权限加载的 .so 绝对路径列表（System.load）
  final List<String> soPaths;
  /// 宿主 APK 已声明的权限名列表（仅勾选宿主已拥有的，不越权）
  final List<String> permissions;
  /// 关联的编译方案 ID（BuildProfileStore）
  final String buildProfileId;
  /// 预览配置（如 web/xml/dex/external 的自定义参数）
  final String previewConfig;
  final String workspaceDir;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'dexPath': dexPath,
        'entryClass': entryClass,
        'soPaths': soPaths,
        'permissions': permissions,
        'buildProfileId': buildProfileId,
        'previewConfig': previewConfig,
        'workspaceDir': workspaceDir,
      };

  static MyAppEntry fromJson(Map m) => MyAppEntry(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        description: '${m['description'] ?? ''}',
        dexPath: '${m['dexPath'] ?? ''}',
        entryClass: '${m['entryClass'] ?? 'GameMain'}',
        soPaths: (m['soPaths'] as List?)?.map((e) => '$e').toList() ?? const [],
        permissions: (m['permissions'] as List?)?.map((e) => '$e').toList() ?? const [],
        buildProfileId: '${m['buildProfileId'] ?? ''}',
        previewConfig: '${m['previewConfig'] ?? ''}',
        workspaceDir: '${m['workspaceDir'] ?? ''}',
      );
}

class MyAppStore {
  MyAppStore._();
  static final MyAppStore instance = MyAppStore._();

  static const _kApps = 'my_apps_v1';
  static const _kActive = 'my_app_active_v1';

  /// 宿主 APK 已声明的权限（用于 UI 勾选与 AI 校验，防止声明宿主没有的权限）。
  static const hostPermissions = <String>[
    'android.permission.INTERNET',
    'android.permission.CAMERA',
    'android.permission.ACCESS_FINE_LOCATION',
    'android.permission.ACCESS_COARSE_LOCATION',
    'android.permission.POST_NOTIFICATIONS',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.QUERY_ALL_PACKAGES',
    'android.permission.REQUEST_INSTALL_PACKAGES',
    'android.permission.REQUEST_DELETE_PACKAGES',
    'android.permission.PACKAGE_USAGE_STATS',
    'android.permission.WRITE_SETTINGS',
    'android.permission.MANAGE_EXTERNAL_STORAGE',
    'android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
  ];

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  Future<List<MyAppEntry>> load() async {
    final raw = (await _prefs).getString(_kApps);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is! List) return const [];
      return d.whereType<Map>()
          .map((e) => MyAppEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<MyAppEntry> list) async {
    await (await _prefs).setString(_kApps, jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  Future<String?> activeId() async => (await _prefs).getString(_kActive);

  Future<MyAppEntry?> active() async {
    final id = await activeId();
    if (id == null || id.isEmpty) return null;
    for (final a in await load()) {
      if (a.id == id) return a;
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

  Future<MyAppEntry> upsert(MyAppEntry app) async {
    final list = (await load()).where((e) => e.id != app.id).toList();
    list.add(app);
    await _save(list);
    return app;
  }

  Future<void> remove(String id) async {
    await _save((await load()).where((e) => e.id != id).toList());
    if (await activeId() == id) await setActive(null);
  }

  String newId() => 'myapp-${DateTime.now().microsecondsSinceEpoch}';
}