// AI 自动命名会话标题 —— 照一代 ChatActivity.kt:2263 requestAutoTitle 实现。
//
// 【为什么必须用 AI 而不是截第一句】
//   主人反馈：现在标题就是「取对话第一句话」，一代是让模型读完整轮对话
//   再起一个标题。两者差别很大：
//     · 截第一句：「你帮我把这个 bug 修一下」→ 十条会话全叫这个
//     · AI 生成：「TLS 握手失败排查」→ 一眼看出聊的是啥
//
// 【一代的完整规格（逐字对照 ChatActivity.kt:2263-2340）】
//   1. 素材取**最近 4 条**消息（不是只取第一条），每条截断 500 字
//   2. 附件整段换成 [附件] 占位符（ATTACHMENT_JSON:... 正则剥除）
//   3. 提示词用编号约束 + <content> 包裹
//   4. ⚠ 必须显式关闭思考，否则模型把「我要起标题…」的思考当正文返回
//      一代真机踩过：标题变成「我们需要回答标题。需要为对话起标题。中文不超」
//   5. 标题不超过 10 字
//   6. 失败静默：网络/解析失败不打扰用户，保留占位标题
//   7. 触发条件：从未自动命名过，且用户没手动改过标题
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ai_client.dart';
import 'models.dart';

/// 起标题所需的极小消息视图。
///
/// 【为什么不直接用 ChatMessage】
///   ChatMessage 定义在 ui/chat/chat_controller.dart，而本文件在 ai/。
///   若本文件 import chat_controller，chat_controller 又 import 本文件，
///   就形成循环引用 —— Dart 能编，但极容易在初始化顺序上出坑。
///   这里只要求两个字段，调用方传适配器即可，依赖方向单向。
class TitleSourceMessage {
  const TitleSourceMessage({required this.isUser, required this.text});

  final bool isUser;
  final String text;
}

/// 生成结果：成功给标题，失败给 null（调用方静默处理）。
class TitleGenerator {
  TitleGenerator({AiClient? client}) : _client = client ?? AiClient();

  final AiClient _client;

  /// 一代的超时是「短超时」：起标题是后台任务，不能拖住用户。
  static const Duration _timeout = Duration(seconds: 20);

  /// 素材条数（一代 takeLast(4)）。
  static const int _maxMessages = 4;

  /// 每条截断长度（一代 take(500)）。
  static const int _maxCharsPerMessage = 500;

  /// 标题最大字数（一代提示词第 4 条：「不超过 10 characters」）。
  static const int _maxTitleChars = 10;

  /// 组素材 → 请求模型 → 清理返回值。
  ///
  /// 失败一律返回 null，绝不抛异常给调用方。
  Future<String?> generate({
    required List<TitleSourceMessage> messages,
    required ProviderConfig config,
  }) async {
    // 至少要有一轮完整往来，否则模型没素材可总结（一代 hasReply 判定）
    final hasReply = messages.any((m) => !m.isUser && m.text.trim().isNotEmpty);
    if (!hasReply) return null;

    final content = _buildContent(messages);
    if (content.isEmpty) return null;

    // ⚠ 关键：思考必须显式关闭。
    //   一代注释写得很清楚：不关的话模型会把思考过程当正文返回，
    //   标题就变成「我们需要回答标题。需要为对话起标题。」那种垃圾。
    // 【2026-12-18 照一代修】一代 ChatActivity.kt:2319 传 reasoning_effort:"none"
    // + thinking:{type:disabled} 显式关思考。二代 ProviderConfig 没有 thinking 字段，
    // 但 reasoningEffort 传字符串 "none" 会让 _completeOpenAi 写出 reasoning_effort:"none"，
    // 官方 hub 渠道据此关闭思考，避免 max_tokens=64 被思考吃光导致 content 空 → 标题静默失败。
    // ⚠ 不能传 null（那会让 _completeOpenAi 不写该字段，渠道默认开思考）。
    final titleConfig = config.copyWith(
      reasoningEffort: 'none',
      maxTokens: 64,
      temperature: 0.3,
    );

    final prompt = _buildPrompt(content);

    try {
      // AiClient 只有流式接口，这里收完拼成一个字符串。
      // 用流式而不是新增非流式方法：不用动 AiClient 的三套协议实现。
      final buf = StringBuffer();
      final done = Completer<void>();

      final sub = _client
          .stream([
            UIMessage(
              role: MessageRole.user,
              parts: [TextPart(prompt)],
              createdAt: DateTime.now(),
            ),
          ], titleConfig)
          .listen(
        (chunk) {
          if (chunk is TextDelta) buf.write(chunk.text);
        },
        onError: (Object e, StackTrace st) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );

      // 起标题是后台任务，超时必须强制收尾，不能无限挂着
      await done.future.timeout(_timeout, onTimeout: () {});
      unawaited(sub.cancel());

      final raw = buf.toString();
      final cleaned = _cleanTitle(raw);
      if (kDebugMode) {
        debugPrint('[AutoTitle] raw=«$raw» → cleaned=«$cleaned»');
      }
      return cleaned.isEmpty ? null : cleaned;
    } catch (e) {
      // 失败静默：一代也是 runCatching{}.getOrNull()
      if (kDebugMode) debugPrint('[AutoTitle] 失败: $e');
      return null;
    }
  }

  /// 照一代 takeLast(4) + take(500) + 附件占位符。
  String _buildContent(List<TitleSourceMessage> messages) {
    // 只保留有正文的消息（纯工具信封剥完是空的，喂给模型没意义）
    final usable = messages
        .where((m) => m.text.trim().isNotEmpty)
        .toList();
    if (usable.isEmpty) return '';

    final tail = usable.length <= _maxMessages
        ? usable
        : usable.sublist(usable.length - _maxMessages);

    return tail.map((m) {
      final role = m.isUser ? 'User' : 'Assistant';
      // 一代：replace(Regex("(?s)ATTACHMENT_JSON:.*"), "[附件]")
      var body = m.text.replaceAll(
        RegExp(r'ATTACHMENT_JSON:.*', dotAll: true),
        '[附件]',
      );
      body = body.trim();
      if (body.length > _maxCharsPerMessage) {
        body = body.substring(0, _maxCharsPerMessage);
      }
      return body.isEmpty ? '' : '[$role]: $body';
    }).where((s) => s.isNotEmpty).join('\n\n').trim();
  }

  /// 一代的提示词模板（与 RikkaHub DEFAULT_TITLE_PROMPT 对齐）。
  ///
  /// 【为什么第 3 条要写 no thinking】
  ///   光在 config 里关 reasoningEffort 不够：有些模型（尤其是
  ///   deepseek-r1 类）会无视该字段，仍在正文前输出思考。
  ///   提示词里再强调一次，双保险。
  String _buildPrompt(String content) {
    return '''
I will give you some dialogue content in the <content> block.
You need to summarize the conversation between user and assistant into a short title.
1. The title language should be consistent with the user's primary language
2. Do not use punctuation or other special symbols
3. Reply directly with the title, no explanation, no thinking
 4. Summarize using Chinese (Simplified) language
 5. The title should not exceed $_maxTitleChars characters

<content>
$content
</content>''';
  }

  /// 清掉模型可能带出来的噪声，再按 10 字截断。
  ///
  /// 【要清什么（都是一代真机上出现过的脏数据）】
  ///   · 前缀「标题：」「Title:」—— 模型爱自作多情加标签
  ///   · 引号包裹 "xxx" / 「xxx」—— 提示词说了不要符号，但它不听
  ///   · 换行后接解释 —— 提示词说了 no explanation
  ///   · markdown 粗体 **xxx**
  static String _cleanTitle(String raw) {
    var s = raw.trim();

    // 只取第一行：后面通常是解释
    final nl = s.indexOf('\n');
    if (nl > 0) s = s.substring(0, nl).trim();

    // 剥常见前缀
    s = s.replaceFirst(
      RegExp(r'^(标题|title|标题[:：])\s*[:：]?\s*', caseSensitive: false),
      '',
    );

    // 剥包裹符号
    s = s.replaceAll(RegExp(r'^["""「『\*\s]+'), '');
    s = s.replaceAll(RegExp(r'[」』"\*\s]+$'), '');

    // 剥掉结尾句号（提示词要求 no punctuation）
    s = s.replaceAll(RegExp(r'[。.！!？?]+$'), '');

    s = s.trim();

    // 按字符截断（中文一个字算一个 char，正好对应提示词的 10 characters）
    if (s.runes.length > _maxTitleChars) {
      s = String.fromCharCodes(s.runes.take(_maxTitleChars));
    }
    return s.trim();
  }

  void dispose() => _client.close();
}
