// WorkspaceStore —— 多工作区管理（二代新增，一代无此功能）。
//
// 【为什么需要】
//   之前全 App 硬编码一个 `.../workspace`，AI 的 read/write/list 都
//   打到同一个目录。用户想分开「Android 项目」「Python 脚本」「临时
//   试验」必须手动 cd，AI 看到的还是混合体。
//
//   多工作区后：每个会话绑定一个工作区 id，Agent 工具（文件类 +
//   terminal cwd）自动落在该工作区根。
//
// 【存储】SharedPreferences：一个 JSON 数组 + 当前 id。
// 【结构】<support>/workspaces/<id>/   （id = 时间戳短码）
//         默认工作区 id='default'，首次启动自动创建。
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

class Workspace {
  const Workspace({
    required this.id,
    required this.name,
    required this.path,
    required this.createdAt,
    this.sessionId,
  });

  final String id;
  final String name;
  final String path;
  final int createdAt;

  /// 绑定的会话 id（2026-12-04 新增）。
  ///   null = 用户手动建的通用工作区（多对话可共享）；
  ///   非 null = 该会话专属（每个对话一个）。
  final String? sessionId;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'path': path,
        'createdAt': createdAt,
        if (sessionId != null) 'sessionId': sessionId,
      };

  static Workspace fromJson(Map<String, dynamic> j) => Workspace(
        id: '${j['id']}',
        name: '${j['name'] ?? j['id']}',
        path: '${j['path']}',
        createdAt: (j['createdAt'] is int) ? j['createdAt'] as int : 0,
        sessionId: j['sessionId']?.toString(),
      );
}

class WorkspaceStore {
  WorkspaceStore._();
  static WorkspaceStore? _inst;
  static WorkspaceStore get instance => _inst ??= WorkspaceStore._();

  static const _prefKey = 'workspaces_v1';
  static const _curKey = 'workspace_current_v1';

  final List<Workspace> _list = [];
  String _currentId = 'default';
  String _baseDir = '';
  bool _loaded = false;

  String get currentId => _currentId;
  Workspace? get current =>
      _list.where((w) => w.id == _currentId).firstOrNull;

  List<Workspace> get all => List.unmodifiable(_list);

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final sp = await SharedPreferences.getInstance();
    final base = await _resolveBase();
    _baseDir = base;

    final raw = sp.getString(_prefKey);
    if (raw != null) {
      try {
        final arr = (jsonDecode(raw) as List).cast<Map>();
        _list
          ..clear()
          ..addAll(arr.map((j) => Workspace.fromJson(j.cast<String, dynamic>())));
      } catch (_) {/* 损坏则重建默认 */}
    }
    // 默认工作区兜底
    if (_list.isEmpty) {
      final def = Workspace(
        id: 'default',
        name: '默认工作区',
        path: '$base/default',
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      _list.add(def);
      await _persist(sp);
    }
    if (!Directory(_list.first.path).existsSync()) {
      await Directory(_list.first.path).create(recursive: true);
    }
    _currentId = sp.getString(_curKey) ?? _list.first.id;
    if (_list.every((w) => w.id != _currentId)) {
      _currentId = _list.first.id;
    }
    // 确保当前工作区目录存在
    final cur = current;
    if (cur != null && !Directory(cur.path).existsSync()) {
      await Directory(cur.path).create(recursive: true);
    }
  }

  Future<String> _resolveBase() async {
    if (_baseDir.isNotEmpty) return _baseDir;
    // 与 main.dart 的 workspace 根保持同一父级
    final sp = await SharedPreferences.getInstance();
    final saved = sp.getString('workspace_base_dir');
    if (saved != null && saved.isNotEmpty) return saved;
    // 兜底：用应用支持目录（main.dart 传进来时会写回）
    return '';
  }

  /// 由 main.dart 在启动时注入真实 base（applicationSupportDirectory）。
  Future<void> initBase(String applicationSupportDir) async {
    _baseDir = '$applicationSupportDir/workspaces';
    final sp = await SharedPreferences.getInstance();
    await sp.setString('workspace_base_dir', _baseDir);
    // 迁移：旧版单工作区目录 → default
    final legacy = '$applicationSupportDir/workspace';
    final def = _list.firstOrNull;
    if (def != null &&
        def.id == 'default' &&
        Directory(legacy).existsSync() &&
        !Directory(def.path).existsSync()) {
      // 直接沿用旧目录内容：把 default.path 指向旧 workspace
      _list[_list.indexOf(def)] = Workspace(
        id: 'default',
        name: def.name,
        path: legacy,
        createdAt: def.createdAt,
      );
      await _persist(sp);
    }
  }

  /// 取**某会话专属**的工作区（不存在就新建，幂等）。
  ///
  /// 【2026-12-04 主人定案】
  ///   每个对话一个独立工作区：对话 A 的项目文件不该出现在对话 B 里。
  ///   目录固定在 App 私有 ext4（<support>/workspaces/<wsId>/），
  ///   与全局共享的 rootfs 分开 —— rootfs 只装一份，工作区各自独立。
  ///
  /// [sessionId] 为空时用 'draft'（全新草稿会话尚未落盘的情形）。
  Future<Workspace> forSession(String sessionId) async {
    await ensureLoaded();
    final sid = sessionId.isEmpty ? 'draft' : sessionId;

    // 已有就直接用
    final hit = _list.where((w) => w.sessionId == sid).firstOrNull;
    if (hit != null) {
      if (!Directory(hit.path).existsSync()) {
        await Directory(hit.path).create(recursive: true);
      }
      return hit;
    }

    // 没有就建一个
    final id = 'ws${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    final w = Workspace(
      id: id,
      name: '对话工作区',
      path: '$_baseDir/$id',
      createdAt: DateTime.now().millisecondsSinceEpoch,
      sessionId: sid,
    );
    await Directory(w.path).create(recursive: true);
    _list.add(w);
    await _persist(await SharedPreferences.getInstance());
    return w;
  }

  /// 删除某会话的工作区（删对话时顺手调，[deleteFiles] 决定是否删盘）。
  Future<void> removeForSession(String sessionId, {bool deleteFiles = false}) async {
    await ensureLoaded();
    final sid = sessionId.isEmpty ? 'draft' : sessionId;
    final hit = _list.where((w) => w.sessionId == sid).firstOrNull;
    if (hit == null) return;
    if (deleteFiles) {
      try {
        await Directory(hit.path).delete(recursive: true);
      } catch (_) {}
    }
    _list.removeWhere((w) => w.sessionId == sid);
    await _persist(await SharedPreferences.getInstance());
  }

  Future<Workspace> create(String name) async {
    await ensureLoaded();
    final id = 'ws${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    final w = Workspace(
      id: id,
      name: name.trim().isEmpty ? '工作区 $id' : name.trim(),
      path: '$_baseDir/$id',
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await Directory(w.path).create(recursive: true);
    _list.add(w);
    await _persist(await SharedPreferences.getInstance());
    return w;
  }

  Future<void> rename(String id, String newName) async {
    await ensureLoaded();
    final i = _list.indexWhere((w) => w.id == id);
    if (i < 0) return;
    final w = _list[i];
    // 【Bug 修复】这里以前重建 Workspace 时**漏了 sessionId**，
    //   导致改名后该工作区与会话解绑（sessionId 变 null），
    //   下次 forSession() 又新建一个，列表里就出现两条一样的。
    _list[i] = Workspace(
      id: w.id,
      name: newName,
      path: w.path,
      createdAt: w.createdAt,
      sessionId: w.sessionId,
    );
    await _persist(await SharedPreferences.getInstance());
  }

  /// 删除工作区（不能删最后一个；删除当前则切到第一个）。
  /// [deleteFiles] = 同时删磁盘目录。
  Future<bool> remove(String id, {bool deleteFiles = false}) async {
    await ensureLoaded();
    if (_list.length <= 1) return false;
    final w = _list.where((x) => x.id == id).firstOrNull;
    if (w == null) return false;
    if (deleteFiles && w.id != 'default') {
      try {
        await Directory(w.path).delete(recursive: true);
      } catch (_) {}
    }
    _list.removeWhere((x) => x.id == id);
    if (_currentId == id) _currentId = _list.first.id;
    await _persist(await SharedPreferences.getInstance());
    return true;
  }

  Future<void> select(String id) async {
    await ensureLoaded();
    if (_list.every((w) => w.id != id)) return;
    _currentId = id;
    final cur = current;
    if (cur != null && !Directory(cur.path).existsSync()) {
      await Directory(cur.path).create(recursive: true);
    }
    await (await SharedPreferences.getInstance()).setString(_curKey, id);
  }

  Future<void> _persist(SharedPreferences sp) async {
    await sp.setString(
        _prefKey, jsonEncode(_list.map((w) => w.toJson()).toList()));
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}