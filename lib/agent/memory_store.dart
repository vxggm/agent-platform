// 记忆系统 —— 二代 Operit 记忆工具的 Dart 实现（本地文件存储）。
//
// 【二代真源】Operit2 core plugin 工具集：
//   create_memory / get_memory_by_title / query_memory / update_memory /
//   delete_memory / move_memory / link_memories / query_memory_links /
//   update_user_preferences / update_memory_link / delete_memory_link
//   二代记忆存在 Rust core 的 persistence collection（memories），我们没那套，
//   用「一个记忆一个 JSON 文件 + index.json」落盘，语义一致全平台通吃。
//
// 【记忆结构】
//   {
//     "id": "mem_xxx",
//     "title": "用户偏好",
//     "content": "用户喜欢深色主题...",
//     "tags": ["偏好"],
//     "links": [{"target":"mem_yyy","type":"related","weight":1.0}],
//     "created_at": ..., "updated_at": ...
//   }
//
// 【AI 工具】ToolRegistry 里暴露 create_memory / query_memory /
//   get_memory_by_title / update_memory / delete_memory / link_memories，
//   记忆内容会作为补充消息注入对话（和 workspace-context 同机制，不冲 prompt cache）。
import 'dart:convert';
import 'dart:io';

class Memory {
  Memory({
    required this.id,
    required this.title,
    required this.content,
    this.tags = const [],
    this.links = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  String title;
  String content;
  List<String> tags;
  List<Map<String, dynamic>> links;
  final String createdAt;
  String updatedAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'content': content,
        'tags': tags,
        'links': links,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  static Memory fromJson(Map<String, dynamic> m) => Memory(
        id: (m['id'] as String?) ?? '',
        title: (m['title'] as String?) ?? '',
        content: (m['content'] as String?) ?? '',
        tags: (m['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
        links: (m['links'] as List?)
                ?.whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList() ??
            const [],
        createdAt: (m['created_at'] as String?) ?? '',
        updatedAt: (m['updated_at'] as String?) ?? '',
      );
}

class MemoryStore {
  MemoryStore._();
  static final MemoryStore instance = MemoryStore._();

  String? _dir;
  final List<Memory> _memories = [];

  List<Memory> get memories => List.unmodifiable(_memories);

  Future<String> _ensureDir() async {
    if (_dir != null) return _dir!;
    final base = Directory.systemTemp.parent.path; // 兜底，正常由 init 注入
    _dir = '$base${Platform.pathSeparator}agentpad_memories';
    await Directory(_dir!).create(recursive: true);
    await load();
    return _dir!;
  }

  /// 由 main 注入 app support 目录。
  Future<void> init(String supportDir) async {
    _dir = '$supportDir${Platform.pathSeparator}memories';
    await Directory(_dir!).create(recursive: true);
    await load();
  }

  String get _indexFile => '$_dir/index.json';

  Future<void> load() async {
    _memories.clear();
    try {
      final f = File(_indexFile);
      if (!await f.exists()) return;
      final raw = jsonDecode(await f.readAsString());
      if (raw is List) {
        _memories.addAll(raw
            .whereType<Map>()
            .map((m) => Memory.fromJson(Map<String, dynamic>.from(m))));
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    final dir = await _ensureDir();
    final f = File('$dir${Platform.pathSeparator}index.json');
    await f.writeAsString(
      jsonEncode(_memories.map((m) => m.toJson()).toList()),
      flush: true,
    );
  }

  Memory? byTitle(String title) {
    for (final m in _memories) {
      if (m.title.toLowerCase() == title.toLowerCase()) return m;
    }
    return null;
  }

  Memory? byId(String id) {
    for (final m in _memories) {
      if (m.id == id) return m;
    }
    return null;
  }

  /// 创建/更新（按 title upsert，二代 create_memory 语义）。
  Future<Memory> upsert({
    required String title,
    required String content,
    List<String> tags = const [],
  }) async {
    await _ensureDir();
    final now = DateTime.now().toIso8601String();
    final existing = byTitle(title);
    if (existing != null) {
      existing.content = content;
      existing.tags = tags;
      existing.updatedAt = now;
      await _save();
      return existing;
    }
    final m = Memory(
      id: 'mem_${DateTime.now().millisecondsSinceEpoch}_${_memories.length}',
      title: title,
      content: content,
      tags: tags,
      createdAt: now,
      updatedAt: now,
    );
    _memories.add(m);
    await _save();
    return m;
  }

  Future<bool> delete(String titleOrId) async {
    await _ensureDir();
    final before = _memories.length;
    _memories.removeWhere(
        (m) => m.title == titleOrId || m.id == titleOrId);
    if (_memories.length != before) {
      // 清掉指向被删记忆的链接
      for (final m in _memories) {
        m.links.removeWhere((l) => l['target'] == titleOrId);
      }
      await _save();
      return true;
    }
    return false;
  }

  /// 建立关联（二代 link_memories）。
  Future<String> link(String source, String target,
      {String type = 'related', double weight = 1.0}) async {
    await _ensureDir();
    final a = byTitle(source) ?? byId(source);
    final b = byTitle(target) ?? byId(target);
    if (a == null || b == null) return '错误：记忆 $source 或 $target 不存在';
    a.links.removeWhere((l) => l['target'] == b.id);
    a.links.add({'target': b.id, 'title': b.title, 'type': type, 'weight': weight});
    a.updatedAt = DateTime.now().toIso8601String();
    await _save();
    return '已将「${a.title}」关联到「${b.title}」';
  }

  /// 全文查询（标题/内容/标签命中）。
  List<Memory> search(String q) {
    final ql = q.toLowerCase().trim();
    if (ql.isEmpty) return List.unmodifiable(_memories);
    return _memories
        .where((m) =>
            m.title.toLowerCase().contains(ql) ||
            m.content.toLowerCase().contains(ql) ||
            m.tags.any((t) => t.toLowerCase().contains(ql)))
        .toList();
  }

  /// 拼成注入对话的补充消息（不进 systemPrompt，保 prompt cache）。
  String contextBlock() {
    if (_memories.isEmpty) return '';
    final buf = StringBuffer('[Memory — long-term facts about the user, supplementary info]\n');
    for (final m in _memories) {
      buf.writeln('· ${m.title}: ${m.content}');
    }
    return buf.toString();
  }
}