// 流式解码器接口 + SSE 事件。照抄参考源码
// rikkahub-3.2.0/ai/src/main/java/me/rerere/ai/provider/stream/。
//
// 【为什么解码器必须有状态】
//   SSE 事件是**增量**的：
//     · OpenAI 的文本一段段来
//     · Claude 的 thinking signature 分成多个 delta 到达
//     · Google 的 functionCall 可能分片
//   所以每条响应流必须 new 一个独立实例，绝不能复用。
//   接口注释里 Kotlin 原文写的就是「每条响应流必须创建独立实例」。
import '../models.dart';

/// 一个原始 SSE 事件。对应 Kotlin SseEvent。
class SseEvent {
  const SseEvent({
    this.id,
    this.event,
    required this.data,
    this.retryMillis,
  });

  final String? id;
  final String? event;
  final String data;
  final int? retryMillis;

  @override
  String toString() =>
      'SseEvent(id: $id, event: $event, data: ${data.length > 80 ? '${data.substring(0, 80)}…' : data})';
}

/// 解码结果。对应 Kotlin DecodeResult。
class DecodeResult {
  const DecodeResult({this.chunks = const [], this.completed = false});

  final List<StreamChunk> chunks;

  /// provider 协议已明确结束，传输层可以主动关连接。
  final bool completed;
}

/// 解码器接口。对应 Kotlin StreamChunkDecoder。
abstract class StreamChunkDecoder {
  /// 把单个 SSE 事件转成通用流事件。解析失败必须抛异常。
  DecodeResult accept(SseEvent event);

  /// SSE 正常关闭时收尾。必须保证与显式终止事件产生的 Finish 幂等。
  List<StreamChunk> onClosed();
}

// ============================================================
// JSON 取值小工具（等价于 Kotlin 的 jsonPrimitiveOrNull 等扩展）
// ============================================================

/// 安全取 Map。
Map<String, dynamic>? asMap(Object? v) =>
    v is Map<String, dynamic> ? v : null;

/// 安全取 List。
List<dynamic>? asList(Object? v) => v is List ? v : null;

/// 取字符串。数字也转成字符串（有些中转把 int 当 string 发）。
String? asString(Object? v) {
  if (v == null) return null;
  if (v is String) return v;
  if (v is num || v is bool) return v.toString();
  return null;
}

/// 取 int。
int? asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

/// 取 bool。
bool? asBool(Object? v) {
  if (v is bool) return v;
  if (v is String) {
    if (v == 'true') return true;
    if (v == 'false') return false;
  }
  return null;
}

/// 安全取嵌套路径，任何一段缺失都返回 null。
Object? dig(Object? root, List<String> path) {
  Object? cur = root;
  for (final key in path) {
    if (cur is Map) {
      cur = cur[key];
    } else if (cur is List) {
      final idx = int.tryParse(key);
      if (idx == null || idx < 0 || idx >= cur.length) return null;
      cur = cur[idx];
    } else {
      return null;
    }
  }
  return cur;
}

/// 解析错误详情，转成可读异常。
///
/// 各家错误结构不同：
///   OpenAI      {"error": {"message": "...", "type": "..."}}
///   Claude      {"type":"error","error":{"message":"..."}}
///   Google      {"error": {"message": "...", "status": "..."}}
/// 统一提取 message / type 字段。
AiProtocolException parseErrorDetail(Object? raw) {
  if (raw is Map) {
    final err = raw['error'];
    if (err is Map) {
      final msg = asString(err['message']) ?? asString(err['msg']);
      final type = asString(err['type']) ?? asString(err['status']);
      final code = asString(err['code']);
      final parts = <String>[
        if (type != null) '[$type]',
        if (code != null) '($code)',
        if (msg != null) msg,
      ];
      return AiProtocolException(
        parts.isEmpty ? '未知错误' : parts.join(' '),
        raw: raw.toString(),
      );
    }
    final msg = asString(raw['message']) ?? asString(raw['msg']);
    if (msg != null) {
      return AiProtocolException(msg, raw: raw.toString());
    }
  }
  return AiProtocolException('未知错误', raw: raw?.toString());
}