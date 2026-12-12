// Agent 循环 —— 一代「agentic loop」的 Dart 移植。
//
// 【一代真源】ChatActivity.startTurn() + AiClient 的 agentic loop：
//   发请求 → 模型回 tool_calls → 执行工具 → 结果以 role:tool 回灌
//   → 再发请求 → …… → 直到模型回纯文本 → 本轮结束。
//   安全上限 MAX_TOOL_ROUNDS_SAFETY = 400（防模型自我循环）。
//
// 【与 ChatController 的关系】
//   ChatController 负责单次请求的流式渲染；本文件负责「多轮工具循环」。
//   每一轮内部调用 AiClient.stream，非流式轮（tool_calls）不需要
//   流式渲染，但思考/正文照常进累加器，UI 看到的体验与一代一致：
//   思考 → 工具步骤 → 正文。
import 'dart:async';
import 'dart:convert';

import 'tool_protocol.dart';
import 'tool_registry.dart';
import 'tool_types.dart';

/// 重试策略（逐条照一代 ChatActivity 的 Retry 机制，
/// 源头是 RikkaHub ai/agent/Retry.kt 的 RetryPolicy.NETWORK）。
class AgentRetryPolicy {
  /// 主人要求把次数提到 5：一次任务里网络抖一下就整段中断太蠢了。
  static const int maxRetries = 5;

  /// 【2026-12-12 主人定】流式过程中断也要重试；末次（第5次）等待 5 秒再试。
  /// 退避：1s→2s→4s→5s→5s（最后一次固定 5s，给上游恢复留出时间）。
  static const List<int> delaysMs = [1000, 2000, 4000, 5000, 5000];

  /// 哪些错误值得重试（照一代 isRetryableError）。
  ///
  /// 参考实现只重试 IOException；4xx「请求本身非法」不重试。
  /// HTTP 5xx / 429 / 408 是上游抖动，重试有意义。
  static bool isRetryable(Object e) {
    final s = e.toString();
    // 连不上 / 读到一半断开 / DNS 失败
    if (s.contains('SocketException')) return true;
    if (s.contains('Connection reset')) return true;
    if (s.contains('Broken pipe')) return true;
    if (s.contains('unexpected end of stream')) return true;
    if (s.contains('timeout') || s.contains('timed out')) return true;
    // HTTP 状态码：5xx / 429 / 408 可重试；其它 4xx 是请求非法
    final m = RegExp(r'HTTP\s+(\d{3})').firstMatch(s);
    final code = m != null ? int.tryParse(m.group(1)!) ?? 0 : 0;
    if (code > 0) return code >= 500 || code == 429 || code == 408;
    // kami 网关业务错误恒 200：凭据/余额问题重试无意义
    if (s.contains('官方模型：')) {
      return !(s.contains('余额') ||
          s.contains('登录') ||
          s.contains('密钥') ||
          s.contains('key') ||
          s.contains('未授权') ||
          s.contains('过期'));
    }
    return false;
  }
}

/// 一轮 Agent 执行的事件（UI 渲染用）。
sealed class AgentEvent {
  AgentEvent();
}

/// 模型吐出的一段文本/思考增量（透传给 ChatController 的累加器）。
class AgentChunkEvent extends AgentEvent {
  AgentChunkEvent(this.chunk);
  final dynamic chunk; // StreamChunk（ai 层类型，避免循环 import 用 dynamic）
}

/// 【轮次边界标记（2026-12-05 修复「思考/工具挤一块、正文堆底」）】
///
/// 【为什么必须有】
///   AgentLoop 多轮循环：每轮 = 请求（流式吐思考/正文）→ 执行工具。
///   Controller 的累加器 acc 是**跨轮共用**的，它只有 text/reasoning
///   的 id 分组，不知道「这一轮结束了」。于是 Controller 拼 parts 时
///   只能「保留工具、把流式文本堆末尾」——多轮之后就是：
///     [所有思考+工具堆在前面] ... [所有正文堆在后面]
///   这正是主人看到的「思考过程和工具都往上折叠挤一堆，正文全在底下」。
///
/// 【修法（照一代 allParts 语义）】
///   每轮的**流式阶段结束时**（拿到 tool_calls 之前）发本事件，
///   Controller 把 acc 里本轮攒下的思考/正文 **append 进已完成区**，
///   然后重置 acc 开始下一轮。parts 因此保持真实时间顺序：
///     [思考1][工具1][正文1][思考2][工具2][正文2]...
class AgentRoundEndEvent extends AgentEvent {
  AgentRoundEndEvent(this.round);
  /// 刚结束的轮次（1 起）。
  final int round;
}

/// 正在自动重试（照一代 notifyRetrying：顶栏显示「重试 n/5…」）。
class AgentRetryingEvent extends AgentEvent {
  AgentRetryingEvent(this.attempt, this.max, this.error);
  final int attempt; // 1-based：第 N 次重试
  final int max;
  final Object error;
}

/// 一次工具调用开始。
class AgentToolStartEvent extends AgentEvent {
  AgentToolStartEvent(this.call);
  final ToolCall call;
}

/// 一次工具调用结束。
class AgentToolEndEvent extends AgentEvent {
  AgentToolEndEvent(this.result);
  final ToolResult result;
}

/// 整轮结束（模型给出最终文本）。
class AgentDoneEvent extends AgentEvent {
  AgentDoneEvent(this.finalText, this.rounds);
  final String finalText;
  final int rounds;
}

/// Agent 循环驱动器。
///
/// 【安全上限】照一代 MAX_TOOL_ROUNDS_SAFETY = 400：正常任务到不了；
///   真到这一步说明模型在自我循环，砍掉并给出说明。
class AgentLoop {
  AgentLoop({
    required this.registry,
    required this.wire,
    required this.requestFn,
    this.maxRounds = 400,
  });

  final ToolRegistry registry;

  /// 目标协议。三协议工具格式互转走 tool_protocol.dart：
  ///   · 工具规格：specsFor(wire, specs)
  ///   · 响应解析：toolCallsFrom(wire, resp)
  ///   · 结果回灌：resultFor(wire, r) / assistantFor(wire, ...)
  /// 同一套 AgentLoop 服务 OpenAI / Claude / Gemini（主人要求：不只 OpenAI）。
  final ToolWire wire;

  /// 单次请求函数：给协议无关的历史 + 本协议格式的工具列表，
  /// 返回「本次响应的原始 JSON」（协议层自行解析）。
  /// 返回结构（统一后）：
  ///   { 'content': String?, 'tool_calls': [ToolCall 已抽出] }
  /// 实现方应先调 toolCallsFrom(wire, raw) 抽出调用再组装。
  ///
  /// 【onChunk 可选流式回调】照 rikkahub 3.2.0 streamText：工具轮的
  ///   请求也是流式的，边收边把 StreamChunk 吐给 UI 实时渲染
  ///   （思考/正文增量）。null = 调用方不关心流式（测试用）。
  final Future<Map<String, dynamic>> Function(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> wireTools, {
    void Function(dynamic chunk)? onChunk,
  }) requestFn;

  final int maxRounds;

  /// 消息历史（Agent 拥有它：追加 assistant/tool 消息）。
  final List<Map<String, dynamic>> messages = [];

  /// 跑一轮 Agent。事件经 [onEvent] 逐个吐给 UI。
  ///
  /// ⚠ **不要用这个入口发用户消息**。
  ///
  /// 【为什么标弃用（2026-12-04 实战踩坑）】
  ///   它会固定追加一条纯文本 user：
  ///       {'role':'user','content': userText}
  ///   调用方若已经把带 image_url 的多模态 user 灌进 loop.messages，
  ///   这里再追加就是「同一句话、两条 user，最后那条没图」，
  ///   模型只看最后一条 → 图片被彻底顶掉，表现为「UI 有图、AI 收不到」。
  ///   多模态一律走 [runWithMessage]。
  @Deprecated('纯文本入口会顶掉多模态消息，统一走 runWithMessage()')
  Future<void> run(
    String userText, {
    void Function(AgentEvent event)? onEvent,
  }) async {
    await runWithMessage(
      {'role': 'user', 'content': userText},
      onEvent: onEvent,
    );
  }

  /// 【多模态入口】用一条**完整的 wire 消息**起跑。
  ///
  /// 【为什么必须另开一个方法（2026-12-04 主人实测的根因）】
  ///   主人：「UI 上面都显示那个图片发送出去了，但 AI 压根收不到」。
  ///   根因就在原 run() 里：
  ///     messages.add({'role':'user','content': userText});   // 纯文本！
  ///   而 chat_controller._startAgentTurn 已经把带图片的 history
  ///   全部灌进 loop.messages 了 —— run() 又在末尾追加一条纯文本 user。
  ///   于是模型看到的最新用户消息是纯文本，图片被彻底丢弃。
  ///   UI 有图（在 _messages 里） ≠ 模型有图（在 loop.messages 里），
  ///   这正是主人观察到的现象。
  ///
  ///   现在把「追加消息」这一步交给调用方决定：
  ///   调用方传完整 wire 结构（可能含 image_url 数组），这里原样用。
  Future<void> runWithMessage(
    Map<String, dynamic> userMessage, {
    void Function(AgentEvent event)? onEvent,
  }) async {
    abortRequested = false; // 新一轮重置中止标记（照一代 abortRequested=false）
    // 原样追加调用方给的消息（可能就是多模态数组）
    messages.add(Map<String, dynamic>.from(userMessage));

    var rounds = 0;
    while (rounds < maxRounds) {
      rounds++;
      final tools = registry.specs();
      // 【协议转换】工具规格按目标协议出格式（OpenAI/Claude/Gemini）
      final resp = await _requestWithRetry(
        () => requestFn(messages, specsFor(wire, tools),
            onChunk: onEvent == null
                ? null
                : (chunk) => onEvent(AgentChunkEvent(chunk))),
        onEvent,
      );

      final content = resp['content'] as String?;
      final calls = resp['tool_calls'] as List<ToolCall>? ?? const <ToolCall>[];

      // 【轮次边界】流式阶段到此结束。不管接下来是纯文本收尾还是
      //   执行工具，都要通知 Controller「把本轮攒的思考/正文落袋」，
      //   否则多轮的文本全堆在 acc 里，parts 顺序就乱了。
      onEvent?.call(AgentRoundEndEvent(rounds));

      // 纯文本回复 → 本轮结束
      if (calls.isEmpty) {
        messages.add({
          'role': wire == ToolWire.gemini ? 'model' : 'assistant',
          'content': content ?? '',
        });
        onEvent?.call(AgentDoneEvent(content ?? '', rounds));
        return;
      }

      // 有工具调用：先记 assistant 消息（协议转换走 assistantFor）
      messages.add(assistantFor(wire, content: content, calls: calls));

      // 逐个执行
      for (final call in calls) {
        if (abortRequested) return; // 中止：不再执行剩余工具
        onEvent?.call(AgentToolStartEvent(call));
        final result = await registry.execute(call);
        onEvent?.call(AgentToolEndEvent(result));
        // 结果回灌（协议转换：OpenAI role:tool / Claude tool_result / Gemini functionResponse）
        messages.add(resultFor(wire, result));
      }
      // 继续下一轮：模型看到工具结果后继续
      if (abortRequested) return; // 中止：工具执行完即退出，不发起下一请求
    }

    // 到达安全上限
    onEvent?.call(AgentDoneEvent(
      '（已达单轮工具调用安全上限 $maxRounds 次，任务中止。'
      '正常任务不会到这一步；若反复出现请检查模型是否在循环调用同一工具。）',
      maxRounds,
    ));
  }

  /// 导出当前消息历史（持久化用：工具轮次也进会话存档）。
  List<Map<String, dynamic>> exportMessages() =>
      messages.map((m) => Map<String, dynamic>.from(m)).toList();

  /// 是否被外部请求中止。
  bool abortRequested = false;

  /// 中止本轮（对应一代 abortActiveRequests）。
  /// 在跑的 requestFn/tool 执行完当前一步后退出循环。
  void abort() => abortRequested = true;

  /// 带自动重试的请求包装（照一代 ChatActivity.post，源头 RikkaHub Retry.kt）。
  ///
  /// 【逐条机制】
  ///   · 最多 5 次指数退避：1s→2s→4s→8s→8s
  ///   · 只重试 isRetryable 的错误；4xx「请求非法」直接抛
  ///   · 重试时**从头重放本步**：上一尝试的半截输出整段丢弃
  ///     （调用方的 requestFn 每次全新调用，天然不拼接）
  ///   · 每次重试发 AgentRetryingEvent（UI 显示「重试 n/5…」，
  ///     成功后由新一轮内容覆盖，与一代副标题恢复语义一致）
  Future<Map<String, dynamic>> _requestWithRetry(
    Future<Map<String, dynamic>> Function() fn,
    void Function(AgentEvent)? onEvent,
  ) async {
    Object? lastError;
    for (var attempt = 0; attempt <= AgentRetryPolicy.maxRetries; attempt++) {
      if (abortRequested) {
        throw StateError('aborted');
      }
      try {
        return await fn();
      } catch (e) {
        lastError = e;
        if (!AgentRetryPolicy.isRetryable(e) ||
            attempt >= AgentRetryPolicy.maxRetries) {
          rethrow;
        }
        onEvent?.call(AgentRetryingEvent(
          attempt + 1,
          AgentRetryPolicy.maxRetries,
          e,
        ));
        await Future<void>.delayed(Duration(
          milliseconds: AgentRetryPolicy.delaysMs[
              attempt.clamp(0, AgentRetryPolicy.delaysMs.length - 1)],
        ));
      }
    }
    throw lastError ?? StateError('请求失败');
  }
}