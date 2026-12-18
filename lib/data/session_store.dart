// 会话与消息的本地持久化 —— **格式完全对齐一代 ChatStore**。
//
// ════════════════════════════════════════════════════════════════
// 【2026-12-04 重写：为什么必须换格式】
// ════════════════════════════════════════════════════════════════
//   主人指出：「UI 能渲染成那样子」+「数据库要和一代完全一样，
//   后面一代数据导出要能导入到二代」。
//
//   旧的短键格式（{'t':...} / {'r':...} / {'k':...}）有三个硬伤：
//
//   ① **靠「哪个键存在」判别类型，没有 type 字段**
//        if (m.containsKey('t')) return TextPart(...);
//      {'t': ''} 也会命中 → 空文本与未知类型不可区分，
//      脏数据静默变成空 TextPart，UI 就渲染出空白块。
//
//   ② **工具输出嵌套 parts，却没有层级标记**
//        'out': p.output.map(_partToJson).toList()
//      嵌套层与顶层共用同一套判别规则，一旦写坏就再也恢复不了。
//      一代是 toolResult **字符串**，根本不嵌套。
//
//   ③ **正文/思考没有独立字段**
//      一代 Message 有 content（正文）和 thinking（思考）两个顶层字段，
//      是「消息级」的语义。二代全塞进 parts，渲染时要重新扫描拼装，
//      顺序一乱就全乱 —— 这正是「工具全堆上面、思考全挤下面」的根源。
//
// ════════════════════════════════════════════════════════════════
// 【一代真源】app/src/main/java/com/agentpad/workspace/data/ChatStore.kt
// ════════════════════════════════════════════════════════════════
//   data class Part(
//       val type: String,              // "text" | "reasoning" | "tool"
//       val text: String = "",
//       val toolCallId: String = "",
//       val toolName: String = "",
//       val toolArguments: String = "",
//       val toolResult: String = "",   // ← 字符串，不嵌套
//       val addedLines: Int = 0,
//       val removedLines: Int = 0,
//       val running: Boolean = false
//   )
//
//   data class Message(
//       val role: String,              // "user" | "assistant" | "tool"
//       val content: String,           // ← 正文单独存
//       val kind: String = "text",     // text|tool|toolintent|toolgroup|assistant|snapshot
//       val toolName: String = "",
//       val toolArguments: String = "",
//       val toolResult: String = "",
//       val stats: String = "",
//       val thinking: String = "",     // ← 思考单独存
//       val parts: List<Part> = emptyList(),
//       val id: String = UUID.randomUUID().toString(),
//       val alternatives: List<Message> = emptyList(),
//       val selectIndex: Int = 0
//   )
//
//   data class Session(id, title, messages, mode)
//
//   prefs["session_<id>"] = {"id","title","mode","messages":[...]}
//
// ════════════════════════════════════════════════════════════════
// 【与一代的唯一差别：存储介质】
// ════════════════════════════════════════════════════════════════
//   一代：SharedPreferences 存整段 JSON
//         → 长会话每次保存都要序列化整个会话，容易 OOM
//         （一代自己的注释就写了：52 行「整段 JSON 序列化 + SharedPreferences
//           写入」，以及 Room 桥接层是为了修 OOM 才加的）
//
//   二代：JSON 分片文件（index.json + <id>.json + <id>.branches.json）
//         → 列表页只读索引；单会话独立文件；原子写防损坏
//
//   **字段名与结构逐项对齐一代**，所以「一代导出 → 二代导入」只需要
//   搬介质（把 prefs 里的 JSON 写成文件），不需要转字段。
//
// 【原子写】先写 .json.tmp 再 rename。同文件系统内 rename 是原子的，
//   进程写一半被杀也不会留半个 JSON 把下次启动搞崩。
//
// 【写入节流】流式时每 16ms 一条变化，ChatController 侧 500ms 防抖，
//   结束立即 flush（见 chat_controller.dart 的 _schedulePersist/flush）。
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
    this.customWorkspace = '',
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final int messageCount;

  /// 最后一条消息的纯文本截断，侧栏副标题用。
  final String preview;

  /// 【2026-12-12】用户为该会话绑定的自定义工作区绝对路径（空 = 用默认会话工作区）。
  ///   存进索引，重启/切会话后 restore() 能读回来，绑定才真正持久化。
  final String customWorkspace;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
        'messageCount': messageCount,
        'preview': preview,
        // 二代扩展字段，一代 JSON 没有时为空，不影响导入
        if (customWorkspace.isNotEmpty) 'customWorkspace': customWorkspace,
      };

  static SessionMeta fromJson(Map<String, dynamic> m) => SessionMeta(
        id: (m['id'] as String?) ?? '',
        title: (m['title'] as String?) ?? '新对话',
        updatedAt:
            DateTime.tryParse((m['updatedAt'] as String?) ?? '') ??
                DateTime.now(),
        messageCount: m['messageCount'] is int ? m['messageCount'] as int : 0,
        preview: (m['preview'] as String?) ?? '',
        customWorkspace: (m['customWorkspace'] as String?) ?? '',
      );

  SessionMeta copyWith({
    String? title,
    DateTime? updatedAt,
    int? messageCount,
    String? preview,
    String? customWorkspace,
  }) =>
      SessionMeta(
        id: id,
        title: title ?? this.title,
        updatedAt: updatedAt ?? this.updatedAt,
        messageCount: messageCount ?? this.messageCount,
        preview: preview ?? this.preview,
        customWorkspace: customWorkspace ?? this.customWorkspace,
      );
}

/// 一条被持久化的消息（不依赖 ui 层的 ChatMessage，避免 data → ui 反向依赖）。
///
/// 【字段与一代 ChatStore.Message 逐个对应】
///   id / role / content / kind / toolName / toolArguments / toolResult
///   stats / thinking / parts / alternatives / selectIndex
///
/// 【二代额外字段（一代没有，但丢了会掉信息）】
///   errorText    流失败时的错误文案（一代存别处）
///   createdAt    消息创建时刻（渲染时间轴、消息排序要用）
///   model        生成这条消息的模型名（底栏显示）
///   这三个写成可选字段，一代 JSON 里没有时取默认值，不影响导入。
class StoredMessage {
  const StoredMessage({
    required this.id,
    required this.message,
    this.errorText,
    this.kind,
    this.selectIndex = 0,
    this.alternatives = const [],
    this.stats = '',
  });

  final String id;
  final UIMessage message;
  final String? errorText;

  /// 一代的 kind：text | tool | toolintent | toolgroup | assistant | snapshot
  /// null = 从 message.parts 推断（新建消息时不必显式传）。
  final String? kind;

  /// 分支：当前选中在「alternatives + 本体」合并视图中的下标。
  final int selectIndex;

  /// 历史分支快照（一代语义：本体是当前显示，其余在这）。
  final List<StoredMessage> alternatives;

  /// 一代的 stats 字段（token 用量等展示字符串）。
  final String stats;

  /// 一代的 kind 推导：没显式给时按 parts 内容判断。
  String get resolvedKind {
    if (kind != null && kind!.isNotEmpty) return kind!;
    final parts = message.parts;
    if (parts.any((p) => p is ToolPart)) return 'assistant';
    return 'text';
  }

  /// 一代的 content 字段：所有 TextPart 拼起来。
  String get content => message.parts
      .whereType<TextPart>()
      .map((p) => p.text)
      .join();

  /// 一代的 thinking 字段：所有 ReasoningPart 拼起来。
  String get thinking => message.parts
      .whereType<ReasoningPart>()
      .map((p) => p.reasoning)
      .join();

  // ============================================================
  // 序列化 —— 严格照一代 ChatStore.messageToJson
  // ============================================================

  Map<String, dynamic> toJson() {
    final msg = <String, dynamic>{
      'id': id,
      'role': message.role.value,
      // 一代一定有 content 字段（哪怕是空串）
      'content': content,
    };

    // kind（一代：text 是默认值时不写，省体积）
    final k = resolvedKind;
    if (k != 'text') msg['kind'] = k;

    // 一代表层的工具字段（kind == "tool" 时才写）
    if (k == 'tool') {
      // 【不能用 firstOrNull】那是 package:collection 的扩展，
      //   本项目没引入该依赖。手写等价循环。
      ToolPart? tp;
      for (final p in message.parts) {
        if (p is ToolPart) {
          tp = p;
          break;
        }
      }
      if (tp != null) {
        msg['toolName'] = tp.toolName;
        msg['toolArguments'] = tp.input;
        msg['toolResult'] = _toolOutputText(tp);
      }
    }

    // stats / thinking（一代：非空才写）
    if (stats.isNotEmpty) msg['stats'] = stats;
    final think = thinking;
    if (think.isNotEmpty) msg['thinking'] = think;

    // parts（一代：非空才写）
    if (message.parts.isNotEmpty) {
      msg['parts'] = message.parts.map(_partToJson).toList();
    }

    // 分支（一代：只有本体带，分支内部不递归）
    if (alternatives.isNotEmpty) {
      msg['alternatives'] =
          alternatives.map((a) => a.toJsonInternal()).toList();
      msg['selectIndex'] = selectIndex;
    }

    // ---- 二代扩展字段（一代没有，可选）----
    if (errorText != null) msg['errorText'] = errorText;
    if (message.createdAt != null) {
      msg['createdAt'] = message.createdAt!.toIso8601String();
    }
    if (message.model != null && message.model!.isNotEmpty) {
      msg['model'] = message.model;
    }
    return msg;
  }

  /// 分支内部序列化：不带 alternatives（一代 includeAlternatives=false）。
  Map<String, dynamic> toJsonInternal() {
    final msg = <String, dynamic>{
      'id': id,
      'role': message.role.value,
      'content': content,
    };
    final k = resolvedKind;
    if (k != 'text') msg['kind'] = k;
    if (stats.isNotEmpty) msg['stats'] = stats;
    final think = thinking;
    if (think.isNotEmpty) msg['thinking'] = think;
    if (message.parts.isNotEmpty) {
      msg['parts'] = message.parts.map(_partToJson).toList();
    }
    if (errorText != null) msg['errorText'] = errorText;
    if (message.createdAt != null) {
      msg['createdAt'] = message.createdAt!.toIso8601String();
    }
    if (message.model != null && message.model!.isNotEmpty) {
      msg['model'] = message.model;
    }
    return msg;
  }

  // ============================================================
  // 反序列化 —— 同时兼容一代格式与旧版二代短键格式
  // ============================================================

  static StoredMessage fromJson(Map<String, dynamic> m) {
    // ---- 分支 ----
    final alts = <StoredMessage>[];
    final rawAlts = m['alternatives'];
    if (rawAlts is List) {
      for (final e in rawAlts) {
        if (e is Map) {
          alts.add(fromJson(Map<String, dynamic>.from(e)));
        }
      }
    }

    // ---- parts ----
    final parts = <UIMessagePart>[];
    final rawParts = m['parts'];
    if (rawParts is List) {
      for (final e in rawParts) {
        if (e is Map) {
          final p = _partFromJson(Map<String, dynamic>.from(e));
          if (p != null) parts.add(p);
        }
      }
    }

    // ---- 【兼容旧版短键格式】----
    //   旧格式没有 'parts' 之外的统一结构，但有 content/thinking 顶层字段
    //   也兼容：如果 parts 为空但 content 非空，补一个 TextPart。
    //   这样从旧版本升上来的会话不会变成空白。
    if (parts.isEmpty) {
      final c = (m['content'] as String?) ?? '';
      final t = (m['thinking'] as String?) ?? '';
      if (t.isNotEmpty) parts.add(ReasoningPart(t));
      if (c.isNotEmpty) parts.add(TextPart(c));
    }

    // ---- 【兼容旧版 kind=="tool" 的独立消息】----
    //   一代有个历史形态：kind=="tool" 的消息单独成条（role=="tool"），
    //   带 toolName / toolArguments / toolResult 三个顶层字段。
    //   这种消息没有 parts。转成 ToolPart 才能被 AgentLoop 正确回放。
    //
    //   ⚠ fromJson 是 static，不能引用实例字段 this.id。
    //     旧写法 `?? id` 会报 Undefined name 'id'（本轮 CI 实证）。
    //     必须从 map 里取。
    if (parts.isEmpty) {
      final k = (m['kind'] as String?) ?? '';
      final msgId = (m['id'] as String?) ?? '';
      if (k == 'tool' && ((m['toolName'] as String?) ?? '').isNotEmpty) {
        parts.add(ToolPart(
          toolCallId: (m['toolCallId'] as String?) ?? msgId,
          toolName: (m['toolName'] as String?) ?? '',
          input: (m['toolArguments'] as String?) ?? '',
          output: [
            if (((m['toolResult'] as String?) ?? '').isNotEmpty)
              TextPart((m['toolResult'] as String?) ?? ''),
          ],
        ));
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
      kind: m['kind'] as String?,
      selectIndex: m['selectIndex'] is int ? m['selectIndex'] as int : 0,
      alternatives: alts,
      stats: (m['stats'] as String?) ?? '',
    );
  }

  // ---------- 部件序列化（严格照一代 Part）----------
  //
  // 【与旧版的关键差别】
  //   旧版：{'t': ...} / {'r': ...} / {'k': ...} 靠键判别类型
  //   新版：{'type': 'text'|'reasoning'|'tool'|'image'|'document', 'text': ...}
  //   显式 type 字段，永远不会判错。

  static Map<String, dynamic> _partToJson(UIMessagePart p) {
    if (p is TextPart) {
      return {'type': 'text', 'text': p.text};
    }
    if (p is ReasoningPart) {
      return {
        'type': 'reasoning',
        'text': p.reasoning,
        // 二代扩展：时间戳（一代靠 stepKey 计时，这里存真实时间更准）
        if (p.createdAt != null) 'createdAt': p.createdAt!.toIso8601String(),
        if (p.finishedAt != null) 'finishedAt': p.finishedAt!.toIso8601String(),
        if (p.reasoningType != 'reasoning_text') 'reasoningType': p.reasoningType,
      };
    }
    if (p is ToolPart) {
      // 【关键】一代的 toolResult 是**字符串**，不嵌套 parts。
      //   二代 ToolPart.output 是 List<UIMessagePart>，这里展平成文本。
      //   这样存出来的 JSON 与一代逐字段一致，导入时零转换。
      return {
        'type': 'tool',
        'toolCallId': p.toolCallId,
        'toolName': p.toolName,
        'toolArguments': p.input,
        'toolResult': _toolOutputText(p),
        // 一代的计数字段
        'addedLines': 0,
        'removedLines': 0,
        if (p.approvalState != ToolApprovalState.auto) 'running': false,
        // 二代扩展：审批状态 + 时间
        if (p.approvalState != ToolApprovalState.auto)
          'approvalState': p.approvalState.value,
        if (p.startedAt != null) 'startedAt': p.startedAt!.toIso8601String(),
        if (p.finishedAt != null) 'finishedAt': p.finishedAt!.toIso8601String(),
      };
    }
    if (p is ImagePart) {
      // 一代没有图片 part，但二代有。用独立 type 避免与 text 冲突。
      return {'type': 'image', 'text': p.url};
    }
    if (p is DocumentPart) {
      return {
        'type': 'document',
        'text': p.url,
        'fileName': p.fileName,
        'mime': p.mime,
      };
    }
    // 未知类型：给一个明确的 type，不要伪装成空文本
    return {'type': 'unknown'};
  }

  static UIMessagePart? _partFromJson(Map<String, dynamic> m) {
    // 【兼容旧版短键】旧数据没有 'type'，只有 t/r/k/i/d
    final type = (m['type'] as String?) ??
        (m.containsKey('t')
            ? 'text'
            : m.containsKey('r')
                ? 'reasoning'
                : m.containsKey('k')
                    ? 'tool'
                    : m.containsKey('i')
                        ? 'image'
                        : m.containsKey('d')
                            ? 'document'
                            : '');

    switch (type) {
      case 'text':
        final t = (m['text'] as String?) ?? (m['t'] as String?) ?? '';
        return TextPart(t);

      case 'reasoning':
        final t = (m['text'] as String?) ?? (m['r'] as String?) ?? '';
        return ReasoningPart(
          t,
          reasoningType:
              (m['reasoningType'] as String?) ?? (m['rt'] as String?) ?? 'reasoning_text',
          createdAt: DateTime.tryParse(
              (m['createdAt'] as String?) ?? (m['ca'] as String?) ?? ''),
          finishedAt: DateTime.tryParse(
              (m['finishedAt'] as String?) ?? (m['fa'] as String?) ?? ''),
        );

      case 'tool':
        // 【关键】一代的 toolResult 是字符串 → 转成 output: [TextPart]
        final result = (m['toolResult'] as String?) ?? '';
        // 兼容旧版：out 是数组
        final oldOut = m['out'];
        final outs = <UIMessagePart>[];
        if (oldOut is List) {
          for (final e in oldOut) {
            if (e is Map) {
              final p = _partFromJson(Map<String, dynamic>.from(e));
              if (p != null) outs.add(p);
            }
          }
        } else if (result.isNotEmpty) {
          outs.add(TextPart(result));
        }
        // 【审批状态】先取新字段，没有再取旧字段。
        //   ⚠ 不能写成 `a ?? b == c` —— Dart 里 == 优先级高于 ??，
        //   那样会算成 `a ?? (b == c)`，类型直接报错。
        final apValue =
            (m['approvalState'] as String?) ?? (m['ap'] as String?);
        return ToolPart(
          toolCallId: (m['toolCallId'] as String?) ??
              (m['cid'] as String?) ??
              '',
          toolName: (m['toolName'] as String?) ?? (m['k'] as String?) ?? '',
          input: (m['toolArguments'] as String?) ?? (m['in'] as String?) ?? '',
          output: outs,
          approvalState: ToolApprovalState.values.firstWhere(
            (s) => s.value == apValue,
            orElse: () => ToolApprovalState.auto,
          ),
          startedAt: DateTime.tryParse((m['startedAt'] as String?) ?? ''),
          finishedAt: DateTime.tryParse((m['finishedAt'] as String?) ?? ''),
        );

      case 'image':
        return ImagePart((m['text'] as String?) ?? (m['i'] as String?) ?? '');

      case 'document':
        return DocumentPart(
          url: (m['text'] as String?) ?? (m['d'] as String?) ?? '',
          fileName: (m['fileName'] as String?) ?? (m['n'] as String?) ?? '',
          mime: (m['mime'] as String?) ?? (m['m'] as String?) ?? 'text/*',
        );

      case 'unknown':
      default:
        // 未知类型：丢弃而不是伪装成空文本（旧版的坑）
        return null;
    }
  }

  /// 把 ToolPart.output 展平成一代的 toolResult 字符串。
  ///
  /// 【为什么展平而不是保留结构】
  ///   一代格式里 toolResult 就是 String。保持字段一致才能「导入零转换」。
  ///   二代的 ToolPart.output 现在只会是 [TextPart]（工具返回的都是文本），
  ///   所以展平成文本不丢信息。
  static String _toolOutputText(ToolPart p) {
    final buf = StringBuffer();
    for (final o in p.output) {
      if (o is TextPart) {
        if (buf.isNotEmpty) buf.write('\n');
        buf.write(o.text);
      } else if (o is ImagePart) {
        if (buf.isNotEmpty) buf.write('\n');
        buf.write('[image] ${o.url}');
      } else if (o is DocumentPart) {
        if (buf.isNotEmpty) buf.write('\n');
        buf.write('[file] ${o.fileName} ${o.url}');
      }
    }
    return buf.toString();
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

  // ============================================================
  // 分片存储（照一代 SessionPersistence.kt）
  // ============================================================
  //
  // 【一代真源】app/src/main/java/com/agentpad/workspace/data/SessionPersistence.kt
  //   files/sessions/<id>/
  //     meta.json       {"id","title","mode","createAt","updateAt"}
  //     node_00000.json 第 0~31 条消息（JSONObject 数组）
  //     node_00032.json 第 32~63 条消息
  //     ...
  //   CHUNK_SIZE = 32
  //
  // 【为什么从单文件改成分片（2026-12-04）】
  //   ① 一代导出包（MigrationExporter）导的就是 files/sessions/<id>/ 整目录。
  //      二代如果也长这样，导入就是「解压 + 复制目录」，零解析、零转换。
  //   ② 长会话（几千条消息）单文件 jsonEncode 会在内存里同时存在
  //      「对象树 + 字符串 + ByteArray」三份，动辄几十 MB；
  //      分片后单次序列化峰值只跟 32 条有关，与总长度脱钩。
  //   ③ 写一片不影响其它片，流式保存的抖动更小。

  /// 分片大小（照一代 CHUNK_SIZE = 32）。
  static const int chunkSize = 32;

  /// 会话目录：sessions/<id>/
  static Future<Directory> _sessionDir(String id) async =>
      Directory('${(await _dir()).path}/${_safeId(id)}');

  /// 会话 id 安全化（照一代 SessionPersistence.kt:56 的同一套规则）。
  ///   非 [A-Za-z0-9_-] 全部换成 _，避免目录穿越与非法字符。
  static String _safeId(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  /// 分片文件名：node_00000.json（5 位补零，保证字典序 = 序号序）。
  static String _nodeFileName(int i) =>
      'node_${i.toString().padLeft(5, '0')}.json';

  /// 旧版单文件路径（sessions/<id>.json），仅用于迁移读取。
  static Future<File> _legacySessionFile(String id) async =>
      File('${(await _dir()).path}/$id.json');

  /// 原子写：先写 .tmp 再 rename。
  static Future<void> _atomicWrite(File f, String content) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(f.path);
  }

  // ---------------- 索引 ----------------

  /// 读会话索引。按 updatedAt 倒序（最近的在前）。
  ///
  /// 【2026-12-18 修复：侧栏漏对话】
  ///   旧实现只读 index.json 一个文件。但会话真正落盘在 sessions/<id>/meta.json，
  ///   index.json 靠 upsertMeta 维护——只要哪条写入路径漏了 upsert、或并发写把索引
  ///   覆盖回旧值，磁盘上 meta.json 还在，侧栏却读不到（重新打开也一样），而工作区
  ///   管理页的 _sessionTitleOf 直接读 meta.json 所以还看得见。
  ///   现在改为「索引 + 磁盘 meta.json」双源合并：扫描 sessions/*/meta.json，
  ///   同一 id 以磁盘 meta.json 为准（它是落盘事实），索引里独有的条目也保留。
  ///   这样任何漏写索引的会话都会自动回到侧栏，且顺手把合并结果写回索引自愈。
  static Future<List<SessionMeta>> list() async {
    // id -> meta。先放索引里的（保留 preview/messageCount/customWorkspace 等富字段）。
    final byId = <String, SessionMeta>{};
    try {
      final f = await _indexFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            for (final e in decoded) {
              if (e is Map) {
                final m = SessionMeta.fromJson(Map<String, dynamic>.from(e));
                if (m.id.isNotEmpty) byId[m.id] = m;
              }
            }
          }
        }
      }
    } catch (_) {
      // 索引坏了不影响：下面还会扫磁盘
    }

    // 再扫磁盘 sessions/*/meta.json —— 索引漏写的会话在这里捞回来。
    // 磁盘 meta.json 是落盘事实，同名 id 用它覆盖（至少更新标题/时间/id）。
    // 保留索引里已有的 preview/messageCount/customWorkspace（meta.json 没有这些字段）。
    var diskChanged = false;
    try {
      final dir = await _dir();
      await for (final e in dir.list(followLinks: false)) {
        if (e is! Directory) continue;
        final metaFile = File('${e.path}/meta.json');
        if (!await metaFile.exists()) continue;
        try {
          final raw = await metaFile.readAsString();
          if (raw.trim().isEmpty) continue;
          final decoded = jsonDecode(raw);
          if (decoded is! Map) continue;
          final diskId = (decoded['id'] as String?) ?? e.path.split('/').last;
          if (diskId.isEmpty) continue;
          final updateMs = decoded['updateAt'];
          final diskUpdated = updateMs is int
              ? DateTime.fromMillisecondsSinceEpoch(updateMs)
              : (byId[diskId]?.updatedAt ?? DateTime.now());
          final existing = byId[diskId];
          final title = (decoded['title'] as String?) ?? existing?.title ?? '新对话';
          if (existing == null) {
            byId[diskId] = SessionMeta(
              id: diskId,
              title: title,
              updatedAt: diskUpdated,
              preview: '',
              customWorkspace: existing?.customWorkspace ?? '',
            );
            diskChanged = true;
          } else if (existing.title != title || existing.updatedAt != diskUpdated) {
            // 磁盘才是事实：标题/时间以 meta.json 为准，富字段不变
            byId[diskId] = existing.copyWith(title: title, updatedAt: diskUpdated);
            diskChanged = true;
          }
        } catch (_) {
          // 单个 meta.json 坏了跳过，不影响其它会话
        }
      }
    } catch (_) {
      // 目录扫描失败就退回索引结果
    }

    final out = byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    // 发现磁盘有索引没有的会话：写回索引自愈（下次启动也一致）。
    if (diskChanged) {
      try {
        await saveIndex(out);
      } catch (_) {}
    }
    return out;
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

  /// 只改会话标题（侧栏重命名）。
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

    // 删分片目录（新格式）
    try {
      final dir = await _sessionDir(id);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}

    // 删旧单文件（迁移遗留）
    try {
      final f = await _legacySessionFile(id);
      if (await f.exists()) await f.delete();
    } catch (_) {}

    // 删分支文件
    try {
      final b = await _branchesFile(id);
      if (await b.exists()) await b.delete();
    } catch (_) {}

    return metas;
  }

  // ---------------- 单会话消息 ----------------

  static Future<List<StoredMessage>> loadMessages(String id) async {
    // ---- 1) 新格式：分片目录 sessions/<id>/ ----
    try {
      final dir = await _sessionDir(id);
      if (await dir.exists()) {
        final files = await dir
            .list()
            .where((e) => e is File && e.path.split('/').last.startsWith('node_'))
            .cast<File>()
            .toList();
        if (files.isNotEmpty) {
          // 按文件名排序 = 按分片序号排序（node_00000 < node_00032）
          files.sort((a, b) => a.path.compareTo(b.path));
          final out = <StoredMessage>[];
          for (final f in files) {
            try {
              final raw = await f.readAsString();
              if (raw.trim().isEmpty) continue;
              final decoded = jsonDecode(raw);
              // 一代：node_*.json 是 JSONObject 数组
              if (decoded is List) {
                for (final e in decoded) {
                  if (e is Map) {
                    out.add(
                        StoredMessage.fromJson(Map<String, dynamic>.from(e)));
                  }
                }
              }
            } catch (_) {
              // 单个分片损坏不影响其它片（一代同语义）
            }
          }
          return out;
        }
      }
    } catch (_) {}

    // ---- 2) 旧格式兼容：sessions/<id>.json 单文件 ----
    try {
      final f = await _legacySessionFile(id);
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

  /// 保存会话消息（**分片写入，照一代 SessionPersistence.writeSession**）。
  ///
  /// 【目录结构】
  ///   sessions/<id>/
  ///     meta.json       {"id","title","mode","createAt","updateAt"}
  ///     node_00000.json 第 0~31 条（JSONObject 数组）
  ///     node_00032.json 第 32~63 条
  ///
  /// 【为什么每片单独原子写、不整体 rename】
  ///   分片的目的就是「写一片不碰其它片」。整体拆成临时目录再 rename
  ///   会把全部字节重写一遍，等于退回单文件的开销。
  ///   单文件损坏只丢 32 条，且下面会自动清掉多余尾片。
  static Future<void> saveMessages(
    String id,
    List<StoredMessage> messages, {
    String? title,
    String mode = 'chat',
  }) async {
    final dir = await _sessionDir(id);
    if (!await dir.exists()) await dir.create(recursive: true);

    // ---- 1) meta.json（保留 createAt，照一代 readCreateAt）----
    int createAt = DateTime.now().millisecondsSinceEpoch;
    final metaFile = File('${dir.path}/meta.json');
    try {
      if (await metaFile.exists()) {
        final old = jsonDecode(await metaFile.readAsString());
        if (old is Map && old['createAt'] is int) {
          createAt = old['createAt'] as int;
        }
      }
    } catch (_) {}

    final meta = jsonEncode({
      'id': id,
      'title': title ?? (await _titleOf(id)),
      'mode': mode,
      'createAt': createAt,
      'updateAt': DateTime.now().millisecondsSinceEpoch,
    });
    await _atomicWrite(metaFile, meta);

    // ---- 2) 消息分片：每 chunkSize 条一个文件 ----
    final total = messages.length;
    final chunkCount = (total + chunkSize - 1) ~/ chunkSize;

    for (var ci = 0; ci < chunkCount; ci++) {
      final from = ci * chunkSize;
      final to = (from + chunkSize) > total ? total : (from + chunkSize);
      final slice = messages.sublist(from, to);
      final payload = jsonEncode(slice.map((m) => m.toJson()).toList());
      final f = File('${dir.path}/${_nodeFileName(ci)}');
      // 分片也走原子写：进程被杀不会留下半个 JSON 让读取失败
      await _atomicWrite(f, payload);
    }

    // ---- 3) 清掉多余旧分片（会话变短时，照一代 keep 逻辑）----
    try {
      final existing = await dir.list().toList();
      for (final e in existing) {
        if (e is! File) continue;
        final name = e.path.split('/').last;
        if (!name.startsWith('node_')) continue;
        final idxStr = name.substring(5).replaceAll('.json', '');
        final idx = int.tryParse(idxStr);
        if (idx == null) continue;
        if (idx >= chunkCount) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}

    // ---- 4) 迁移后清理旧单文件（避免下次读到脏数据）----
    try {
      final legacy = await _legacySessionFile(id);
      if (await legacy.exists()) await legacy.delete();
    } catch (_) {}
  }

  /// 从索引读标题（saveMessages 需要写进会话文件）。
  static Future<String> _titleOf(String id) async {
    final all = await list();
    for (final m in all) {
      if (m.id == id) return m.title;
    }
    return '';
  }

  // ---------------- 消息分支 ----------------
  //
  // 【为什么单独一个文件而不是塞进会话文件】
  //   分支是「历史回复的备胎」，体量可能比主消息还大（每次重新生成
  //   都会攒一条）。塞进 <id>.json 会让主文件越滚越大。
  //
  // 【与一代的关系】
  //   一代把 alternatives 内嵌在 Message 里（见 StoredMessage.alternatives）。
  //   二代的 StoredMessage 也支持内嵌（toJson 会写 alternatives 字段），
  //   所以「一代格式导入」走的是内嵌路径。
  //   这个独立文件是二代的**额外**机制（replyMap 给 UI 查分支数），
  //   不影响一代兼容性。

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
  final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return '新对话';
  // 去掉常见的引导词，让标题更像主题而不是整句
  final cleaned = t
      .replaceFirst(RegExp(r'^(请|帮我|帮忙|麻烦|能不能|可不可以)'), '')
      .trim();
  final base = cleaned.isEmpty ? t : cleaned;
  return base.length <= 18 ? base : '${base.substring(0, 18)}…';
}