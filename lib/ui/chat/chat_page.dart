// 对话页主界面。把顶栏 / 消息列表 / 思考区 / 输入区组装成完整屏幕。
//
// 这是**唯一平移**的页面（主人明确要求）；其余页面走新设计，不照搬。
//
// 【消息流排版规则】——对齐 Android ChatActivity 的实际布局：
//   · 用户消息：靠右，气泡色 = accent（主色），最大宽 85%
//   · 助手消息：靠左，气泡色 = surface，最大宽 92%（Markdown 长文需要更宽）
//   · 系统 / 错误提示：居中、无气泡、faint 色小字
//   · 消息之间垂直间距 10dp
//   · 助手消息左上有 24dp 头像位（模型 LOGO），用户消息右侧不占位
//     —— 这是新版 UI 做法，旧款 legacyUi 不显示头像
//   · 思考区（ChainOfThought）作为助手消息内部的第一块内容，
//     在正文上方，不单独占一条消息
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import 'bubble.dart';
import 'chain_of_thought.dart';
import 'composer.dart';
import 'markdown_body.dart';
import 'top_bar.dart';

/// 一条消息的展示模型（UI 层用，与业务模型解耦）。
class ChatMessageVM {
  const ChatMessageVM({
    required this.id,
    required this.isUser,
    required this.text,
    this.cotSteps = const [],
    this.attachments = const [],
    this.imageProviders = const [],
    this.generatingPrompt,
    this.streaming = false,
    this.error = false,
    this.timestamp,
    this.modelName,
  });

  final String id;
  final bool isUser;
  final String text;
  final List<CotStep> cotSteps;
  final List<String> attachments;
  final List<ImageProvider> imageProviders;

  /// 非空表示正在生图，显示占位卡。
  final String? generatingPrompt;

  /// 正在流式输出：正文末尾加光标 / 呼吸点。
  final bool streaming;

  /// 错误消息：用 danger 色。
  final bool error;
  final DateTime? timestamp;
  final String? modelName;
}

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.title,
    required this.subtitle,
    required this.mode,
    required this.legacyUi,
    required this.messages,
    required this.composerController,
    required this.busy,
    required this.modelName,
    required this.reasoningLabel,
    required this.onSend,
    required this.onStop,
    required this.onAttach,
    required this.onPickModel,
    required this.onPickReasoning,
    required this.onBack,
    required this.onClickTitle,
    required this.onOpenMenu,
    this.onNewChat,
    this.composerAttachments = const [],
    this.onRemoveAttachment,
    this.onOpenLocator,
    this.onSendWithoutAnswer,
    this.clearFocusSignal = 0,
    this.background,
  });

  final String title;
  final String subtitle;
  final SessionMode mode;
  final bool legacyUi;
  final List<ChatMessageVM> messages;
  final TextEditingController composerController;
  final bool busy;
  final String modelName;
  final String reasoningLabel;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onAttach;
  final VoidCallback onPickModel;
  final VoidCallback onPickReasoning;
  final VoidCallback onBack;
  final VoidCallback onClickTitle;
  final VoidCallback onOpenMenu;
  final VoidCallback? onNewChat;
  final List<ComposerAttachment> composerAttachments;
  final void Function(int index)? onRemoveAttachment;
  final VoidCallback? onOpenLocator;
  final VoidCallback? onSendWithoutAnswer;
  final int clearFocusSignal;

  /// 聊天背景（纯色 / 图片 / 视频首帧）。
  final Widget? background;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 新消息到达：滚到底（对应 ChatActivity 的自动滚动到最新）
    if (oldWidget.messages.length != widget.messages.length) {
      _scrollToBottomSoon();
    }
  }

  void _scrollToBottomSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 背景：有自定义背景就铺它，否则用 Paper
      backgroundColor: AColors.paper,
      extendBodyBehindAppBar: true,
      appBar: RikkaChatTopBar(
        title: widget.title,
        subtitle: widget.subtitle,
        mode: widget.mode,
        legacyUi: widget.legacyUi,
        onBack: widget.onBack,
        onClickTitle: widget.onClickTitle,
        onOpenMenu: widget.onOpenMenu,
        onNewChat: widget.onNewChat,
      ),
      body: Stack(
        children: [
          if (widget.background != null)
            Positioned.fill(child: widget.background!),
          Column(
            children: [
              Expanded(
                child: ListView.builder(
                  controller: _scroll,
                  padding: EdgeInsets.only(
                    top: kToolbarHeight + MediaQuery.of(context).padding.top + 8,
                    bottom: 8,
                    left: 12,
                    right: 12,
                  ),
                  itemCount: widget.messages.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _MessageRow(
                      message: widget.messages[i],
                      legacyUi: widget.legacyUi,
                    ),
                  ),
                ),
              ),
              AgentComposer(
                controller: widget.composerController,
                modelName: widget.modelName,
                reasoningLabel: widget.reasoningLabel,
                busy: widget.busy,
                onSend: widget.onSend,
                onStop: widget.onStop,
                onAttach: widget.onAttach,
                onPickModel: widget.onPickModel,
                onPickReasoning: widget.onPickReasoning,
                attachments: widget.composerAttachments,
                onRemoveAttachment: widget.onRemoveAttachment,
                onOpenLocator: widget.onOpenLocator,
                onSendWithoutAnswer: widget.onSendWithoutAnswer,
                clearFocusSignal: widget.clearFocusSignal,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 单条消息行：决定左右对齐、气泡色、最大宽。
class _MessageRow extends StatelessWidget {
  const _MessageRow({required this.message, required this.legacyUi});

  final ChatMessageVM message;
  final bool legacyUi;

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    final maxWidth = isUser
        ? MediaQuery.of(context).size.width * 0.85
        : MediaQuery.of(context).size.width * 0.92;

    // 内容 = 思考区（若有） + 图片瓦片 + 生图占位 + 正文 + 附件胶囊
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (message.cotSteps.isNotEmpty) ...[
          ChainOfThought(steps: message.cotSteps),
          const SizedBox(height: 8),
        ],
        if (message.imageProviders.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in message.imageProviders)
                RikkaImageTile(imageProvider: p, onTap: () {}),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (message.generatingPrompt != null) ...[
          GeneratingImageCard(prompt: message.generatingPrompt!),
          const SizedBox(height: 8),
        ],
        if (message.text.trim().isNotEmpty)
          _BubbleText(text: message.text, streaming: message.streaming),
        if (message.attachments.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final a in message.attachments)
                RikkaFileChip(
                  text: a,
                  onTap: () {},
                  leading: Icon(
                    Icons.insert_drive_file_outlined,
                    size: 14,
                    color: ChatMuted,
                  ),
                ),
            ],
          ),
        ],
      ],
    );

    final bubbleColor = message.error
        ? AColors.dangerSoft
        : (isUser ? AColors.accent : AColors.surface);

    final bubble = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: RikkaBubble(
        isUser: isUser,
        color: bubbleColor,
        child: content,
      ),
    );

    // 新版 UI 才有模型 LOGO 头像位；旧款不占位，直接对齐到边。
    final showAvatar = !legacyUi && !isUser;

    return Row(
      mainAxisAlignment:
          isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showAvatar) ...[
          _ModelAvatar(name: message.modelName ?? 'AI'),
          const SizedBox(width: 8),
        ],
        Flexible(child: bubble),
      ],
    );
  }
}

/// 助手消息左侧 24dp 模型 LOGO。
class _ModelAvatar extends StatelessWidget {
  const _ModelAvatar({required this.name});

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

/// 气泡正文。走 Markdown 渲染（表格 / 代码块 / 标题 / 列表 / 行内样式全支持）。
/// 流式时末尾加呼吸点。
class _BubbleText extends StatelessWidget {
  const _BubbleText({required this.text, required this.streaming});

  final String text;
  final bool streaming;

  @override
  Widget build(BuildContext context) {
    if (!streaming) {
      return MarkdownBody(data: text);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        MarkdownBody(data: text),
        const SizedBox(height: 4),
        BreathingDots(color: ChatMuted, dotSize: 5),
      ],
    );
  }
}