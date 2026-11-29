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
import 'dart:convert' show Base64Codec;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';
import 'bubble.dart';
import 'chat_controller.dart';
import 'composer.dart';
import 'markdown_body.dart';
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

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _inputCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // 消息变多或流式增长时滚到底
    final count = widget.controller.messages.length;
    if (count != _lastCount) {
      _lastCount = count;
      _scrollToBottom();
    } else if (widget.controller.isBusy) {
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      // 流式时频繁滚动，用 jumpTo 更省
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _send() async {
    final text = _inputCtrl.text;
    if (text.trim().isEmpty || widget.controller.isBusy) return;
    _inputCtrl.clear();
    await widget.controller.send(text);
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
                    : ListView.builder(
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
                            onRetry: c.phase == ChatPhase.error
                                ? c.retry
                                : null,
                          ),
                        ),
                      ),
              ),
              AgentComposer(
                controller: _inputCtrl,
                modelName: c.config.model,
                reasoningLabel: widget.reasoningLabel,
                busy: c.isBusy,
                onSend: _send,
                onStop: c.stop,
                onAttach: () {},
                onPickModel: widget.onPickModel ?? () {},
                onPickReasoning: widget.onPickReasoning ?? () {},
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _subtitleWithUsage(ChatController c) {
    final u = c.lastUsage;
    if (u == null) return widget.subtitle;
    return '${widget.subtitle}  ·  ↑${u.promptTokens} ↓${u.completionTokens}';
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
    this.onRetry,
  });

  final ChatMessage msg;
  final bool legacyUi;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final isUser = msg.isUser;
    final maxWidth = MediaQuery.of(context).size.width * (isUser ? 0.85 : 0.92);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 思考区（有才显示）
        if (msg.reasoning.trim().isNotEmpty) ...[
          _ReasoningBlock(
            text: msg.reasoning,
            streaming: msg.hasStreamingReasoning,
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
        if (msg.text.trim().isNotEmpty)
          MarkdownBody(data: msg.text),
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
        : (isUser ? AColors.accent : AColors.surface);

    final showAvatar = !legacyUi && !isUser;

    return Row(
      mainAxisAlignment:
          isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showAvatar) ...[
          _Avatar(name: msg.message.model ?? 'AI'),
          const SizedBox(width: 8),
        ],
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: RikkaBubble(
              isUser: isUser,
              color: bubbleColor,
              child: content,
            ),
          ),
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

/// 思考区：默认折叠，点开看全文。
class _ReasoningBlock extends StatefulWidget {
  const _ReasoningBlock({required this.text, required this.streaming});

  final String text;
  final bool streaming;

  @override
  State<_ReasoningBlock> createState() => _ReasoningBlockState();
}

class _ReasoningBlockState extends State<_ReasoningBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: QSpace.md,
                vertical: QSpace.sm,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.streaming)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ReasoningBreathingDot(
                        size: 6,
                        color: AColors.violet,
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        Icons.lightbulb_outline,
                        size: 13,
                        color: AColors.violet,
                      ),
                    ),
                  Text(
                    widget.streaming ? '思考中…' : '思考过程',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: AColors.violet,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 15,
                    color: AColors.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                QSpace.md,
                0,
                QSpace.md,
                QSpace.md,
              ),
              child: Text(
                widget.text,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.55,
                  color: AColors.muted,
                ),
              ),
            ),
        ],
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