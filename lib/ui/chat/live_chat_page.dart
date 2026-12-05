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
import 'dart:io';
import 'dart:typed_data';
import 'dart:convert' show Base64Codec;
import 'dart:typed_data' show Uint8List;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'chain_of_thought.dart';
import 'chat_image_cache.dart';
import 'tool_call_step.dart';
import '../auto_model_logo.dart';
import '../design/q_design.dart';
import 'bubble.dart';
import 'chat_controller.dart';
import 'chat_tools_sheet.dart';
import 'composer.dart';
import 'markdown_body.dart';
import 'message_actions.dart';
import 'nerd_line.dart';
import 'protocol_clean.dart';
import 'stream_cursor.dart';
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

  /// 【照一代 isScrollInProgress 的等价物】
  ///   拖动/动画滚动期间置 true，跟随逻辑暂停 —— 原版靠
  ///   `state.isScrollInProgress` 判断，Flutter 用
  ///   `scroll.position.isScrollingNotifier.value` 等价。
  ///
  /// 【_stickGuard：内部滚动动作的互斥闸】
  ///   补页锚定、首次贴底这类「我们自己发起的 jumpTo」也会触发
  ///   _onScroll → 可能误改 _stickBottom / 触发跟随。原版 Compose 的
  ///   requestScrollToItem 排帧执行不受 isScrollInProgress 干扰；
  ///   Flutter 没有这个隔离，所以用 _stickGuard 手动挡一帧。
  bool _stickGuard = false;

  /// 是否做过「首次/切会话」贴底（照一代 didInitialScroll，一次性）。
  bool _didInitialScroll = false;

  /// 距底部多少像素内算「在底部」。留 32px 容差，
  /// 避免最后一行高度取整误差导致一直判定为「不在底部」。
  static const double _stickSlop = 32;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    _scroll.addListener(_onScroll);
    _lastCount = widget.controller.messages.length;
    // 【照一代 didInitialScroll 一次性贴底】
    //   非流式打开已有对话时自动跟随不生效（原版同样如此），
    //   首帧布局后绝对贴底，否则用户要手动翻几百屏。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_didInitialScroll) return;
      if (!_scroll.hasClients) return;
      _didInitialScroll = true;
      _scrollToBottom(force: true);
    });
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
      // 【照一代 didInitialScroll】切会话允许重新做一次绝对贴底
      _didInitialScroll = false;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _didInitialScroll = true;
        _scrollToBottom(force: true);
      });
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
  /// 【_stickGuard 期间不判定】：我们自己的 jumpTo（补页锚定/贴底）
  /// 产生的滚动事件不算用户滚动。
  void _onScroll() {
    if (_stickGuard || !_scroll.hasClients) return;
    final p = _scroll.position;
    final atBottom = p.pixels >= p.maxScrollExtent - _stickSlop;
    if (atBottom != _stickBottom) {
      setState(() => _stickBottom = atBottom);
    }
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    final count = widget.controller.messages.length;
    if (count != _lastCount) {
      // 消息条数变化：新消息追加或删除。
      //
      // 【照一代：只有发新消息才无条件重锚+贴底】
      //   一代 send() / floatingSend 里做 userPagedBack=false +
      //   windowStartIndex=-1 并贴底；流式增长不算「新消息」，
      //   它走下面的布局帧跟随。
      _lastCount = count;
      _stickBottom = true;
      _scrollToBottom(force: true);
    } else if (widget.controller.isBusy &&
        _stickBottom &&
        !_scroll.position.isScrollingNotifier.value) {
      // 流式增长：用户已在底部且没有拖动 → 跟到最新。
      //
      // 【照一代 :302-314 的精髓，不引入动画】
      //   原版是「布局变化帧 → requestScrollToItem(lastIndex+10)」，
      //   非动画、排下一帧测量执行、不叠加。_smoothFollow 的 120ms
      //   animateTo 会被 16ms 一次的调用反复打断重启（抖动根源），
      //   这里改成 jumpTo：每次调用都在下一帧把视口钳到绝对底部，
      //   效果与 requestScrollToItem 一致且无动画叠加。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        if (_stickGuard || !_stickBottom) return;
        if (_scroll.position.isScrollingNotifier.value) return;
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
  }

  /// 滚到底部（保留接口，内部已改为贴底钳位）。
  ///
  /// 【为什么不再 animateTo】
  ///   一代跟随全程 requestScrollToItem（无动画）+ 仅回到底部按钮
  ///   才用 animateScrollToItem。自创的 120ms 追赶动画会被流式高频
  ///   调用反复打断 → 抖动。force=true 用于首次进入/发新消息。
  void _scrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (_stickGuard) return;
      if (!force && !_stickBottom) return;
      final target = _scroll.position.maxScrollExtent;
      if (force) {
        // 首次进入 / 发新消息：绝对贴底（等价原版 scrollToItem(last, Int.MAX_VALUE)）
        _stickGuard = true;
        _scroll.jumpTo(target);
        _stickGuard = false;
        _stickBottom = true;
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  /// 用户点「回到底部」：恢复吸附并滚到底。
  ///
  /// 【照一代 onReturnToLatest 的顺序】
  ///   先让 controller 把分页窗口重锚到最新（不然最新消息还在
  ///   窗口外，滚到最后也看不到），再贴底。
  void _jumpToBottom() {
    _stickBottom = true;
    widget.controller.reanchorWindow();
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

    final images = List<String>.unmodifiable(_pendingImages);
    final sendingText = text;

    _inputCtrl.clear();
    setState(() => _pendingImages.clear());

    await widget.controller.sendWithImages(sendingText, images);

    // 【诊断对比】UI 层刚发的图片数 vs 真正发出去的 wire 图片数。
    //   主人反馈「UI 显示发出了但 AI 收不到」，肉眼看不出差在哪一层，
    //   所以直接把两个数字摆出来：
    //     UI 1 / wire 0  → 转换层丢了（代码问题）
    //     UI 1 / wire 1  → 已经发到网关，问题在模型/中转侧
    if (!mounted) return;
    final uiCount = images.length;
    final wireCount = widget.controller.lastWireImageCount;
    if (uiCount > 0) {
      final kb = (widget.controller.lastWireImageBytes / 1024).toStringAsFixed(0);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(
          '图片诊断：UI 发出 $uiCount 张 → 实际请求里 $wireCount 张'
          '（共 $kb KB）',
        ),
      ));
    }
  }

  /// 打开加号工具面板（照一代 ChatToolsSheet）。
  ///
  /// 【为什么放在 LiveChatPage 而不是 composer 里】
  ///   面板动作要碰 controller（清聊天记录/任务规划）和页面级能力
  ///   （终端页跳转），composer 只是个输入组件，不该知道这些。
  Future<void> _openToolsSheet(ChatController c) async {
    await showChatToolsSheet(
      context,
      terminalAvailable: false, // TODO(P2): proot 环境就位后接 ProotTerminal.isAvailable
      actions: ChatToolsActions(
        onPickImages: _pickImage,
        onPickFiles: _pickFile,
        onClearChat: () {
          Navigator.of(context).pop();
          c.clear();
        },
      ),
    );
  }

  /// 从系统文件选择器挑文件（file_selector 全平台）。
  ///
  /// 【现在能做什么】
  ///   选中的文件读出来以文本形式附进消息（DocumentPart 走通后
  ///   升级为独立 part）。50MB 上限照论坛附件规格。
  Future<void> _pickFile() async {
    try {
      final f = await openFile();
      if (f == null) return;
      final p = f.path;
      if (p.isEmpty || p.startsWith('blob:') || p.startsWith('http')) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('当前平台无法以文件方式发送')),
        );
        return;
      }
      final file = File(p);
      if (!await file.exists()) return;
      if (await file.length() > 50 * 1048576) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('文件超过 50MB 上限')),
        );
        return;
      }
      // 文本文件直接读进消息；二进制以文件名占位
      final text = await file.readAsString();
      final head = text.length > 2000 ? text.substring(0, 2000) : text;
      await widget.controller.sendWithImages('[文件 ${f.name}]\n$head', const []);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选择文件失败：$e')),
      );
    }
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

  // 【已移除 _decodeImageBytes / _decodeBase64】
  //   2026-12-04：图片解码统一走 ChatImageCache（带 LRU 缓存 + 实例复用），
  //   原来这两个「每次 build 都重新解码」的私有方法已无人调用。
  //   保留这行注释是为了让后来者知道它们为什么消失，而不是凭空少了代码。

  @override
  Widget build(BuildContext context) {
    // 【深色模式跟随的关键】
    //   AColors 是静态全局引用，读它不会建立任何订阅 —— 切深色后
    //   只有监听了 ThemeStore 的组件才会重建并拿到新色板。
    //   本页只监听 ChatController，不 watch 这里的话 AI 正文/思考区
    //   还拿着切主题前那次 build 的浅色 ink，深底深字直接不可见。
    //   watch 一次：ThemeStore.notifyListeners → 本页重建 → 所有
    //   AColors.getter 重新取值。
    context.watch<ThemeStore>();
    final c = widget.controller;
    // 分页窗口内的消息（长对话只渲染窗口子集，防卡顿）
    final messages = c.visibleMessages;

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
                          // 分页：窗口之前还有历史时，列表顶部给「加载更早」行
                          // （照一代 AgentChatMessages 的 __load_older__ item）
                          itemCount:
                              messages.length + (c.hasOlderMessages ? 1 : 0),
                          itemBuilder: (_, i) {
                            // index 0 = 加载更早行；消息从 1 开始错位
                            final headerOffset =
                                c.hasOlderMessages ? 1 : 0;
                            if (c.hasOlderMessages && i == 0) {
                              return _LoadOlderRow(
                                loading: c.isLoadingOlder,
                                onTap: () {
                                  // 【与一代 loadOlderPage + 二代 _stickBottom 兼容】
                                  //   补页是「头部插入」：offset 轴不变但内容变长，
                                  //   视口内条目会下移。等价原版 scrollToItem(added)：
                                  //   补页前记 pixels；补页后头部增长量 =
                                  //   新 maxScrollExtent - 旧 maxScrollExtent，
                                  //   jumpTo(旧 pixels + 头部增量) 视线不跳。
                                  //   期间挂起 _stickBottom，防 _stickGuard 抢滚动轴。
                                  final beforePixels = _scroll.hasClients
                                      ? _scroll.position.pixels
                                      : 0.0;
                                  final beforeMax = _scroll.hasClients
                                      ? _scroll.position.maxScrollExtent
                                      : 0.0;
                                  final oldStick = _stickBottom;
                                  _stickGuard = true;
                                  c.loadOlderMessages();
                                  WidgetsBinding.instance
                                      .addPostFrameCallback((_) {
                                    if (!mounted || !_scroll.hasClients) {
                                      _stickGuard = false;
                                      return;
                                    }
                                    final grew = _scroll
                                            .position.maxScrollExtent -
                                        beforeMax;
                                    if (grew > 0) {
                                      _scroll
                                          .jumpTo(beforePixels + grew);
                                    }
                                    _stickGuard = false;
                                    _stickBottom = oldStick;
                                  });
                                },
                              );
                            }
                            final msgIndex = i - headerOffset;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: _MessageRow(
                                msg: messages[msgIndex],
                                legacyUi: widget.legacyUi,
                                controller: c,
                                onRetry: c.phase == ChatPhase.error
                                    ? c.retry
                                    : null,
                                onEditMessage: (m) => _editMessage(m),
                              ),
                            );
                          },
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
                      thumb: ChatImageCache.provider(_pendingImages[i]),
                    ),
                ],
                onRemoveAttachment: (i) {
                  if (i < 0 || i >= _pendingImages.length) return;
                  setState(() => _pendingImages.removeAt(i));
                },
                onSend: _send,
                onStop: c.stop,
                // 【加号 = ChatToolsSheet】照一代 toggleSidebar：
                //   图片 / 文件双按钮 + 功能列表（终端/任务规划/清记录）。
                onAttach: () => _openToolsSheet(c),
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

/// 「加载更早的消息」行（照一代 AgentChatMessages.LoadOlderRow）。
///
/// 加载中只显示提示不响应点击（防重入的第二道闸，
/// 第一道在 controller.loadOlderMessages 的 _loadingOlder）。
class _LoadOlderRow extends StatelessWidget {
  const _LoadOlderRow({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: loading ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        alignment: Alignment.center,
        child: loading
            ? SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation(AColors.accent),
                ),
              )
            : Text(
                '加载更早的消息',
                style: TextStyle(fontSize: 13, color: AColors.faint),
              ),
      ),
    );
  }
}

/// 消息渲染块（照一代 MsgBlock）。
///
/// 【一代真源】AgentChatMessages.kt:160-167
///   private sealed interface MsgBlock {
///       data class Cot(val steps: List<MsgStep>) : MsgBlock
///       data class Body(val text: String, val index: Int) : MsgBlock
///       data class Media(...) : MsgBlock
///       data class GeneratingImage(...) : MsgBlock
///   }
sealed class _MsgBlock {
  const _MsgBlock();
}

/// 一组连续的思考/工具步骤（渲染成一个 ChainOfThought 卡片）。
class _MsgBlockCot extends _MsgBlock {
  const _MsgBlockCot(this.steps);
  final List<CotStep> steps;
}

/// 一段正文（Markdown）。
class _MsgBlockText extends _MsgBlock {
  const _MsgBlockText(this.text);
  final String text;
}

/// 一张图片瓦片。
class _MsgBlockImage extends _MsgBlock {
  const _MsgBlockImage(this.part);
  final ImagePart part;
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

  /// 把一条消息的 parts 按**一代 groupParts 语义**切成有序块。
  ///
  /// 【一代真源】app/src/main/java/com/agentpad/workspace/ui/AgentChatMessages.kt:283-359
  ///   private fun groupParts(parts: List<ChatStore.Part>): List<MsgBlock> {
  ///       val cot = mutableListOf<MsgStep>()
  ///       fun flush() { if (cot.isNotEmpty()) { out += MsgBlock.Cot(cot.toList()); cot.clear() } }
  ///       parts.forEachIndexed { index, part ->
  ///           when (part.type) {
  ///               "reasoning", "tool" -> cot += MsgStep(part, index)   // 累积
  ///               else -> { flush(); out += MsgBlock.Body(cleaned, index) }  // 遇文本收组
  ///           }
  ///       }
  ///       flush()
  ///   }
  ///
  /// 【为什么必须这样切（2026-12-04 主人指出的 UI 缺陷）】
  ///   旧实现把所有思考+工具塞进**一个** ChainOfThought，正文放它下面，
  ///   于是「工具命令全都在上面」—— 一次多轮工具调用时，用户看到
  ///   一长条工具卡片，然后才是 AI 的话，完全没有「边做边说」的节奏。
  ///   一代的真实顺序是交替的：
  ///     [思考+工具组] [正文] [思考+工具组] [正文] …
  ///   因为 parts 本身就是按时间追加的，模型说一段、调一次工具、
  ///   再说一段 —— 分组只是把这个天然顺序还原出来。
  ///
  /// 【图片为什么单独成块】
  ///   一代把 image/video/audio/document 当独立瓦片插进消息流，
  ///   不塞进思考链（否则缩略图会缩在时间线里，看不见）。
  List<_MsgBlock> _groupParts(ChatMessage msg, ChatController controller) {
    final out = <_MsgBlock>[];
    final cot = <CotStep>[];
    final running = msg.hasStreamingReasoning || controller.isBusy;

    void flush() {
      if (cot.isNotEmpty) {
        out.add(_MsgBlockCot(List<CotStep>.from(cot)));
        cot.clear();
      }
    }

    for (final part in msg.message.parts) {
      if (part is ReasoningPart) {
        // 思考进当前组（一代 "reasoning" 分支）
        //
        // 【2026-12-04 关键修复：必须用 _ReasoningBlock 的三态机】
        //   主人指出「思考过程怎么默认展开完整了」。
        //   上一版我在重写分组时，把思考拼成了普通 CotStep：
        //       CotStep(initiallyExpanded: msg.hasStreamingReasoning, ...)
        //   initiallyExpanded=true 就是**全量展开**，思考越长卡片越高，
        //   一屏全被占满。
        //
        //   但三态机其实一直存在 —— live_chat_page.dart 里的
        //   _ReasoningBlock / _ReasonState 就是照一代 ChatSteps.kt:57
        //   ReasoningCardState 实现的：
        //       collapsed  只有顶栏一行
        //       preview    流式中：限高 100dp + 内部滚动 + 上下 64px 渐隐
        //       expanded   用户点开：完整摊平
        //   流式时自动进 preview（限高），结束后自动收 collapsed。
        //
        //   修法：这里直接用 _ReasoningBlock 作为步骤的 content，
        //   并把 isPreview 传给 CotStep 让容器知道别铺满高度。
        if (part.reasoning.trim().isEmpty) continue;
        cot.add(CotStep(
          // 【稳定身份】思考段没有现成 ID，用 createdAt 时间戳。
          //   同一段思考跨流式刷新时 createdAt 不变 → key 稳定。
          id: 'think-${part.createdAt?.millisecondsSinceEpoch ?? cot.length}',
          icon: Icon(
            Icons.lightbulb_outline,
            size: 14,
            color: AColors.violet,
          ),
          label: Builder(builder: (_) {
            // 【照 RikkaHub ChatMessageReasoningStep:201-230 的 label 逻辑】
            //   · 流式中 && 思考里有 **加粗标题行** → 显示标题
            //     （模型写「**分析文件结构**」时，卡片显示「分析文件结构」，
            //      像一个动态的任务名，比秒数信息量大得多）
            //   · 其余情况 → 「深度思考 X.X 秒」
            final loading = msg.hasStreamingReasoning;
            final title = _extractThinkingTitle(part.reasoning);
            final showTitle = loading && title != null;
            return Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: showTitle ? title! : _thinkingLabelOf(part),
                  ),
                  // 【秒数放 extra 位（RikkaHub 同款）：流式 + 有标题时显示】
                  if (showTitle && part.finishedAt == null) ...[
                    const WidgetSpan(child: SizedBox(width: 8)),
                    TextSpan(
                      text: _thinkingElapsedOf(part),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w400,
                        color: AColors.violet.withOpacity(0.7),
                      ),
                    ),
                  ],
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AColors.violet,
              ),
            );
          }),
          // 流式中：进 preview（限高 100dp），不是全量展开
          // 【2026-12-05 修复】initiallyExpanded 不能恒 true！
          //   旧写法 initiallyExpanded: true → 上滑加载历史区块时，
          //   每条旧思考都以展开态建 State，一屏全被旧思考占满。
          //   正确语义：只有「正在流式的这条消息」进预览，
          //   历史消息一律折叠（只显示「深度思考 X 秒」标题行）。
          initiallyExpanded: msg.hasStreamingReasoning,
          isPreview: msg.hasStreamingReasoning,
          // content 用抽出来的 _ReasoningBody：
          //   isPreview=true  → 限高 100dp + 内部滚动 + 上下 64px 渐隐
          //   isPreview=false → 完整摊平
          // 这样既保留三态语义，又不会在时间线里套双层卡片。
          content: _ReasoningBody(
            text: part.reasoning,
            isPreview: msg.hasStreamingReasoning,
          ),
        ));
      } else if (part is ToolPart) {
        // 工具进当前组（一代 "tool" 分支）
        cot.add(buildToolStep(
          part: part,
          running: part.output.isEmpty && running,
          cardColorHexHint: '',
        ));
      } else if (part is ImagePart) {
        // 图片独立成块（一代 Media 瓦片）
        flush();
        out.add(_MsgBlockImage(part));
      } else if (part is TextPart) {
        // 文本：先收组，再单独成块（一代 else 分支）
        final cleaned = stripProtocolWrappers(part.text);
        if (cleaned.trim().isEmpty) continue;
        flush();
        out.add(_MsgBlockText(cleaned));
      }
      // 其它 part（DocumentPart 等）暂不渲染，保持与旧行为一致
    }
    flush();
    return out;
  }

  /// 【思考标题提取（RikkaHub 3.2.0 extractThinkingTitle 原版移植）】
  ///
  /// 【原版真源】rikkahub-3.2.0/.../utils/MarkdownUtils.kt:62-81
  ///   从后往前找最后一个「独占一整行的加粗文本」：
  ///     **分析文件结构**   ← 模型常在思考开头/段落写这种标记行
  ///   提取「分析文件结构」当标题。
  ///
  /// 【显示规则（照 RikkaHub ChatMessageReasoningStep:201-230）】
  ///   · 流式中 && 有标题 → 显示标题（替代秒数），秒数放 extra
  ///   · 流式中 && 无标题 → 显示「深度思考 X 秒」（shimmer 效果）
  ///   · 流式结束        → 显示「深度思考 X 秒」
  String? _extractThinkingTitle(String reasoning) {
    final lines = reasoning.split('\n');
    final bold = RegExp(r'^\*\*(.+?)\*\*$');
    for (var i = lines.length - 1; i >= 0; i--) {
      final line = lines[i].trim();
      final m = bold.firstMatch(line);
      if (m != null) {
        final t = m.group(1)?.trim();
        if (t != null && t.isNotEmpty) return t;
      }
    }
    return null;
  }

  /// 流式思考的实时秒数（标题模式下放 extra 位，RikkaHub 同款）。
  String _thinkingElapsedOf(ReasoningPart part) {
    final started = part.createdAt;
    if (started == null) return '';
    final end = part.finishedAt ?? DateTime.now();
    final s = end.difference(started).inMilliseconds / 1000.0;
    return s < 0.05 ? '' : '${s.toStringAsFixed(1)}s';
  }

  /// 「深度思考 X.X 秒」（按单个 ReasoningPart 的时间戳算，比整条消息更准）。
  String _thinkingLabelOf(ReasoningPart part) {
    final started = part.createdAt;
    final finished = part.finishedAt;
    if (started == null || finished == null) return '深度思考';
    final ms = finished.difference(started).inMilliseconds;
    if (ms <= 50) return '深度思考';
    return '深度思考 ${(ms / 1000).toStringAsFixed(1)} 秒';
  }

  /// 「深度思考 X.X 秒」（一代 formatThinkingSeconds 同构）。
  ///
  /// 【2026-12-04 已废弃，保留说明】
  ///   这是按「整条消息的思考总时长」算的旧版本。改成按 parts 分组后，
  ///   每条消息可能有**多段**思考（思考→工具→思考），用整条消息的总时长
  ///   会把三段合并成一个数字，明显不对。
  ///   现在用 _thinkingLabelOf(ReasoningPart) 按单个 part 的时间戳算。
  ///   这里先保留方法（复制按钮等处可能引用），确认无引用后再删。
  @Deprecated('改用 _thinkingLabelOf(ReasoningPart)，按单个 part 计时')
  String _thinkingLabel(ChatMessage msg) {
    final elapsed = msg.hasStreamingReasoning
        ? null
        : msg.message.reasoningElapsedMs;
    if (elapsed == null || elapsed <= 0) return '深度思考';
    final s = elapsed / 1000.0;
    return s >= 0.05 ? '深度思考 ${s.toStringAsFixed(1)} 秒' : '深度思考';
  }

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
        // ============ 按 parts 顺序渲染（一代 groupParts 语义）============
        //
        // 【2026-12-04 主人指出的 UI 缺陷】
        //   旧实现：一个 ChainOfThought 装下所有工具 + 正文放它下面，
        //   于是「工具命令全都在上面」，一次多轮调用时用户看到的是
        //   一长条工具卡片，然后才是 AI 的话 —— 没有「边做边说」的节奏。
        //
        //   一代（AgentChatMessages.kt:283 groupParts）是按 parts 顺序
        //   切块：连续的工具/思考归一组 → 遇文本就收组并插入正文块。
        //   真实渲染顺序因此是交替的：
        //     [思考+工具组] [正文] [思考+工具组] [正文] …
        //   本循环直接消费 _groupParts() 的产物，不做任何重排。
        for (final block in _groupParts(msg, controller)) ...[
          switch (block) {
            _MsgBlockCot(:final steps) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ChainOfThought(
                  steps: steps,
                  collapsedVisibleCount: 2,
                ),
              ),
            _MsgBlockImage(:final part) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: RikkaImageTile(
                  imageProvider: ChatImageCache.provider(part.url),
                  onTap: () {},
                ),
              ),
            _MsgBlockText(:final text) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  clipBehavior: Clip.none,
                  child: MarkdownBody(
                    data: text,
                    streaming: msg.streaming,
                  ),
                ),
              ),
          },
        ],
        // 流式指示：正文流出后不再放独立一行的呼吸点（一代也没有，
        // 光标语义由 streaming 补全承担；纯思考阶段才显示呼吸点）
        if (msg.streaming && cleanText.isEmpty) ...[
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

  // _decodeBase64 已移除：图片解码统一走 ChatImageCache.bytesOf()，
  // 那里带 LRU 缓存 + 实例复用，不再每次 build 重新解码。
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

/// 思考内容体（可单独放进 CotStep.content）。
///
/// 【为什么抽出来（2026-12-04 主人指出的缺陷）】
///   三态机一直在 _ReasoningBlock 里，但它是**完整卡片**
///   （自带顶栏 + 圆角16 + 内边距）。而 ChainOfThought 的时间线
///   已经提供了卡片和 label 行，再塞一个完整卡片就是双层卡片。
///
///   所以把「preview / expanded 的内容渲染」单独抽出来：
///     · preview   限高 100dp + 内部滚动 + 上下 64px 渐隐（照 ChatSteps.kt:229）
///     · expanded  完整摊平，随外层列表滚
///   CotStep 只需要把本组件放进 content，三态语义就回来了。
///
/// 【状态由谁管】
///   本组件只管「按传入的 isPreview 渲染」。
///   什么时候 preview / expanded 由 CotStep 的展开状态决定 ——
///   用户点开 = expanded，流式中自动 = preview。
class _ReasoningBody extends StatefulWidget {
  const _ReasoningBody({
    required this.text,
    required this.isPreview,
  });

  final String text;

  /// true = 限高 100dp + 渐隐（流式中）；false = 完整摊平（用户点开）。
  final bool isPreview;

  @override
  State<_ReasoningBody> createState() => _ReasoningBodyState();
}

class _ReasoningBodyState extends State<_ReasoningBody> {
  final _inner = ScrollController();

  @override
  void dispose() {
    _inner.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _ReasoningBody old) {
    super.didUpdateWidget(old);
    // 内容变长 → 跟着滚到底（照 ChatSteps.kt:151 的 animateScrollTo）
    if (widget.text != old.text && widget.isPreview) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_inner.hasClients) return;
        _inner.animateTo(
          _inner.position.maxScrollExtent,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
        );
      });
    }
  }

  Widget _body() => DefaultTextStyle.merge(
        style: TextStyle(fontSize: 12, height: 1.55, color: AColors.muted),
        child: MarkdownBody(data: widget.text.trim(), selectable: false),
      );

  @override
  Widget build(BuildContext context) {
    if (!widget.isPreview) {
      // expanded：完整摊平，随外层列表一起滚
      return _body();
    }
    // preview：限高 100dp + 内部滚动 + 上下 64px 渐隐
    return ShaderMask(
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
          child: _body(),
        ),
      ),
    );
  }
}
