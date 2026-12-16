// 上下文压缩器 —— 真正执行"总结历史 + 可退回压缩"的服务。
//
// 【为什么单独一个文件】context_budget.dart 只有配置 + 提示词，
// 之前**从没被发送链路调用**，所以 UI 上圆环在转、压缩永远不发生。
// 这里补上真正执行：估算 token → 超阈值调 AI 总结 → 生成压缩边界消息。
//
// 【触发】由 ChatController 在组 history 时调用（发送前）。
// 【可退回压缩】压缩后保留最近 N 条原文，不把整个会话都换掉。
library;

import '../data/context_budget.dart';

/// 压缩结果。
class CompressResult {
  const CompressResult({
    required this.messages,
    required this.compressed,
    required this.savedTokens,
    this.checkpoint = '',
    this.compressedCount = 0,
  });

  /// 处理后的 wire 消息数组（替换掉被压缩的旧消息）。
  final List<Map<String, dynamic>> messages;

  /// 是否真的压缩了。
  final bool compressed;

  /// 估算省下的 token。
  final int savedTokens;

  /// 生成的摘要（可退回时用得上）。
  final String checkpoint;

  /// 实际被合并成摘要的原消息条数（用于 UI 判断成功，不依赖节省 token 数）。
  final int compressedCount;
}

/// 上下文压缩器。静态方法，无状态。
class ContextCompressor {
  ContextCompressor._();

  /// 粗估 token 数（中英混合：中文约 1 字 1 token，英文约 4 字符 1 token）。
  /// 不精确但够用于触发阈值判断。
  static int estimateTokens(List<Map<String, dynamic>> msgs) {
    var total = 0;
    for (final m in msgs) {
      final c = m['content'];
      String text = '';
      if (c is String) {
        text = c;
      } else if (c is List) {
        for (final p in c) {
          if (p is Map && p['type'] == 'text') text += '${p['text'] ?? ''}';
          if (p is Map && p['type'] == 'image_url') {
            total += 512; // 图片粗估
          }
        }
      }
      total += _textTokens(text);
      total += 4; // role 等开销
    }
    return total;
  }

  static int _textTokens(String s) {
    var tokens = 0;
    var asciiRun = 0;
    for (final r in s.runes) {
      if (r < 128) {
        asciiRun++;
        if (asciiRun >= 4) {
          tokens++;
          asciiRun = 0;
        }
      } else {
        if (asciiRun > 0) {
          tokens++;
          asciiRun = 0;
        }
        tokens++; // 中日韩等按 1 字 1 token 粗估
      }
    }
    if (asciiRun > 0) tokens++;
    return tokens;
  }

  /// 判断是否需要压缩。
  /// [maxTokens] 模型上下文上限；[ratio] 压缩阈值（null = 关闭压缩）。
  static bool shouldCompress({
    required List<Map<String, dynamic>> msgs,
    required int maxTokens,
    required double? ratio,
    // 【2026-12-14】服务端返回的上一轮真实 promptTokens（优先用它判断）。
    // 原版 core 用实时 window 判断；我们本地 estimateTokens 粗估严重偏低
    // （不算 system/工具定义/图片），导致真实上下文早超阈值却不触发。
    int? realPromptTokens,
  }) {
    // 【总开关】ratio == null → 压缩彻底关闭（UI 上关掉压缩阈值就是这个）。
    if (ratio == null) return false;
    final budget = resolveBudget(maxTokens, ratio);
    if (!budget.hasLimit) return false;
    // 【2026-12-14 主人铁律】绝不用粗估兜底——它把 bug 全吃了，
    // 表面"没触发"其实是被错误的低估值掩盖。拿不到服务端真实 promptTokens
    // 就明确不压缩（第一轮还没 usage，本来也不该压），绝不猜。
    if (realPromptTokens == null || realPromptTokens <= 0) return false;
    return realPromptTokens >= budget.effectiveLimit;
  }

  /// 执行压缩：把 [msgs] 中较早的消息交给 [summarize] 回调总结，
  /// 用一条 system 摘要消息替换它们，保留最近 [keepRecent] 条原文（可退回压缩）。
  ///
  /// [summarize] 由调用方提供（它有 AiClient），输入=要总结的历史文本，输出=摘要。
  /// 返回 null / 抛错 → 不压缩，原样返回（压缩失败绝不能破坏对话）。
  static Future<CompressResult> compress({
    required List<Map<String, dynamic>> msgs,
    required int maxTokens,
    required double? ratio,
    required bool revertible,
    required Future<String?> Function(String historyText) summarize,
    int keepRecent = 6,
    // 服务端上一轮真实 promptTokens，自动压缩判阈值用（真实值优先）。
    int? realPromptTokens,
    // 【2026-12-14】手动「立即压缩」强制模式：
    //   跳过 shouldCompress 阈值 + 过短条数限制。用户想压就压，
    //   阈值/太新这类限制只该管自动压缩，不该挡手动按钮。
    bool force = false,
  }) async {
    // 手动强制压缩不看阈值；自动压缩才看。
    if (!force) {
      final should = shouldCompress(
        msgs: msgs,
        maxTokens: maxTokens,
        ratio: ratio,
        realPromptTokens: realPromptTokens,
      );
      if (!should) {
        return CompressResult(
            messages: msgs, compressed: false, savedTokens: 0);
      }
    }

    // 至少要 2 条才有东西可压（压前面、留最后一条给当前对话）。
    if (msgs.length < 2) {
      return CompressResult(
          messages: msgs, compressed: false, savedTokens: 0);
    }

    // 保留最近 N 条（可退回压缩），只压缩前面的老消息。
    var keep = revertible ? keepRecent : 2;
    // 强制压缩时动态收缩：保证 splitAt >= 1，即至少压 1 条、留 1 条。
    if (keep > msgs.length - 1) keep = msgs.length - 1;
    if (msgs.length <= keep) keep = msgs.length - 1;
    final splitAt = msgs.length - keep;
    if (splitAt < 1) {
      return CompressResult(
          messages: msgs, compressed: false, savedTokens: 0);
    }
    final toSummarize = msgs.sublist(0, splitAt);
    final recent = msgs.sublist(splitAt);

    final historyText = toSummarize.map((m) {
      final role = m['role'] ?? 'unknown';
      final c = m['content'];
      final text = c is String
          ? c
          : (c is List
              ? c
                  .whereType<Map>()
                  .where((p) => p['type'] == 'text')
                  .map((p) => p['text'] ?? '')
                  .join(' ')
              : '$c');
      return '[$role] $text';
    }).join('\n\n');

    final before = estimateTokens(toSummarize);
    try {
      final summary = await summarize(
        '${kSummaryContinuationZh}\n\n---\n\n$historyText',
      );
      if (summary == null || summary.trim().isEmpty) {
        return CompressResult(
            messages: msgs, compressed: false, savedTokens: 0);
      }

      // 卷首检查点消息（照二代 BOUNDARY_WRAPPER 语义）。
      final checkpointMsg = <String, dynamic>{
        'role': 'system',
        'content': '[上下文检查点 — 以下是被压缩的更早对话的摘要]\n$summary',
      };
      final out = <Map<String, dynamic>>[checkpointMsg, ...recent];
      final after = estimateTokens(out);
      return CompressResult(
        messages: out,
        compressed: true,
        savedTokens: before > after ? before - after : 0,
        checkpoint: summary,
        compressedCount: toSummarize.length,
      );
    } catch (_) {
      // 压缩失败绝不破坏对话：原样返回。
      return CompressResult(
          messages: msgs, compressed: false, savedTokens: 0);
    }
  }
}