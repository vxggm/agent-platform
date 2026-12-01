// 对话页 v2：接真实 AI 流。替换掉之前吃静态数据的版本。
//
// 【数据流】
//   ChatController  ← 持有 AiClient + 消息列表
//        ↓ ChangeNotifier
//   LiveChatPage    ← 监听变化，渲染气泡
//        ↓
//   AgentComposer   ← 输入 → controller.send()
//
// 【与静态版的差异】
//   · messages 来自 controller.messages
//   · busy 来自 controller.isBusy
//   · 出错时在助手气泡下方显示红字 +「重试」按钮
//   · 底栏显示 token 用量（有数据时）
//   · 思考区在有 reasoning 时才出现，且流式中显示呼吸点
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:convert' show Base64Codec;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import '../auto_model_logo.dart';
import '../design/q_design.dart';
import 'bubble.dart';
import 'chat_controller.dart';
import 'composer.dart';
import 'markdown_body.dart';
import 'message_actions.dart';
import 'nerd_line.dart';
import 'protocol_clean.dart';
import 'top_bar.dart';

class LiveChatPage extends StatefulWidget {
  const LiveChatPage({
    super.key,
    required this.controller,
    required this.title,
    required this.subtitle,
    this.mode = SessionMode.chat,
    this.legacyUi = false,
    this.onBack,
    this.onClickTitle,
    this.onOpenMenu,
    this.onNewChat,
    this.onPickModel,
    this.onPickReasoning,
    this.reasoningLabel = '中等',
    this.background,
  });

  final ChatController controller;
  final String title;
  final String subtitle;
  final SessionMode mode;
  final bool legacyUi;
  final VoidCallback? onBack;
  final VoidCallback? onClickTitle;
  final VoidCallback? onOpenMenu;
  final VoidCallback? onNewChat;
  final VoidCallback? onPickModel;
  final VoidCallback? onPickReasoning;
  final String reasoningLabel;
  final Widget? background;

  @override
  State<LiveChatPage> createState() => _LiveChatPageState();
}

class _LiveChatPageState extends State<LiveChatPage> {
  final _inputCtrl = TextEditingController();
  final _scroll = ScrollController();
  int _lastCount = 0;

  /// 是否吸附在底部（= 自动跟随最新内容）。
  ///
  /// 【这是「避让用户上滑」的核心状态】
  ///   主人反馈「原版的避让用户上滑操作都没有」。
  ///   旧实现是 _onChanged() 无条件 _scrollToBottom()，流式时每 16ms
  ///   一次 jumpTo(maxScrollExtent) —— 用户手指往上滑，下一帧就被强行
  ///   拽回底部，等于根本滑不动。
  ///
  ///   正确行为（与原版 / 所有聊天 App 一致）：
  ///     · 默认 stick = true，新内容来了自动跟到底
  ///     · 用户上滑使视图离开底部 → stick = false，暂停自动跟随
  ///     · 用户自己滑回底部（或点「回到底部」/ 发出新消息）→ stick 恢复
  bool _stickBottom = true;

  /// 距底部多少像素内算「在底部」。留 32px 容差，
  /// 避免最后一行高度取整误差导致一直判定为「不在底部」。
  static const double _stickSlop = 32;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    _scroll.addListener(_onScroll);
    _lastCount = widget.controller.messages.length;
  }

  /// 【这是「切换对话就不刷新」的根治点】
  ///
  /// 父层（main.dart 的 _openSession / _newSession / _applyConfig）会
  /// `new ChatController(...)` 然后 setState 把新的塞进来。此时
  /// LiveChatPage 这个 Widget 的类型和位置没变，Flutter 走 **State 复用**：
  /// initState 不会再跑，于是：
  ///     · 旧 controller 仍然挂着 _onChanged（它已经没人用，只是内存泄漏）
  ///     · **新 controller 一个监听者都没有**
  ///     → 新会话里 AI 流式输出，数据在涨，界面一动不动；
  ///       切走再切回来（State 重建）才突然显示出来。
  ///
  /// 修法：在 didUpdateWidget 里检测 controller 换了，退订旧的、订阅新的。
  @override
  void didUpdateWidget(covariant LiveChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
      // 换了会话：条数基线重置、吸附态恢复、滚动位置回到最新
      _lastCount = widget.controller.messages.length;
      _stickBottom = true;
      setState(() {});
      _scrollToBottom(force: true);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _scroll.removeListener(_onScroll);
    _inputCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 监听滚动位置变化，维护 [_stickBottom]。
  ///
  /// ⚠ 这里会被我们自己的 jumpTo 触发，但那正好是期望行为：
  ///   jumpTo 到 max 后 pixels == maxScrollExtent → 判定在底部 → stick 保持 true。
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    final atBottom = p.pixels >= p.maxScrollExtent - _stickSlop;
    if (atBottom != _stickBottom) {
      setState(() => _stickBottom = atBottom);
    }
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // 消息条数变化 = 用户发了新消息或来了新的一轮 → 无条件回到最新
    final count = widget.controller.messages.length;
    if (count != _lastCount) {
      _lastCount = count;
      _stickBottom = true;
      _scrollToBottom(force: true);
    } else if (widget.controller.isBusy && _stickBottom) {
      // 流式增长：只有用户还在底部时才跟随
      _scrollToBottom();
    }
  }

  /// 滚到底部。
  ///
  /// 【为什么改成 animateTo 而不是 jumpTo】
  ///   主人反馈「你这个滚动是生硬的，而原版滚动有动画」。
  ///   jumpTo 是瞬移：每 16ms 直接把 offset 设成 max，肉眼看到的
  ///   就是画面一格一格生硬地跳（反而更像卡顿）。
  ///   原版 Compose 侧用的是 animateScrollTo，有缓动。
  ///
  /// 【为什么不用 animateTo（每次都新建动画）】
  ///   流式时 16ms 触发一次，每次都 animateTo(300ms) 会导致：
  ///   上一个动画还没跑完就被新目标打断 → 反复重启 → 抖动。
  ///   正确做法见下面 _followBottom 的实现：维护一个"目标值"，
  ///   用单次短动画（120ms、线性）追，追不上一帧就继续下一帧，
  ///   视觉上就是平滑跟随而不是硬跳。
  void _scrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (!force && !_stickBottom) return;
      _smoothFollow();
    });
  }

  /// 平滑跟随到底部。
  ///
  /// 用 120ms + easeOut 的短动画。这个时长足够让眼睛看到"在滚"，
  /// 又不会因为太长而在流式高频调用时来不及。
  /// 连续调用时 Flutter 会让新动画平滑接管当前速度，不出现跳变。
  void _smoothFollow() {
    if (!_scroll.hasClients) return;
    final target = _scroll.position.maxScrollExtent;
    final current = _scroll.position.pixels;
    final delta = target - current;
    if (delta <= 0.5) return; // 已经在底部，不用动
    // 距离越远动画越短（最多 160ms），避免内容突然变长时慢慢爬
    final ms = delta < 40 ? 90 : (delta < 200 ? 120 : 160);
    _scroll.animateTo(
      target,
      duration: Duration(milliseconds: ms),
      curve: Curves.easeOut,
    );
  }

  /// 用户点「回到底部」：恢复吸附并滚到底。
  void _jumpToBottom() {
    _stickBottom = true;
    setState(() {});
    _scrollToBottom(force: true);
  }

  /// 编辑用户消息：弹框 → controller.editUserMessage 重新请求。
  Future<void> _editMessage(ChatMessage m) async {
    final ctrl = TextEditingController(text: m.text);
    final next = await showDialog<String>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: AColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(QRadius.sheet),
        ),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '编辑消息',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AColors.ink,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                maxLines: 6,
                minLines: 2,
                autofocus: true,
                style: TextStyle(fontSize: 14, color: AColors.ink),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: AColors.surfaceAlt,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  QButton(
                    label: '取消',
                    style: QButtonStyle.ghost,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  QButton(
                    label: '发送',
                    onTap: () =>
                        Navigator.of(context).pop(ctrl.text.trim()),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (next == null || next.isEmpty || next == m.text) return;
    await widget.controller.editUserMessage(m.id, next);
  }

  Future<void> _send() async {
    final text = _inputCtrl.text;
    if (text.trim().isEmpty && _pendingImages.isEmpty) return;
    if (widget.controller.isBusy) return;
    final images = List<String>.from(_pendingImages);
    _inputCtrl.clear();
    setState(() => _pendingImages.clear());
    await widget.controller.sendWithImages(text, images);
  }

  /// 待发送的图片（data URL）。选完先显示缩略图，发送时一起带走。
  final List<String> _pendingImages = [];

  /// 从相册选图 → 转 data URL → 加入待发送列表。
  ///
  /// 【为什么要转 base64 而不是传文件路径】
  ///   AiClient 的 OpenAI / Claude 两条协议都按 data URL 拆
  ///   `media_type` + base64 数据（见 ai_client.dart:309）。
  ///   传本地路径各家都不认，也没法在 Web 端工作。
  ///
  /// 【为什么要限制大小】
  ///   一张 12MP 照片 base64 后约 8~10MB，塞进 JSON body 会
  ///   直接把请求撑爆（部分中转站 10MB 上限）。这里压到 1600px
  ///   宽 + 85 质量，通常 300~600KB。
  Future<void> _pickImage() async {
    try {
      final picker = ImagePicker();
      final file = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final mime = _mimeOf(file.name);
      final dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      if (!mounted) return;
      setState(() => _pendingImages.add(dataUrl));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选图失败：$e')),
      );
    }
  }

  /// 按扩展名猜 MIME。选图后拼 data URL 必须带正确的 image/* 类型，
  /// 否则部分网关会拒绝（不接受 application/octet-stream）。
  static String _mimeOf(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.heic')) return 'image/heic';
    return 'image/jpeg';
  }

  /// data URL → 原始字节（给 MemoryImage 画缩略图）。
  ///
  /// 【为什么不用 base64Decode 全串解】
  ///   data URL 前缀 `data:image/jpeg;base64,` 不是 base64 内容，
  ///   必须从 `;base64,` 之后开始解码，否则 FormatException。
  static Uint8List _decodeImageBytes(String dataUrl) {
    final idx = dataUrl.indexOf(';base64,');
    final payload = idx >= 0 ? dataUrl.substring(idx + 8) : dataUrl;
    try {
      return base64Decode(payload);
    } catch (_) {
      return Uint8List(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final messages = c.messages;

    return Scaffold(
      backgroundColor: AColors.paper,
      extendBodyBehindAppBar: true,
      appBar: RikkaChatTopBar(
        title: widget.title,
        subtitle: _subtitleWithUsage(c),
        mode: widget.mode,
        legacyUi: widget.legacyUi,
        onBack: widget.onBack ?? () {},
        onClickTitle: widget.onClickTitle ?? () {},
        onOpenMenu: widget.onOpenMenu ?? () {},
        onNewChat: widget.onNewChat,
      ),
      body: Stack(
        children: [
          if (widget.background != null)
            Positioned.fill(child: widget.background!),
          Column(
            children: [
              Expanded(
                child: messages.isEmpty
                    ? _emptyState()
                    // ============================================================
                    // 顶部渐隐（抄袭原版 AgentChatMessages.kt:110-128 的规格）
                    // ============================================================
                    //
                    // 【主人反馈】「顶部的状态栏你做的不错，是透明的消息可以透过去，
                    //   但是你忘记做原版的淡出了，导致视觉冲突」
                    //
                    // 【原版的实现（ChatList.kt:194-209 → AgentChatMessages.kt）】
                    //   graphicsLayer { compositingStrategy = Offscreen }
                    //   drawRect(brush, size = Size(w, fadeHeight), blendMode = DstIn)
                    //   brush = verticalGradient(
                    //       0f   → Color.Transparent,
                    //       0.6f → Color.Black.copy(alpha = 0.15f),
                    //       1f   → Color.Black,
                    //       startY = 0f, endY = fadeHeight)
                    //
                    // 【为什么用 DstIn 掩码而不是盖一层渐变背景色】
                    //   盖背景色会把**背景图**也一起糊掉（我们有 background 层）；
                    //   DstIn 是「按渐变的 alpha 擦除内容自身的 alpha」，
                    //   内容渐隐但背景完整保留 —— 这才是对的做法。
                    //
                    // 【Flutter 的等价写法】
                    //   ShaderMask + BlendMode.dstIn 完全等价于 Compose 的
                    //   Offscreen + drawRect(DstIn)。
                    //   关键：渐变只在顶部 fadeHeight 内变化，之后必须**全不透明**，
                    //   否则整片内容都会变淡。所以 stops 要按比例算出来：
                    //     f = fadeHeight / 总高度
                    //     stops = [0, f*0.6, f, 1]
                    //     colors = [透明, 15%黑, 全黑, 全黑]
                    : _TopFade(
                        // fadeHeight = 状态栏 + 标题栏高度，正好等于列表 padding.top
                        height: kToolbarHeight +
                            MediaQuery.of(context).padding.top,
                        child: ListView.builder(
                          controller: _scroll,
                          padding: EdgeInsets.only(
                            top: kToolbarHeight +
                                MediaQuery.of(context).padding.top +
                                8,
                            bottom: 8,
                            left: 12,
                            right: 12,
                          ),
                          itemCount: messages.length,
                          itemBuilder: (_, i) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _MessageRow(
                              msg: messages[i],
                              legacyUi: widget.legacyUi,
                              controller: c,
                              onRetry: c.phase == ChatPhase.error
                                  ? c.retry
                                  : null,
                              onEditMessage: (m) => _editMessage(m),
                            ),
                          ),
                        ),
                      ),
              ),
              AgentComposer(
                controller: _inputCtrl,
                modelName: c.config.model,
                reasoningLabel: widget.reasoningLabel,
                busy: c.isBusy,
                attachments: [
                  for (var i = 0; i < _pendingImages.length; i++)
                    ComposerAttachment(
                      id: '$i',
                      label: '图片 ${i + 1}',
                      isImage: true,
                      thumb: MemoryImage(
                        _decodeImageBytes(_pendingImages[i]),
                      ),
                    ),
                ],
                onRemoveAttachment: (i) {
                  if (i < 0 || i >= _pendingImages.length) return;
                  setState(() => _pendingImages.removeAt(i));
                },
                onSend: _send,
                onStop: c.stop,
                onAttach: _pickImage,
                onPickModel: widget.onPickModel ?? () {},
                onPickReasoning: widget.onPickReasoning ?? () {},
              ),
            ],
          ),
          // 「回到底部」浮动按钮。
          // 【为什么需要】
          //   上滑之后我们暂停了自动跟随，用户可能离底部很远；
          //   这是恢复吸附的唯一入口之一（另一个是手动滑回底部）。
          if (!_stickBottom && messages.isNotEmpty)
            Positioned(
              right: 16,
              bottom: 96,
              child: _BackToBottom(onTap: _jumpToBottom),
            ),
        ],
      ),
    );
  }

  /// 顶栏副标题 + token 统计。
  ///
  /// 【为什么不再「没有 usage 就不显示」】
  ///   主人反馈「对话结尾也没有 token 总结」。原因是：
  ///   `stream_options.include_usage` 不是所有中转站都实现 ——
  ///   很多站直接忽略它，于是 lastUsage 恒为 null，界面什么都不显示。
  ///
  ///   现在的策略：
  ///     1. 有真实 usage → 显示真实 prompt/completion（带 · 分隔）
  ///     2. 没有真实 usage → 按消息字符数估算，并标注「≈」表示估算值
  ///   这样无论渠道支不支持 usage，用户总能看到一个量级。
  ///
  /// 【为什么估算系数是 1.6 / 2.2】
  ///   中文约 1 字 ≈ 1.6 token（含标点与 BPE 合并差异），
  ///   英文约 4 字符 ≈ 1 token。这里的 2.2 是偏保守的上取，
  ///   宁可高估一点也别让用户以为「消耗比实际少」。
  String _subtitleWithUsage(ChatController c) {
    final u = c.lastUsage;
    if (u != null && (u.promptTokens > 0 || u.completionTokens > 0)) {
      return '${widget.subtitle}  ·  ↑${u.promptTokens} ↓${u.completionTokens}';
    }

    // 兜底估算：整段会话的字符数
    var chars = 0;
    for (final m in c.messages) {
      chars += m.text.length;
    }
    if (chars == 0) return widget.subtitle;
    final est = (chars * 1.6 / 1000);
    final label = est < 1
        ? '${(chars * 1.6).round()}'
        : '${est.toStringAsFixed(1)}k';
    return '${widget.subtitle}  ·  ≈$label tokens';
  }

  Widget _emptyState() {
    return Padding(
      padding: EdgeInsets.only(
        top: kToolbarHeight + MediaQuery.of(context).padding.top,
      ),
      child: const QEmpty(
        icon: Icons.chat_bubble_outline,
        text: '开始对话吧\n输入任意问题，AI 会流式回复',
      ),
    );
  }
}

/// 一条消息行。
class _MessageRow extends StatelessWidget {
  const _MessageRow({
    required this.msg,
    required this.legacyUi,
    required this.controller,
    this.onRetry,
    this.onEditMessage,
  });

  final ChatMessage msg;
  final bool legacyUi;
  final ChatController controller;
  final VoidCallback? onRetry;

  /// 弹编辑框（编辑用户消息）。
  final void Function(ChatMessage msg)? onEditMessage;

  /// 分支数（从 controller 查）。
  int get branchCount => controller.branchCountOf(msg.id);

  @override
  Widget build(BuildContext context) {
    final isUser = msg.isUser;
    final maxWidth = MediaQuery.of(context).size.width * (isUser ? 0.85 : 0.92);

    // 正文先剥协议信封，再判断是否有内容可画。
    //
    // 【为什么不直接用 msg.text.trim().isNotEmpty 判断】
    //   整条消息可能全是工具信封（比如一次纯工具调用），
    //   剥完是空字符串。若用原始文本判断非空，就会渲染一个
    //   只有模型名、正文空白的空壳，观感像卡住了。
    final cleanText = isUser ? msg.text : stripProtocolWrappers(msg.text);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 思考区（有才显示）
        if (msg.reasoning.trim().isNotEmpty) ...[
          _ReasoningBlock(
            text: msg.reasoning,
            streaming: msg.hasStreamingReasoning,
            // 真实时间从数据层拿，不再让 State 自己 DateTime.now()
            startedAt: msg.message.reasoningStartedAt,
            finishedElapsedMs: msg.hasStreamingReasoning
                ? null
                : msg.message.reasoningElapsedMs,
          ),
          const SizedBox(height: 8),
        ],
        // 图片
        if (msg.message.parts.whereType<ImagePart>().isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final img in msg.message.parts.whereType<ImagePart>())
                RikkaImageTile(
                  imageProvider: MemoryImage(_decodeBase64(img.url)),
                  onTap: () {},
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        // 正文（Markdown）
        //
        // 【必须先过 stripProtocolWrappers】
        //   后端会把工具执行结果信封（tool_result / file-diff / CDATA）
        //   直接塞进助手正文。不清洗就原样渲染，用户看到的就是一屏 XML。
        //   清洗放在渲染前而不是数据层，理由与 Kotlin 原版一致：
        //   数据层要保留原始文本给模型看，只有展示时才需要人话。
        if (cleanText.isNotEmpty) MarkdownBody(data: cleanText),
        // 流式呼吸点
        if (msg.streaming) ...[
          const SizedBox(height: 4),
          BreathingDots(color: ChatMuted, dotSize: 5),
        ],
        // 错误 + 重试
        if (msg.errorText != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: QSpace.md,
              vertical: QSpace.sm,
            ),
            decoration: BoxDecoration(
              color: AColors.dangerSoft,
              borderRadius: BorderRadius.circular(QRadius.chip),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline,
                        size: 14, color: AColors.danger),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        msg.errorText!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: AColors.danger,
                        ),
                      ),
                    ),
                  ],
                ),
                if (onRetry != null) ...[
                  const SizedBox(height: QSpace.sm),
                  GestureDetector(
                    onTap: onRetry,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AColors.danger,
                        borderRadius: BorderRadius.circular(QRadius.pill),
                      ),
                      child: const Text(
                        '重试',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );

    final bubbleColor = msg.errorText != null
        ? AColors.dangerSoft
        : AColors.accent;

    // ============================================================
    // 【为什么 AI 消息不套气泡】
    //   原版（RikkaHub / 一代 Kotlin）里，助手回复是「无容器」的：
    //   正文直接在页面底色上全宽平铺，只有用户消息才是右侧气泡。
    //   原因很实际：
    //     · AI 会输出表格/代码块/公式，这些自带底色容器，
    //       再套一层气泡 → 双层底色 + 双层圆角，观感脏且挤压宽度；
    //     · 气泡限宽 92% 会让表格横向滚动区变窄，列一多体验崩；
    //     · 长回答被「一张大气泡」包住，视觉上像一大块色块，很闷。
    //   所以这里按原版：AI = 无容器平铺，User = 右对齐气泡。
    // ============================================================

    if (!isUser) {
      // ---------------- 助手消息：全宽平铺 ----------------
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 顶部：模型标识行（头像 + 名字），比气泡更轻盈
            if (!legacyUi && msg.text.trim().isNotEmpty) ...[
              _ModelHeader(model: msg.message.model),
              const SizedBox(height: 6),
            ],
            content,
            // ---- 操作栏 + 用量统计（仅成功的助手消息）----
            //
            // 【为什么流式中不显示】
            //   流式回复的 token 数还没定，操作也不该在生成期间被点。
            if (!msg.streaming && msg.errorText == null) ...[
              const SizedBox(height: 4),
              MessageActionRow(
                onCopy: cleanText.isEmpty
                    ? null
                    : () => Clipboard.setData(ClipboardData(text: cleanText)),
                onRegenerate: () => controller.regenerate(),
                branchCount: branchCount,
                onBranchChange: (i) => controller.selectBranch(msg.id, i),
                // 助手消息不给编辑（一代同样仅用户消息可编辑）
                onDelete: () => controller.deleteMessage(msg.id, withPair: false),
              ),
              if (NerdStats.fromMessage(msg.message).hasAnyData) ...[
                const SizedBox(height: 2),
                NerdLine(stats: NerdStats.fromMessage(msg.message)),
              ],
            ],
          ],
        ),
      );
    }

    // ---------------- 用户消息：右对齐气泡 ----------------
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: RikkaBubble(
                  isUser: true,
                  color: bubbleColor,
                  child: content,
                ),
              ),
            ),
          ],
        ),
        // 用户消息操作栏：编辑 / 复制 / 删除（一代同样只在用户消息给编辑）
        if (!msg.streaming && msg.errorText == null)
          MessageActionRow(
            onCopy: cleanText.isEmpty
                ? null
                : () => Clipboard.setData(ClipboardData(text: cleanText)),
            onEdit: onEditMessage == null ? null : () => onEditMessage!(msg),
            onDelete: () => controller.deleteMessage(msg.id),
          ),
      ],
    );
  }

  static Uint8List _decodeBase64(String dataUrl) {
    // data:image/png;base64,xxx → bytes
    var s = dataUrl;
    final idx = s.indexOf(';base64,');
    if (idx >= 0) s = s.substring(idx + 8);
    try {
      return const Base64Codec().decode(s);
    } catch (_) {
      return Uint8List(0);
    }
  }
}

/// 助手消息顶部的模型标识行。
///
/// 【为什么不做成大气泡的头像】
///   原版 AI 消息无容器，所以这里只是一行「小图标 + 模型名」，
///   字号 11.5、颜色 muted，视觉上退到背景里，不抢正文注意力。
///   图标复用 AutoModelLogo（55 个品牌图标 + 文字头像兜底），
///   所以 DeepSeek / Gemini / Claude 都能自动显示对应 logo。
class _ModelHeader extends StatelessWidget {
  const _ModelHeader({this.model});

  final String? model;

  @override
  Widget build(BuildContext context) {
    final name = (model == null || model!.trim().isEmpty)
        ? 'AI'
        : model!.trim();
    return Padding(
      padding: const EdgeInsets.only(left: 1),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AutoModelLogo(name: name, size: 15),
          const SizedBox(width: 5),
          Text(
            name,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.2,
              fontWeight: FontWeight.w500,
              color: AColors.muted.withValues(alpha: 0.85),
            ),
          ),
        ],
      ),
    );
  }
}

/// 思考区（小气泡 + 内部滚动 + 可展开）。
///
/// 【完全对照一代 Kotlin 原版的真值，不靠猜】
///   原版真源码在两处：
///   · ui/ChainOfThought.kt      —— 外层 Card(16dp 圆角) + 顶部可点控制条
///   · ui/ChatSteps.kt:102-272   —— ReasoningStep 的三态机与内部滚动
///
///   三态（ChatSteps.kt:57 ReasoningCardState）：
///     Collapsed —— 只剩顶栏一行（小气泡）
///     Preview   —— 流式中：heightIn(max = 100.dp) + verticalScroll + 上下渐隐
///     Expanded  —— 用户点开：完整摊平，不再限高
///
///   ChatSteps.kt:229-232 原文（预览态）：
///       .heightIn(max = 100.dp)
///       .verticalScroll(scrollState)
///   ChatSteps.kt:151-162 原文（跟随滚动，key 是**正文文本 + streaming 两个**）：
///       LaunchedEffect(part.text, streaming) {
///           if (streaming) { …; scrollState.animateScrollTo(scrollState.maxValue) }
///           else if (state == Preview) { state = Collapsed }
///       }
///   ⚠ key 里必须带正文文本：只写 streaming 的话它在整个思考期间恒为 true、
///     从不变化，effect 只跑一次，气泡就卡住不跟内容走了（原版注释专门记了这个回归）。
///
///   ChatSteps.kt:164-200 原文（时长）：
///     标题恒为「深度思考 X 秒」，流式中显示实时秒数，每 50ms 重算。
///     但 durationMs 的读取被关在 label lambda 里 —— 否则每 50ms 一变就
///     整个组件重组，等于把下面的 Markdown 子树 3600 次全量重解析。
///     这里等价做法：时长单独放 ValueNotifier，只有那一个 Text 订阅重建。
///
///   ChatSteps.kt:211-233 原文（渐隐）：preview 态套一层 verticalGradient 的
///     DstIn 遮罩，上下各 64px 渐隐，让「还有内容在下面」看得出来。
class _ReasoningBlock extends StatefulWidget {
  const _ReasoningBlock({
    required this.text,
    required this.streaming,
    this.startedAt,
    this.finishedElapsedMs,
  });

  final String text;
  final bool streaming;

  /// 数据层记录的第一段思考开始时刻（ReasoningPart.createdAt）。
  ///
  /// 【为什么必须从外面传进来】
  ///   旧实现在 State 里 `_startAt = DateTime.now()`：
  ///   切会话时 Widget 复用、streaming 已是 false，
  ///   initState 不会走「新一轮」分支 → _startAt 永远是此刻
  ///   → 显示「深度思考 0.0 秒」。真实时间一直在数据里。
  final DateTime? startedAt;

  /// 已结束时的总耗时（毫秒，由 UIMessage.reasoningElapsedMs 算好）。
  final int? finishedElapsedMs;

  @override
  State<_ReasoningBlock> createState() => _ReasoningBlockState();
}

/// 思考气泡的三种形态（对应原版 ReasoningCardState）。
enum _ReasonState {
  /// 收起：只有顶栏，就是那个「小气泡」。
  collapsed,

  /// 预览：流式中，限高 100dp、内部可滚、上下渐隐、自动跟到底。
  preview,

  /// 展开：用户手动点开，完整显示。
  expanded,
}

class _ReasoningBlockState extends State<_ReasoningBlock> {
  /// 当前形态。
  ///
  /// 【为什么初始给 preview 而不是 collapsed】
  ///   主人反馈「思考过程明明是默认展开」—— 原版流式期间就是 preview：
  ///   高度撑到 100dp 把过程摊给用户看，同时正文继续滚。
  ///   真正「收起」发生在思考结束那一刻（下面的 didUpdateWidget）。
  late _ReasonState _state =
      widget.streaming ? _ReasonState.preview : _ReasonState.collapsed;

  /// 用户是否手动干预过。
  ///   干预过就不再自动改形态，否则会出现「我刚点开它自己又收回去」。
  bool _userTouched = false;

  /// 预览区的滚动控制器（对应原版 rememberScrollState）。
  final _inner = ScrollController();

  /// 思考开始/结束时刻（对应原版 createdAt → finishedAt）。
  ///
  /// 【为什么不再本地 DateTime.now()】
  ///   见 widget.startedAt 注释：切会话复用 State 时必然算成 0 秒。
  ///   现在优先用数据层的真实时间，只有数据缺失才回落到现在。
  DateTime? _startAt;

  /// 已结束时的总耗时（毫秒）。null 表示仍在计时。
  int? _finishedMs;

  /// 时长（毫秒），单独用 ValueNotifier 承载。
  ///   见类注释：这样 50ms 一次的重算只重建那一个 Text，
  ///   不会连带把下面的 Markdown 子树全量重解析。
  final _elapsedMs = ValueNotifier<int>(0);
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _syncFromData();
    if (widget.streaming) {
      _startTicker();
    } else {
      _stopTicker();
    }
  }

  /// 从 widget 传入的数据层时间同步本地计时状态。
  void _syncFromData() {
    _startAt = widget.startedAt ?? _startAt ?? DateTime.now();
    _finishedMs = widget.finishedElapsedMs;
    if (_finishedMs != null) {
      _elapsedMs.value = _finishedMs!;
    } else if (widget.streaming) {
      final ms = DateTime.now().difference(_startAt!).inMilliseconds;
      _elapsedMs.value = ms < 0 ? 0 : ms;
    }
  }

  void _startTicker() {
    _finishedMs = null;
    _startAt ??= DateTime.now();
    final ms = DateTime.now().difference(_startAt!).inMilliseconds;
    _elapsedMs.value = ms < 0 ? 0 : ms;
    _ticker?.cancel();
    // 原版 50ms；这里 100ms 足够肉眼连续，且少一半重建。
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      final start = _startAt;
      if (start == null) return;
      _elapsedMs.value = DateTime.now().difference(start).inMilliseconds;
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
    // 优先用数据层算好的总时长；没有就用 startAt 和此刻差
    final fixed = widget.finishedElapsedMs ?? _finishedMs;
    if (fixed != null) {
      _finishedMs = fixed;
      _elapsedMs.value = fixed;
      return;
    }
    final start = _startAt;
    if (start == null) {
      _elapsedMs.value = 0;
      return;
    }
    final ms = DateTime.now().difference(start).inMilliseconds;
    _finishedMs = ms < 0 ? 0 : ms;
    _elapsedMs.value = _finishedMs!;
  }

  @override
  void didUpdateWidget(covariant _ReasoningBlock oldWidget) {
    super.didUpdateWidget(oldWidget);

    // 数据层时间变了（换消息 / 新一段思考）→ 同步
    if (oldWidget.startedAt != widget.startedAt ||
        oldWidget.finishedElapsedMs != widget.finishedElapsedMs) {
      _syncFromData();
    }

    // ① 思考结束 → 自动收起。
    //
    // 【为什么这里必须无视 _userTouched】
    //   主人反馈「展开之后不会自动缩小」。旧代码是：
    //       if (!_userTouched && _state == preview) → collapsed
    //   用户一旦点开过（_userTouched=true），思考结束后就永远停在
    //   展开态，气泡占满整屏。
    //   一代 ChatSteps.kt:159 的条件只有 `state == Preview → Collapsed`，
    //   **没有 _userTouched 这一层**。用户的干预只该影响「是否自动进
    //   Preview」（流式中），不该阻止「结束后收起来」。
    //
    //   现在的规则：
    //     · expanded（用户点开的）→ 结束后也收起
    //     · preview（自动的）      → 结束后收起
    //     · collapsed（已收起）    → 不动
    if (oldWidget.streaming && !widget.streaming) {
      _stopTicker();
      if (_state != _ReasonState.collapsed) {
        setState(() => _state = _ReasonState.collapsed);
      }
      // 新的一轮到来时可以重新自动展开
      _userTouched = false;
      return;
    }

    // ② 新一轮思考开始 → 重置回 preview（用户干预标记也重置）
    if (!oldWidget.streaming && widget.streaming) {
      _startAt = widget.startedAt ?? DateTime.now();
      _userTouched = false;
      _startTicker();
      setState(() => _state = _ReasonState.preview);
      _followLatest();
      return;
    }

    // ③ 正文变长 → 跟着滚到底
    //    原版 LaunchedEffect 的 key 是 (part.text, streaming)，
    //    文本一变 effect 就重启并 animateScrollTo(maxValue)。
    if (widget.streaming && widget.text != oldWidget.text) {
      // 流式中：除非用户手动展开，否则保持 preview
      if (!_userTouched && _state != _ReasonState.expanded) {
        if (_state != _ReasonState.preview) {
          setState(() => _state = _ReasonState.preview);
        }
      }
      _followLatest();
    }
  }

  /// 把预览区滚到最底（下一帧执行，避免布局还没完成）。
  void _followLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_inner.hasClients) return;
      _inner.jumpTo(_inner.position.maxScrollExtent);
    });
  }

  /// 顶栏点击：展开 / 收起。
  ///
  /// 对应原版 ChainOfThoughtStepContent 的 onExpandedChange：
  ///   collapsed → expanded（流式中也直接给 expanded，不再限高）
  ///   其它      → collapsed
  void _toggle() {
    setState(() {
      _userTouched = true;
      if (_state == _ReasonState.collapsed) {
        _state = _ReasonState.expanded;
      } else {
        _state = _ReasonState.collapsed;
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _elapsedMs.dispose();
    _inner.dispose();
    super.dispose();
  }

  String _fmt(int ms) {
    final s = (ms / 1000);
    return s < 10 ? s.toStringAsFixed(1) : s.round().toString();
  }

  @override
  Widget build(BuildContext context) {
    final expandedOrPreview = _state != _ReasonState.collapsed;
    final preview = _state == _ReasonState.preview;

    // 【小气泡】
    //   收起态只用内容宽度（Row 是 min），看上去就是一颗小胶囊；
    //   展开/预览态才铺满，否则长文本会被挤成一条竖排细线。
    final bubble = Container(
      decoration: BoxDecoration(
        // 原版 Card containerColor = surfaceContainerHigh；这里用我们的 surfaceAlt。
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(16),
      ),
      child: AnimatedSize(
        // 【这是原版 animateContentSize(spring(stiffness = 400f)) 的等价物】
        //   ChainOfThought.kt:88 原文：
        //     .animateContentSize(animationSpec = spring(stiffness = 400f))
        //
        //   Flutter 没有 spring(DampingRatio…) 的直给版本，但
        //   AnimatedSize + Curves.easeOutBack 能复现同样的"弹一下再收"的手感：
        //     · easeOutBack 尾部轻微过冲，正是 stiffness 400 的观感
        //     · 260ms 与原版 spring 的视觉时长接近（太快显得生硬，太慢拖沓）
        //
        //   ⚠ 必须包在 Column **外面**：AnimatedSize 动画的是"自身尺寸变化"，
        //     如果只包内容区，高度变化时外壳（圆角/底色）不会跟着长，
        //     会出现内容溢出圆角的裂痕。包最外层才让整颗气泡一起长大/收缩。
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        alignment: Alignment.topCenter,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ---------------- 顶栏（可点） ----------------
          InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize:
                    expandedOrPreview ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  // 左侧图标区（原版 24dp 区 + 16dp 图标）
                  SizedBox(
                    width: 18,
                    child: widget.streaming
                        ? ReasoningBreathingDot(
                            size: 6,
                            color: AColors.violet,
                          )
                        : Icon(
                            Icons.lightbulb_outline,
                            size: 15,
                            color: AColors.violet,
                          ),
                  ),
                  const SizedBox(width: 6),
                  // 标题：流式中「思考中 3.2 秒」，结束后「深度思考 12 秒」
                  // ⚠ 时长走 ValueListenableBuilder，只有这一个 Text 重建。
                  ValueListenableBuilder<int>(
                    valueListenable: _elapsedMs,
                    builder: (_, ms, __) {
                      final label = widget.streaming
                          ? '思考中 ${_fmt(ms)} 秒'
                          : '深度思考 ${_fmt(ms)} 秒';
                      return Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.2,
                          fontWeight: FontWeight.w500,
                          color: AColors.violet,
                        ),
                      );
                    },
                  ),
                  if (expandedOrPreview)
                    const Spacer()
                  else
                    const SizedBox(width: 4),
                  // 右侧箭头（原版 ExpandLess / ExpandMore，16dp）
                  Icon(
                    expandedOrPreview ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: AColors.muted,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 内容 ----------------
          if (expandedOrPreview)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: preview
                  // Preview：限高 100dp（原版 ChatSteps.kt:230）+ 内部滚动
                  //          + 上下 64px 渐隐（原版 :214-228）
                  ? ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (rect) {
                        const fade = 64.0;
                        final h = rect.height <= 0 ? 1.0 : rect.height;
                        return LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: const [
                            Color(0x00000000),
                            Color(0xFF000000),
                            Color(0xFF000000),
                            Color(0x00000000),
                          ],
                          stops: [
                            0.0,
                            (fade / h).clamp(0.0, 1.0),
                            (1.0 - fade / h).clamp(0.0, 1.0),
                            1.0,
                          ],
                        ).createShader(rect);
                      },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 100),
                        child: SingleChildScrollView(
                          controller: _inner,
                          physics: const ClampingScrollPhysics(),
                          child: _body(selectable: false),
                        ),
                      ),
                    )
                  // Expanded：完整摊平，随外层列表一起滚
                   : _body(selectable: true),
             ),
        ],
        ),
      ),
    );

    // 收起态（小气泡）靠 Align 让它贴左而不是拉满整行。
    return Align(alignment: Alignment.centerLeft, child: bubble);
  }

  /// 正文。思考内容也是 markdown（原版走 AgentMarkdownBlock），
  /// 这里复用同一个 MarkdownBody，字体略小、颜色偏 muted。
  Widget _body({required bool selectable}) {
    return DefaultTextStyle.merge(
      style: TextStyle(fontSize: 12, height: 1.55, color: AColors.muted),
      child: MarkdownBody(data: widget.text.trim(), selectable: selectable),
    );
  }
}

/// 顶部渐隐遮罩。
///
/// 完全按原版 AgentChatMessages.kt:110-128 的规格实现：
///   0f   → Transparent
///   0.6f → Black alpha 0.15
///   1f   → Black
///   只作用于顶部 [height] 高度，其余区域全不透明。
///
/// 【为什么用 ShaderMask + dstIn】
///   这是 Compose `CompositingStrategy.Offscreen + drawRect(DstIn)` 的等价物：
///   用渐变的 **alpha** 去裁剪子内容自身的 alpha，
///   不引入新的不透明颜色。
///
///   ⚠ 不能用「盖一层表面色渐变」的土办法：
///     那样会把背景图也糊掉（我们有 widget.background 层），
///     而且主题切换时渐变色会跟背景色对不上，出现一条脏边。
class _TopFade extends StatelessWidget {
  const _TopFade({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final total = constraints.maxHeight;
        // f = 渐隐区占整体高度的比例。
        // 必须 clamp，否则当内容比 fadeHeight 还矮时
        //（比如只有一条消息）stops 会跑到 1 以外，Flutter 直接报错。
        final f = total <= 0 ? 0.0 : (height / total).clamp(0.0, 1.0);

        return ShaderMask(
          // dstIn：保留子内容的形状，用 shader 的 alpha 决定可见度
          blendMode: BlendMode.dstIn,
          // 渐变沿 Y 轴：顶部透明 → 到 fadeHeight 处完全不透明
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [
              Color(0x00000000), // 0f   完全透明
              Color(0x26000000), // 0.6f 15% 黑（0x26 = 38 ≈ 255*0.15）
              Color(0xFF000000), // 1f   完全不透明
              Color(0xFF000000), // 渐隐区之后保持完全不透明
            ],
            // 关键：把原版的绝对像素比例换算成整体比例
            stops: [
              0.0,
              f * 0.6,
              f,
              1.0,
            ],
          ).createShader(rect),
          child: child,
        );
      },
    );
  }
}

/// 「回到底部」悬浮按钮。
///
/// 【为什么自绘而不是 FloatingActionButton】
///   FAB 有 56dp 最小尺寸 + 一圈阴影 + 强调色，在这个界面里太抢眼
///   （原版这里是一个很轻的小圆钮）。这里做 34dp 圆钮，
///   底色 surfaceAlt、1dp 描边、图标 muted，和主题风格一致。
class _BackToBottom extends StatelessWidget {
  const _BackToBottom({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: AColors.surfaceAlt,
            shape: BoxShape.circle,
            border: Border.all(color: AColors.lineSoft, width: 1),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 20,
            color: AColors.muted,
          ),
        ),
      ),
    );
  }
}

/// 助手头像。
class _Avatar extends StatelessWidget {
  const _Avatar({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final initial =
        name.trim().isEmpty ? 'A' : name.trim().characters.first.toUpperCase();
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: AColors.accentSoft,
        borderRadius: BorderRadius.circular(7),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AColors.accent,
        ),
      ),
    );
  }
}

/// 呼吸点（思考区用）。
///
/// ⚠ 名字不能叫 BreathingDot —— chain_of_thought.dart 已有同名类，
/// 两处被同一文件 import 时会冲突。
class ReasoningBreathingDot extends StatefulWidget {
  const ReasoningBreathingDot({
    super.key,
    this.size = 6,
    this.color = const Color(0xFF5267E8),
  });

  final double size;
  final Color color;

  @override
  State<ReasoningBreathingDot> createState() => _ReasoningBreathingDotState();
}

class _ReasoningBreathingDotState extends State<ReasoningBreathingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.35 + _c.value * 0.65),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}