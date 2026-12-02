// 会话与消息的本地持久化。
//
// 【为什么必须做这件事】
//   主人反馈「你甚至对话数据都无法持久化」—— 这是硬伤：
//   当前 ChatController 的 _messages 是个内存 List，进程一退就
//   全没了，杀后台再回来对话就空。任何聊天 App 都不能这样。
//
// 【存哪 / 什么格式】
//   path_provider 拿应用私有目录（Android 是 /data/data/<pkg>/files，
//   iOS 是 NSDocumentDirectory，桌面是 XDG 数据目录，Web 走 IndexedDB
//   的 shim），在其下建 sessions/：
//       sessions/index.json        会话索引（列表页/侧栏直接读它）
//       sessions/<id>.json         单个会话的全部消息
//
//   为什么拆成「索引 + 每会话一文件」：
//   · 索引只存 id/标题/时间/条数，几十字节，列表页冷启动只读它 —— 快
//   · 消息体单独文件，某个会话很长（几万字）也不会拖慢列表
//   · 删会话 = 删一个文件，不用重写整份数据库
//   · 原生 Kotlin 侧 SessionPersistence 也是这个思路（分片 + 单写线程）
//
// 【原子写】
//   先写 xxx.json.tmp 再 rename。rename 在同一文件系统内是原子的，
//   这样进程在写一半被杀也不会留下半个 JSON 把下次启动搞崩。
//
// 【写入节流】
//   流式时每 16ms 就会有一条消息变化，不能每次都落盘。
//   ChatController 侧用 500ms 防抖 + 结束时立即 flush（见 persist）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../ai/models.dart';

/// 会话索引条目（侧栏/列表页只需要这个）。
class SessionMeta {
  const SessionMeta({
    required this.id,
    required this.title,
    required this.updatedAt,
    this.messageCount = 0,
    this.preview = '',
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final int messageCount;

  /// 最后一条消息的纯文本截断，侧栏副标题用。
  final String preview;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
        'messageCount': messageCount,
        'preview': preview,
      };

  static SessionMeta fromJson(Map<String, dynamic> m) => SessionMeta(
        id: (m['id'] as String?) ?? '',
        title: (m['title'] as String?) ?? '新对话',
        updatedAt:
            DateTime.tryParse((m['updatedAt'] as String?) ?? '') ??
                DateTime.now(),
        messageCount: m['messageCount'] is int ? m['messageCount'] as int : 0,
        preview: (m['preview'] as String?) ?? '',
      );

  SessionMeta copyWith({
    String? title,
    DateTime? updatedAt,
    int? messageCount,
    String? preview,
  }) =>
      SessionMeta(
        id: id,
        title: title ?? this.title,
        updatedAt: updatedAt ?? this.updatedAt,
        messageCount: messageCount ?? this.messageCount,
        preview: preview ?? this.preview,
      );
}

/// 一条被持久化的消息（不依赖 ui 层的 ChatMessage，避免 data → ui 反向依赖）。
class StoredMessage {
  const StoredMessage({
    required this.id,
    required this.message,
    this.errorText,
  });

  final String id;
  final UIMessage message;
  final String? errorText;

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': message.role.value,
        'errorText': errorText,
        'createdAt': message.createdAt?.toIso8601String(),
        'model': message.model,
        'parts': message.parts.map(_partToJson).toList(),
      };

  static StoredMessage fromJson(Map<String, dynamic> m) {
    final parts = <UIMessagePart>[];
    final raw = m['parts'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          final p = _partFromJson(Map<String, dynamic>.from(e));
          if (p != null) parts.add(p);
        }
      }
    }
    return StoredMessage(
      id: (m['id'] as String?) ?? '',
      message: UIMessage(
        role: MessageRole.fromValue(m['role'] as String?),
        parts: parts,
        model: m['model'] as String?,
        createdAt: DateTime.tryParse((m['createdAt'] as String?) ?? ''),
      ),
      errorText: m['errorText'] as String?,
    );
  }

  // ---------- 部件序列化 ----------
  //  用短键（t/r/k/i/d）省体积：一条长对话里部件数量很多。

  static Map<String, dynamic> _partToJson(UIMessagePart p) {
    if (p is TextPart) return {'t': p.text};
    if (p is ReasoningPart) {
      return {
        'r': p.reasoning,
        'rt': p.reasoningType,
        if (p.createdAt != null) 'ca': p.createdAt!.toIso8601String(),
        if (p.finishedAt != null) 'fa': p.finishedAt!.toIso8601String(),
      };
    }
    if (p is ImagePart) return {'i': p.url};
    if (p is DocumentPart) {
      return {'d': p.url, 'n': p.fileName, 'm': p.mime};
    }
    if (p is ToolPart) {
      return {
        'k': p.toolName,
        'cid': p.toolCallId,
        'in': p.input,
        'ap': p.approvalState.value,
        'out': p.output.map(_partToJson).toList(),
      };
    }
    return {'t': ''};
  }

  static UIMessagePart? _partFromJson(Map<String, dynamic> m) {
    if (m.containsKey('t')) return TextPart((m['t'] as String?) ?? '');
    if (m.containsKey('r')) {
      return ReasoningPart(
        (m['r'] as String?) ?? '',
        reasoningType: (m['rt'] as String?) ?? 'reasoning_text',
        createdAt: DateTime.tryParse((m['ca'] as String?) ?? ''),
        finishedAt: DateTime.tryParse((m['fa'] as String?) ?? ''),
      );
    }
    if (m.containsKey('i')) return ImagePart((m['i'] as String?) ?? '');
    if (m.containsKey('d')) {
      return DocumentPart(
        url: (m['d'] as String?) ?? '',
        fileName: (m['n'] as String?) ?? '',
        mime: (m['m'] as String?) ?? 'text/*',
      );
    }
    if (m.containsKey('k')) {
      final outs = <UIMessagePart>[];
      final raw = m['out'];
      if (raw is List) {
        for (final e in raw) {
          if (e is Map) {
            final p = _partFromJson(Map<String, dynamic>.from(e));
            if (p != null) outs.add(p);
          }
        }
      }
      return ToolPart(
        toolCallId: (m['cid'] as String?) ?? '',
        toolName: (m['k'] as String?) ?? '',
        input: (m['in'] as String?) ?? '',
        output: outs,
        approvalState: ToolApprovalState.values.firstWhere(
          (s) => s.value == (m['ap'] as String?),
          orElse: () => ToolApprovalState.auto,
        ),
      );
    }
    return null;
  }
}

/// 会话存储。全部静态方法，调用方不持有实例。
class SessionStore {
  static Directory? _dirOverride;

  /// 测试注入用（不传则走 path_provider）。
  static void useDirectory(Directory dir) => _dirOverride = dir;

  static Future<Directory> _dir() async {
    if (_dirOverride != null) return _dirOverride!;
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/sessions');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<File> _indexFile() async =>
      File('${(await _dir()).path}/index.json');

  static Future<File> _sessionFile(String id) async =>
      File('${(await _dir()).path}/$id.json');

  /// 原子写：先写 .tmp 再 rename。
  static Future<void> _atomicWrite(File f, String content) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(f.path);
  }

  // ---------------- 索引 ----------------

  /// 读会话索引。按 updatedAt 倒序（最近的在前）。
  static Future<List<SessionMeta>> list() async {
    try {
      final f = await _indexFile();
      if (!await f.exists()) return const [];
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <SessionMeta>[];
      for (final e in decoded) {
        if (e is Map) out.add(SessionMeta.fromJson(Map<String, dynamic>.from(e)));
      }
      out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return out;
    } catch (_) {
      // 索引坏了就当空，绝不让启动失败
      return const [];
    }
  }

  /// 写回整份索引。
  static Future<void> saveIndex(List<SessionMeta> metas) async {
    final f = await _indexFile();
    final sorted = [...metas]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    await _atomicWrite(
      f,
      jsonEncode(sorted.map((m) => m.toJson()).toList()),
    );
  }

  /// 插入或更新一条索引条目。
  /// 只改会话标题（侧栏重命名）。
  ///
  /// 【为什么不直接用 upsertMeta】
  ///   upsertMeta 要求传完整 SessionMeta（含 messageCount/preview/updatedAt），
  ///   调用方未必拿得到全部字段，传错会把统计和预览覆盖成空。
  ///   这里读现有 meta，只替换 title 再写回。
  static Future<void> renameSession(String id, String title) async {
    final all = await list();
    final i = all.indexWhere((m) => m.id == id);
    if (i < 0) return;
    final old = all[i];
    await upsertMeta(SessionMeta(
      id: old.id,
      title: title,
      updatedAt: old.updatedAt,
      messageCount: old.messageCount,
      preview: old.preview,
    ));
  }

  static Future<List<SessionMeta>> upsertMeta(SessionMeta meta) async {
    final metas = [...await list()];
    final i = metas.indexWhere((m) => m.id == meta.id);
    if (i >= 0) {
      metas[i] = meta;
    } else {
      metas.add(meta);
    }
    await saveIndex(metas);
    return metas..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  static Future<List<SessionMeta>> removeMeta(String id) async {
    final metas = [...await list()]..removeWhere((m) => m.id == id);
    await saveIndex(metas);
    try {
      final f = await _sessionFile(id);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    return metas;
  }

  // ---------------- 单会话消息 ----------------

  static Future<List<StoredMessage>> loadMessages(String id) async {
    try {
      final f = await _sessionFile(id);
      if (!await f.exists()) return const [];
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final list = decoded['messages'];
      if (list is! List) return const [];
      final out = <StoredMessage>[];
      for (final e in list) {
        if (e is Map) {
          out.add(StoredMessage.fromJson(Map<String, dynamic>.from(e)));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveMessages(
    String id,
    List<StoredMessage> messages,
  ) async {
    final f = await _sessionFile(id);
    await _atomicWrite(
      f,
      jsonEncode({
        'id': id,
        'savedAt': DateTime.now().toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
      }),
    );
  }

  // ---------------- 消息分支（v2，持久化） ----------------
  //
  // 【为什么单独一个文件而不是塞进会话文件】
  //   分支是「历史回复的备胎」，体量可能比主消息还大（每次重新生成
  //   都会攒一条）。塞进 <id>.json 会让主文件越滚越大，列表/恢复
  //   都要跟着吃体积。拆成 <id>.branches.json，主会话不受影响。
  //
  // 【存什么】
  //   branches:  用户消息 id → 该位置的历史回复版本列表
  //   replyMap:  当前显示的回复 id → 用户消息 id（UI 查分支数的映射）
  //   active:    用户消息 id → 当前显示在第几个分支（恢复后 UI 状态一致）

  static Future<File> _branchesFile(String id) async =>
      File('${(await _dir()).path}/$id.branches.json');

  static Future<void> saveBranches(
    String id,
    Map<String, List<StoredMessage>> branches,
    Map<String, String> replyMap,
    Map<String, int> active,
  ) async {
    final f = await _branchesFile(id);
    if (branches.isEmpty) {
      // 没有分支就删文件，不给磁盘留垃圾
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
      return;
    }
    await _atomicWrite(
      f,
      jsonEncode({
        'branches': {
          for (final e in branches.entries)
            e.key: e.value.map((m) => m.toJson()).toList(),
        },
        'replyMap': replyMap,
        'active': active,
      }),
    );
  }

  /// 读分支。文件不存在 / 坏了都返回空 —— 分支丢了不影响主对话。
  static Future<StoredBranches> loadBranches(String id) async {
    try {
      final f = await _branchesFile(id);
      if (!await f.exists()) return StoredBranches.empty;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return StoredBranches.empty;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return StoredBranches.empty;

      final branches = <String, List<StoredMessage>>{};
      final rawB = decoded['branches'];
      if (rawB is Map) {
        for (final e in rawB.entries) {
          final list = <StoredMessage>[];
          if (e.value is List) {
            for (final m in (e.value as List)) {
              if (m is Map) {
                list.add(StoredMessage.fromJson(
                    Map<String, dynamic>.from(m)));
              }
            }
          }
          if (list.isNotEmpty) branches[e.key as String] = list;
        }
      }

      final replyMap = <String, String>{};
      final rawR = decoded['replyMap'];
      if (rawR is Map) {
        for (final e in rawR.entries) {
          replyMap['${e.key}'] = '${e.value}';
        }
      }

      final active = <String, int>{};
      final rawA = decoded['active'];
      if (rawA is Map) {
        for (final e in rawA.entries) {
          final v = e.value;
          if (v is int) active['${e.key}'] = v;
        }
      }

      return StoredBranches(
        branches: branches,
        replyMap: replyMap,
        active: active,
      );
    } catch (_) {
      return StoredBranches.empty;
    }
  }
}

/// loadBranches 的返回体。
class StoredBranches {
  const StoredBranches({
    required this.branches,
    required this.replyMap,
    required this.active,
  });

  final Map<String, List<StoredMessage>> branches;
  final Map<String, String> replyMap;
  final Map<String, int> active;

  static const StoredBranches empty =
      StoredBranches(branches: {}, replyMap: {}, active: {});
}

/// 临时占位标题：从第一条用户消息里取前 N 个字符。
///
/// 【它只是占位，不是最终标题】
///   一代的做法是：先截断第一句当占位（立刻有东西看），
///   等 AI 首轮回复收尾后，由 TitleGenerator 请求模型生成真正的标题覆盖。
///   两者不可混为一谈：截第一句会出现十条会话都叫「你帮我把这个 bug 修一下」。
String placeholderTitle(String text) {
  // 临时占位标题：截断第一句。真正标题由 TitleGenerator 用 AI 生成后覆盖。
  // 保留占位是因为：侧栏立刻要有东西看，不能一直挂「新对话」等 AI 返回。

  final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return '新对话';
  // 去掉常见的引导词，让标题更像主题而不是整句
  final cleaned = t
      .replaceFirst(RegExp(r'^(请|帮我|帮忙|麻烦|能不能|可不可以)'), '')
      .trim();
  final base = cleaned.isEmpty ? t : cleaned;
  return base.length <= 18 ? base : '${base.substring(0, 18)}…';
}
