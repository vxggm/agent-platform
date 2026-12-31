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
import '../../ai/agent_attachment.dart';
import '../../theme/theme_store.dart';
import 'agent_attachment_strip.dart';
import 'ask_user_sheet.dart';
import 'chain_of_thought.dart';
import 'chat_image_cache.dart';
import 'tool_call_step.dart';
import 'tool_group_grouper.dart';
import 'tool_group_view.dart';
import 'think_panel.dart';
import '../terminal/terminal_page.dart';
import '../ide/ide_page.dart' show IdePage;
import '../../agent/desktop_shell_executor.dart';
import '../../agent/proot_terminal.dart';
import '../../agent/battery_optimization.dart';
import '../auto_model_logo.dart';
import '../design/q_design.dart';
import 'composer_popup.dart' show showAnchoredPopup, PopupSurface;
import 'tool_manager_sheet.dart' show showToolManagerSheet;

import 'bubble.dart';
import 'chat_controller.dart';
import 'chat_tools_sheet.dart';
import 'message_search_sheet.dart';
import 'composer.dart';
import 'md/md_view.dart';
import 'md/md_parser.dart';
import 'md/md_node.dart';
import 'message_bubble.dart';
import '../../data/chat_display_prefs.dart';
import 'message_scroll_rail.dart';
import 'message_meta_format.dart';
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
    this.onPickModelWithAnchor,
    this.onPickReasoning,
    this.onOpenFiles,
    this.onOpenMemory,
    this.onOpenCharacterCards,
    this.onOpenBuildProfiles,
    this.onOpenSharedBrowser,
    this.onOpenPptEditor,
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
  final void Function(Rect anchor)? onPickModelWithAnchor;
  final VoidCallback? onPickReasoning;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenMemory;
  final VoidCallback? onOpenCharacterCards;
  final VoidCallback? onOpenBuildProfiles;
  final VoidCallback? onOpenSharedBrowser;
  final VoidCallback? onOpenPptEditor;
  final String reasoningLabel;
  final Widget? background;

  @override
  State<LiveChatPage> createState() => _LiveChatPageState();
}

class _LiveChatPageState extends State<LiveChatPage>
    with WidgetsBindingObserver {
  final _inputCtrl = TextEditingController();

  /// 点击输入框以外（消息列表/空白区）时取消焦点、收起键盘。
  void _unfocusInput() {
    final scope = FocusScope.of(context);
    if (scope.hasFocus) scope.unfocus();
  }

  /// 进后台时同样取消焦点，避免回到前台自动弹输入法。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      _unfocusInput();
    }
  }

  /// 是否在气泡下方显示消息时间戳。
  ///
  /// 默认 false（照抄 Operit2 的默认值）：连续对话每条挂 14:32 是纯噪声。
  /// 开关在加号面板，值持久化在 SharedPreferences。
  bool _showTimestamp = false;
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
    // 读取界面偏好（异步，到了再 setState）
    ChatDisplayPrefs.loadShowTimestamp().then((v) {
      if (mounted && v != _showTimestamp) {
        setState(() => _showTimestamp = v);
      }
    });
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_onChanged);
    // 【2026-12-19】桌面快捷方式「拍照问 AI」：走加号相机同一链路。
    widget.controller.onTakePhotoRequested = () =>
        _pickImage(source: ImageSource.camera);
    // 【2026-12-19】ask_user：AI 弹选项卡片，用户选完回灌 tool result。
    widget.controller.onAskUser = (args) async {
      final q = '${args['question'] ?? '请选择'}';
      final rawOpts = args['options'];
      final opts = (rawOpts is List)
          ? rawOpts.map((e) => '$e').toList()
          : <String>[];
      final multiple = args['multiple'] == true;
      if (opts.isEmpty) return '{"answer":"（AI 未提供选项）"}';
      if (!mounted) return '{"answer":"（界面已关闭）"}';
      return showAskUserSheet(context,
          question: q, options: opts, multiple: multiple);
    };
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
    WidgetsBinding.instance.removeObserver(this);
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
  /// 当前滚动进度（0.0 = 顶部，1.0 = 底部），供轨道高亮。
  double get _scrollProgress {
    if (!_scroll.hasClients) return 0;
    final pos = _scroll.position;
    final max = pos.maxScrollExtent;
    if (max <= 0) return 0;
    return (pos.pixels / max).clamp(0.0, 1.0);
  }

  /// 轨道拖动：按进度直接跳到对应位置。
  ///
  /// 【为什么用 jumpTo 而不是 animateTo】
  ///   拖动时每帧都会调用，用动画会堆积无数个动画互相抢位，
  ///   表现为「拖了不动」。jumpTo 是瞬时定位，拖得快反而跟手。
  void _seekToProgress(double progress) {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if (max <= 0) return;
    _scroll.jumpTo((progress * max).clamp(0.0, max));
    // 用户主动跳转就不该被自动跟随拉回
    if (_stickBottom) setState(() => _stickBottom = false);
  }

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

    // 首次发送：检测电池优化豁免，未豁免弹一次系统请求。
    await BatteryOptimization.checkAndRequestOnce();
    if (!mounted) return;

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
  /// 打开终端页（加号「终端控制」和输入区终端图标共用）。
  Future<void> _openTerminalPage(ChatController c) async {
    // 执行器直接传入（ChatController 没注册 Provider，
    // TerminalPage 内部拿不到——必须由调用方喂进来）。
    final term = c.agentRegistry?.terminal;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TerminalPage(
          title: '终端',
          proot: term is ProotTerminal ? term : null,
          desktop: term is DesktopShellExecutor ? term : null,
          onBack: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }

  /// 【2026-12-26】底栏 </> 按钮：打开当前对话专属工作区的内置 IDE。
  Future<void> _openIdePage(ChatController c) async {
    final reg = c.agentRegistry;
    final wsDir = reg?.workspaceDir ?? '';
    final tcDir = reg?.toolchainDir ?? '';
    final term = reg?.terminal;
    final nav = Navigator.of(context);
    await nav.push(
      MaterialPageRoute<void>(
        builder: (pageCtx) => IdePage(
          workspaceDir: wsDir,
          sessionLabel: widget.title.isNotEmpty ? widget.title : c.sessionTitle,
          terminal: term,
          toolchainDir: tcDir,
          onBack: () => Navigator.of(pageCtx).pop(),
          onAskAi: (prompt) {
            // 回到当前对话，把上下文（文件/选区/提示）填进输入框并聚焦，用户可直接发送
            Navigator.of(pageCtx).pop();
            if (mounted) {
              _inputCtrl.text = prompt;
              _inputCtrl.selection = TextSelection.fromPosition(
                TextPosition(offset: prompt.length),
              );
              _unfocusInput();
              setState(() {});
            }
          },
        ),
      ),
    );
  }

  Future<void> _openToolsSheet(ChatController c) async {
    // 【2026-12-09】终端控制入口已移到顶栏，加号面板不再需要 terminalAvailable。
    // 【2026-12-07】锚定模式与底部 sheet 模式的关闭方式不同：
    //   锚定浮层不是路由，Navigator.pop 会误关整页（黑屏）。
    //   这里用 showChatToolsSheet 返回值 + 统一 _closeTools 处理。
    _toolsDismiss?.value = true; // 关掉可能残留的旧面板
    _toolsDismiss = ValueNotifier<bool>(false);
    if (!_toolsOpen && mounted) setState(() => _toolsOpen = true);
    await showChatToolsSheet(
      context,
      anchor: _toolsAnchor,
      dismissOut: _toolsDismiss,
      plan: c.plan,
      actions: ChatToolsActions(
        onPickImages: _pickImage,
        onPickFiles: _pickFile,
        onTakePhoto: () => _pickImage(source: ImageSource.camera),
        // 工作区文件：直接进文件管理器页
        onOpenFilesPage: () {
          _closeTools();
          widget.onOpenFiles?.call();
        },
        // 【2026-12-09】任务规划：显示 AI 已创建的计划（不再灰色）。
        onOpenPlan: () {
          _closeTools();
          _showPlanSheet(c);
        },
        // 【2026-12-08】记忆管理（二代同款入口）
        onOpenMemory: () {
          _closeTools();
          widget.onOpenMemory?.call();
        },
        // 【2026-12-11】角色卡（二代同款入口）
        onOpenCharacterCards: () {
          _closeTools();
          widget.onOpenCharacterCards?.call();
        },
        onOpenBuildProfiles: () {
          _closeTools();
          widget.onOpenBuildProfiles?.call();
        },
        // 【2026-12-19】AI 浏览中：查看 AI 自动化共享的同一 WebView
        onOpenSharedBrowser: () {
          _closeTools();
          widget.onOpenSharedBrowser?.call();
        },
        // 【2026-12-31】PPT 编辑：模板 / 生成 / 动画预览 / 加密导出
        onOpenPptEditor: () {
          _closeTools();
          widget.onOpenPptEditor?.call();
        },
        // 【2026-12-12】MCP工具：管理 AI 可调用的工具（颗粒化开关）。
        onOpenToolManager: () {
          final reg = c.agentRegistry;
          if (reg == null) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('当前会话没有可用工具（未部署 Agent 环境）')),
            );
            _closeTools();
            return;
          }
          _closeTools();
          showToolManagerSheet(
            context,
            registry: reg,
            anchor: _toolsAnchor,
            onChanged: () => setState(() {}),
          );
        },
        // 【2026-12-07】绑定自定义工作区（二代同款，不再死磕内置工作区）
        onBindWorkspace: () async {
          _closeTools();
          try {
            final dir = await getDirectoryPath();
            if (dir == null || dir.isEmpty) return;
            await c.bindWorkspace(dir);
            // 【2026-12-08】不再用 SnackBar。
            //   bindWorkspace 内部已经在消息流里插了一条系统提示
            //   （_appendWorkspaceNotice），会话里能一直看到。
            //   再弹 SnackBar 就是同一个信息报两遍，反而吵。
          } catch (e) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('绑定工作区失败：$e')),
            );
          }
        },
        workspaceLabel: c.hasCustomWorkspace
            ? (c.workspacePath ?? '自定义工作区')
            : '默认会话工作区（点此可换）',
        // 【2026-12-09】加号面板不再放终端入口（顶栏已有快捷按钮）。
        // 【显示时间戳开关】
        showTimestamp: _showTimestamp,
        onShowTimestampChanged: (v) {
          setState(() => _showTimestamp = v);
          ChatDisplayPrefs.saveShowTimestamp(v);
        },
        // 搜索消息：手机端侧边轨道隐藏后的唯一入口
        onSearchMessages: () {
          _closeTools();
          _openMessageSearch(c);
        },
        onClearChat: () {
          _closeTools();
          c.clear();
        },
      ),
    );
    // 面板关闭（无论点遮罩还是选了某项）→ 加号转回 0°。
    if (_toolsOpen && mounted) setState(() => _toolsOpen = false);
  }

  /// 关闭工具面板（锚定浮层走 dismiss 信号，底部 sheet 走 pop）。
  ValueNotifier<bool>? _toolsDismiss;
  Rect? _toolsAnchor;

  /// 【2026-12-09】加号面板开关态（驱动加号图标倾斜 45°）。
  bool _toolsOpen = false;

  void _closeTools() {
    final d = _toolsDismiss;
    if (d != null) {
      d.value = true;
    } else if (mounted) {
      Navigator.of(context).maybePop();
    }
    if (_toolsOpen) setState(() => _toolsOpen = false);
  }

  /// 【2026-12-09】任务规划面板：显示 AI 用 plan 工具创建的任务。
  /// 计划存在 ToolRegistry 里（会话级），这里只读展示。
  void _showPlanSheet(ChatController c) {
    // 【2026-12-10】照加号那样从锚点长出来的浮层，不再用丑 AlertDialog。
    // 复用加号锚点 _toolsAnchor：菜单关掉后从这个位置弹出规划内容。
    // 关键：浮层是 Overlay 不是 route，必须用 AnimatedBuilder 监听 controller，
    // 否则 AI 更新 status 后浮层不重建，勾选永远不变。
    showAnchoredPopup<void>(
      context: context,
      anchorRect: _toolsAnchor,
      alignment: Alignment.bottomLeft,
      maxWidth: 320,
      maxHeight: 440,
      builder: (ctx, anim, dismiss) => AnimatedBuilder(
        animation: c,
        builder: (_, __) => _PlanPopupBody(
          plan: c.planWithStatus,
          transition: anim,
          dismiss: dismiss,
        ),
      ),
    );
  }

  /// 从系统文件选择器挑文件（file_selector 全平台）。
  ///
  /// 【现在能做什么】
  ///   选中的文件读出来以文本形式附进消息（DocumentPart 走通后
  ///   升级为独立 part）。50MB 上限照论坛附件规格。
  /// 打开消息搜索面板，命中后跳转到那条消息。
  ///
  /// 【为什么要用方案 C（先分页再跳）】
  ///   分页机制下，窗口外的消息没挂载、拿不到真实高度，
  ///   算不出准确偏移。所以先让 controller 逐页把窗口
  ///   往前扩到包含目标（revealMessage），
  ///   目标真正挂载后再滚动定位。
  Future<void> _openMessageSearch(ChatController c) async {
    await showMessageSearchSheet(
      context,
      controller: c,
      onJump: (index, messageId) {
        // 延一帧等面板关闭动画结束
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _jumpToMessageIndex(index);
        });
      },
    );
  }

  /// 滚动到 visibleMessages 里的第 index 条消息。
  ///
  /// 【为什么用估算偏移而不是精确偏移】
  ///   ListView.builder 只挂载可见行，未挂载行的高度只能估。
  ///   但“大致滚到那附近”已经足够 —— 用户看到自己搜的内容在屏上，
  ///   就算差几十 px 也不影响。硬要精确反而会引入
  ///   “等所有行渲染完再算”的复杂与闪烁。
  void _jumpToMessageIndex(int index) {
    if (!_scroll.hasClients) return;
    final visibleCount = widget.controller.visibleMessages.length;
    if (visibleCount <= 0) return;
    final safeIndex = index.clamp(0, visibleCount - 1);
    // 按“平均行高 × 下标”估算偏移
    final maxExtent = _scroll.position.maxScrollExtent;
    final estimate = maxExtent <= 0
        ? 0.0
        : (maxExtent * safeIndex / (visibleCount <= 1 ? 1 : visibleCount - 1))
            .clamp(0.0, maxExtent);
    _scroll.jumpTo(estimate);
    setState(() => _stickBottom = false);
  }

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
      // 【2026-12-26 照一代 ChatAttachment.copyToWorkspace】不再把文件当文本读
      //   （二进制 APK/zip 会报 utf-8 解码错）。改为：把文件复制到当前会话工作区
      //   的 attachments/ 目录，然后把「路径 + 大小」发给 AI —— AI 用终端/文件工具
      //   自己去读它（二进制文件也能处理）。
      final ws = widget.controller.agentRegistry?.workspaceDir ?? '';
      if (ws.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('当前没有可用工作区，无法保存附件')),
        );
        return;
      }
      final safeName = f.name.replaceAll(RegExp(r'[/\\]'), '_');
      final dir = Directory('$ws/attachments');
      if (!await dir.exists()) await dir.create(recursive: true);
      final dst = File('${dir.path}/${safeName.isEmpty ? 'attachment' : safeName}');
      await file.copy(dst.path);
      final size = await dst.length();
      await widget.controller.sendWithImages(
        '[文件 ${f.name}]\n已复制到工作区：${dst.path}（${_humanSize(size)}）\n'
        '这是我的附件，请直接读取这个路径处理它。',
        const [],
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选择文件失败：$e')),
      );
    }
  }

  /// 待发送的图片（data URL）。选完先显示缩略图，发送时一起带走。
  final List<String> _pendingImages = [];

  /// 相机请求进行中（防连点：相机会拉起独立 Activity，返回时会重入）。
  /// 参考二代 AIChatScreen 的 `_cameraRequestInFlight`。
  bool _cameraRequestInFlight = false;

  /// 从相册/相机取图 → 转 data URL → 加入待发送列表。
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
  ///
  /// 【2026-12-08 修「拍照没用」】
  ///   原来只有一个 _pickImage()，硬写 `ImageSource.gallery`；
  ///   加号里的「拍照」直接 `onTakePhoto: _pickImage` 复用它 ——
  ///   点拍照弹出的是相册，等于没做。现在按 source 分流：
  ///     gallery → pickImage(source: gallery)
  ///     camera  → pickImage(source: camera)
  ///   相机多两件事（照参考二代 AIChatScreen.dart:2131-2146）：
  ///     · `_cameraRequestInFlight` 防连点（相机 Activity 会重入）
  ///     · 权限/无相机等 PlatformException 给出人话提示，不静默失败
  Future<void> _pickImage({ImageSource source = ImageSource.gallery}) async {
    // 相机重入保护（二代 _cameraRequestInFlight 同语义）
    if (source == ImageSource.camera) {
      if (_cameraRequestInFlight) return;
      _cameraRequestInFlight = true;
    }
    try {
      final picker = ImagePicker();
      final file = await picker.pickImage(
        source: source,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
      );
      // 用户取消：相机/相册都可能返回 null，不是错误
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(source == ImageSource.camera
                ? '相机没有返回图片，请确认已授予相机权限'
                : '相册返回了空文件'),
          ),
        );
        return;
      }
      final mime = _mimeOf(file.name);
      final dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      if (!mounted) return;
      setState(() => _pendingImages.add(dataUrl));
    } on PlatformException catch (e) {
      // 相机最常见：camera_access_denied（没给权限）
      if (!mounted) return;
      final hint = switch (e.code) {
        'camera_access_denied' => '相机权限被拒绝，请在系统设置里允许本应用使用相机',
        'photo_access_denied' => '相册权限被拒绝',
        'no_available_camera' => '这台设备没有可用的相机',
        _ => '${e.code}：${e.message ?? ''}',
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(hint), duration: const Duration(seconds: 5)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(source == ImageSource.camera ? '拍照失败：$e' : '选图失败：$e'),
        ),
      );
    } finally {
      if (source == ImageSource.camera) _cameraRequestInFlight = false;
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
        // 【2026-12-06 主人定案】顶栏新对话加号旁的终端图标
        onOpenTerminal: () => _openTerminalPage(c),
      ),
      body: Stack(
        children: [
          if (widget.background != null)
            Positioned.fill(child: widget.background!),
          Column(
            children: [
              // 【2026-12-18】点击消息列表/空白区取消输入框焦点、收起键盘。
              //   Listener 只监听 pointer down，不拦截子 Widget 的点击/滚动。
              Expanded(
                child: Listener(
                  onPointerDown: (_) => _unfocusInput(),
                  behavior: HitTestBehavior.translucent,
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
                                showTimestamp: _showTimestamp,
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
                // 【2026-12-07】加号改成锚定浮层（二代 tune 那样）
                onAttachWithAnchor: (rect) {
                  _toolsAnchor = rect;
                  _openToolsSheet(c);
                },
                attachActive: _toolsOpen,
                onPickModel: widget.onPickModel ?? () {},
                // 【2026-12-07 照真源】模型胶囊锚定浮层
                onPickModelWithAnchor: widget.onPickModelWithAnchor,
                onPickReasoning: widget.onPickReasoning ?? () {},
                onOpenIde: () => _openIdePage(c),
              ),
            ],
          ),
          // 【消息跳转轨道（仅宽屏）】
          //   主人定案：手机上隐藏（侧边影响操作），
          //   宽屏（>= 840dp）保留，因为鼠标滑轨道比滚滑轮快得多。
          //   手机侧用「+ → 搜索消息」代替。
          if (messages.isNotEmpty && MediaQuery.of(context).size.width >= 840)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: MessageScrollRail(
                messageCount: messages.length,
                scrollProgress: _scrollProgress,
                onSeek: _seekToProgress,
                onSeekEnd: () {
                  // 松手后如果已在底部，恢复自动跟随
                  if (_scroll.hasClients &&
                      _scroll.position.pixels >=
                          _scroll.position.maxScrollExtent - 24) {
                    setState(() => _stickBottom = true);
                  }
                },
              ),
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
  /// 顶栏副标题：【2026-12-06 主人定案】只显示**模型名**。
  ///
  /// 旧版拼了「兼容openai端口 (openai) · 模型名  ·  ↑123 ↓456」一长串，
  /// token 统计（↑↓）不属于顶栏 —— 消息下方的 nerd_line 已有完整统计。
  /// 渠道类型（kind.label）是给配置页看的，日常顶栏只留模型名。
  String _subtitleWithUsage(ChatController c) {
    // 从原 subtitle（"kind · model"）里取最后一段作为模型名；
    // 若本来就只有一段则原样返回。
    final s = widget.subtitle;
    final idx = s.lastIndexOf(' · ');
    return idx >= 0 ? s.substring(idx + 3) : s;
  }

  Widget _emptyState() {
    return Padding(
      padding: EdgeInsets.only(
        top: kToolbarHeight + MediaQuery.of(context).padding.top,
      ),
      // 【2026-12-12】中间改为打字机空态：流式打出 "Cocoon AI" + 闪烁光标，
      // 照二代 StreamCursor 语义（先出现 ▍，再逐字冒出字符）。
      child: _TypewriterEmpty(brand: 'Cocoon AI'),
    );
  }
}

/// 【2026-12-12】新对话空态：品牌名逐字流式打出 + 末尾闪烁光标。
///
/// 【为什么要自造而不是用 QEmpty】
///   主人明确要求「一会显示一会不显示的打字符光标，流式打出 Cocoon AI」。
///   QEmpty 是静态图标+文字，没有打字动画。这里用 Timer 每 110ms 吐一个字符，
///   打完停 1.6s 再从头重来（无限循环），光标始终在末尾闪（复用 StreamCursor）。
class _TypewriterEmpty extends StatefulWidget {
  const _TypewriterEmpty({required this.brand});
  final String brand;

  @override
  State<_TypewriterEmpty> createState() => _TypewriterEmptyState();
}

class _TypewriterEmptyState extends State<_TypewriterEmpty> {
  int _visible = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _timer?.cancel();
    _visible = 0;
    // 【2026-12-12 修】打完就停在 "Cocoon AI"，不再循环重播——
    //   这不是动态背景，主人原话「打完就没事了」。末尾光标仍会闪，
    //   但文字本身只逐字出现一次。
    _timer = Timer.periodic(const Duration(milliseconds: 110), (_) {
      if (!mounted) return;
      if (_visible < widget.brand.length) {
        setState(() => _visible++);
      } else {
        _timer?.cancel(); // 打满即停，不重来
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = widget.brand.substring(0, _visible);
    final done = _visible >= widget.brand.length;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            shown,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: AColors.ink,
            ),
          ),
          // 【2026-12-12】打完就停：光标只在打字过程中闪，打完移除。
          if (!done) StreamCursor(fontSize: 22),
        ],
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

/// 【49 版机制】一段连续工具/思考活动（渲染成 ThinkToolsGroup）。
///
/// 与 _MsgBlockCot 的区别：本类型走 preview.49 的单一状态机
/// （执行中自动展开+秒表、完成自动折叠、用户点开永久保持），
/// 而不是 3.2.0 的「最后 2 步 + 折叠条」。
class _MsgBlockThinkTools extends _MsgBlock {
  const _MsgBlockThinkTools({
    required this.parts,
    required this.stableKey,
    required this.isLast,
    this.messageStreaming = false,
  });
  final List<UIMessagePart> parts;
  final String stableKey;
  final bool isLast;

  /// 【49 版 hasLiveXmlStream 的等价】整条助手消息是否还在流式。
  ///   工具执行完（ToolPart.isRunning=false）但消息还在输出正文时，
  ///   组必须保持展开——否则就是"流式展开一下又收起"的 bug。
  final bool messageStreaming;
}

/// 【49 版思考块】单段纯思考（走 ThinkPanel，不是 3.2.0 CotStep）。
class _MsgBlockThink extends _MsgBlock {
  const _MsgBlockThink({required this.part, required this.isStreaming});
  final ReasoningPart part;
  final bool isStreaming;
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

/// AI 发的宿主附件（图片缩略图 / 文件芯片，在对话结尾）。
class _MsgBlockAttachment extends _MsgBlock {
  const _MsgBlockAttachment(this.attachments);
  final List<AgentAttachment> attachments;
}

/// 系统提示条两侧的细横线（居中提示条的装饰件）。
///
/// 用 Container 画一条 1px 的半透明线，而不是 Divider：
/// Divider 自带 8dp 上下留白，会让提示条显得很松散。
class _NoticeHairline extends StatelessWidget {
  const _NoticeHairline();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      color: AColors.lineSoft.withValues(alpha: 0.7),
    );
  }
}

/// 一条消息行（气泡 / 工具组 / 系统提示条都从这里出）。
class _MessageRow extends StatelessWidget {
  const _MessageRow({
    required this.msg,
    required this.legacyUi,
    required this.showTimestamp,
    required this.controller,
    this.onRetry,
    this.onEditMessage,
  });

  final ChatMessage msg;
  final bool legacyUi;

  /// 是否在气泡下方显示消息时间戳（加号面板开关）。
  final bool showTimestamp;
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
    final parts = msg.message.parts;

    // 【49 版机制】用 ThinkToolsPartGrouper 把 parts 切成单项 + 活动组。
    // 含工具的活动区间 → _MsgBlockThinkTools（单一状态机 + 秒表）；
    // 纯思考 / 正文 / 图片 → 走原来的单项富渲染。
    final grouped = const ThinkToolsPartGrouper().group(parts);

    for (final item in grouped) {
      // ---- 49 版工具活动组 ----
      if (item is PartGroupRange) {
        out.add(_MsgBlockThinkTools(
          parts: List<UIMessagePart>.from(
              parts.sublist(item.start, item.endInclusive + 1)),
          stableKey: item.stableKey,
          isLast: item.endInclusive == parts.length - 1,
          messageStreaming: msg.streaming,
        ));
        continue;
      }

      final part = parts[(item as PartSingleItem).index];
      if (part is ReasoningPart) {
        // 【49 版思考块】走 _ThinkPanel（psychology 图标 + 固定「思考过程」
        // 标题 + shimmer + 折叠预览 + 限高 300 + 竖线），不再用 3.2.0 CotStep。
        if (part.reasoning.trim().isEmpty) continue;
        out.add(_MsgBlockThink(
          part: part,
          isStreaming: msg.hasStreamingReasoning,
        ));
      } else if (part is ToolPart) {
        // 落单的工具（不该发生，分组器会把工具收进组）→ 单独成组渲染
        out.add(_MsgBlockThinkTools(
          parts: [part],
          stableKey: 'think-tools-single-${part.toolCallId}',
          isLast: true,
          messageStreaming: msg.streaming,
        ));
      } else if (part is ImagePart) {
        // 图片独立成块（一代 Media 瓦片）
        out.add(_MsgBlockImage(part));
      } else if (part is TextPart) {
        // 文本：剥掉 AI 附件标记（标记在结尾显示成附件卡）
        final cleaned = stripProtocolWrappers(AgentAttachments.strip(part.text));
        if (cleaned.trim().isNotEmpty) out.add(_MsgBlockText(cleaned));
      }
      // 其它 part（DocumentPart 等）暂不渲染，保持与旧行为一致
    }
    // 【AI 附件】从所有 TextPart 里汇总 <attachment> 标记，放对话结尾统一渲染
    final atts = <AgentAttachment>[];
    for (final p in parts) {
      if (p is TextPart) atts.addAll(AgentAttachments.parse(p.text));
    }
    if (atts.isNotEmpty) out.add(_MsgBlockAttachment(atts));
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

  /// 流式思考的实时秒数（标题模式下放 extra 位）。
  String _thinkingElapsedOf(ReasoningPart part) {
    final started = part.createdAt;
    if (started == null) return '';
    final end = part.finishedAt ?? DateTime.now();
    final s = end.difference(started).inMilliseconds / 1000.0;
    return s < 0.05 ? '' : '${s.toStringAsFixed(1)}s';
  }

  /// 「思考了 X.X 秒」（纯文本版，供非流式静态场景调用）。
  String _thinkingLabelOf(ReasoningPart part) {
    final started = part.createdAt;
    final finished = part.finishedAt;
    if (started == null || finished == null) return '思考中';
    final ms = finished.difference(started).inMilliseconds;
    if (ms <= 50) return '思考了 0.1 秒';
    return '思考了 ${(ms / 1000).toStringAsFixed(1)} 秒';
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
    // 【2026-12-08 系统提示条】
    //   工作区绑定/解绑这类环境变更事件，要在消息流里留一条**看得见**的
    //   痕迹（一代/二代都有）。它不是用户说的，也不是 AI 说的，
    //   所以走独立的居中细条样式，不进气泡、不带操作栏。
    if (msg.systemNotice) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 24),
        child: Row(
          children: [
            const Expanded(child: _NoticeHairline()),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.folder_special_outlined,
                      size: 13, color: AColors.muted),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      msg.text,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: AColors.muted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Expanded(child: _NoticeHairline()),
          ],
        ),
      );
    }

    final isUser = msg.isUser;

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
            // 【49 版机制】工具活动组：单一状态机 + 秒表 + 动态标题
            _MsgBlockThinkTools(
              :final parts,
              :final stableKey,
              :final isLast,
              :final messageStreaming
            ) =>
              ThinkToolsGroup(
                key: ValueKey('ttg-$stableKey'),
                parts: parts,
                stableKey: stableKey,
                isLast: isLast,
                isVisible: true,
                messageStreaming: messageStreaming,
              ),
            // 【49 版思考块】单段纯思考走 ThinkPanel
            _MsgBlockThink(:final part, :final isStreaming) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: ThinkPanel(part: part, isStreaming: isStreaming),
            ),
            _MsgBlockCot(:final steps) => Padding(
                // 3.2.0：各块之间 4dp（Column spacedBy(4.dp)）
                padding: const EdgeInsets.only(bottom: 4),
                child: ChainOfThought(
                  // 【稳定 key —— 修「展开了就折叠不回去」】
                  //
                  // ChainOfThought 是 StatefulWidget，展开态 _expanded
                  // 存在 State 里。而本循环是 for-in 生成的
                  // 位置索引型 children：流式时前面可能插入
                  // 新块 → 位置变 → Flutter 视为不同 widget
                  // → State 重建 → _expanded 复位 false。
                  // 后果：点「收起」时 _toggle 把 false 变 true，
                  // 永远是展开 → **怎么点都收不起来**。
                  // 【key 取法】用「块内第一个步骤的 id」。
                  //   不能用 steps.length：流式中步骤从 1 增到 N，
                  //   长度变化 → key 变化 → State 重建 → 展开态又丢。
                  //   第一个步骤的 id（工具 toolCallId / 思考时间戳）
                  //   在整个轮次内恒定，才是真正稳定的身份。
                  key: ValueKey(
                    'cot-${steps.isEmpty ? "empty" : (steps.first.id ?? "fallback")}',
                  ),
                  steps: steps,
                  collapsedVisibleCount: 2,
                  // 3.2.0：isReasoningOnlyBlock → collapsedAdaptiveWidth
                  //   「只含思考的块」折叠态用内容自适应宽度，
                  //   展开后再铺满（不然一颗思考胶囊横跨整屏很突兀）。
                  collapsedAdaptiveWidth: steps.every(
                    (s) => (s.id ?? '').startsWith('think-'),
                  ),
                ),
              ),
            _MsgBlockImage(:final part) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: RikkaImageTile(
                  imageProvider: ChatImageCache.provider(part.url),
                  onTap: () {},
                ),
              ),
            _MsgBlockAttachment(:final attachments) => Padding(
                padding: const EdgeInsets.only(bottom: 4, top: 2),
                child: AgentAttachmentStrip(attachments: attachments),
              ),
            _MsgBlockText(:final text) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  clipBehavior: Clip.none,
                  // 【2026-12-12】正文切回 MdView（节点树渲染），恢复完整 Markdown 嵌套
                  //   （引用套代码块、列表套列表、列表套表格等）。
                  //   12-08 曾因 MdCodeBlock 链路没吐出代码块退回 MarkdownBody，
                  //   现在 md_parser→codeBlock 节点→MdCodeBlock(source:)→parseCodeFence
                  //   链路已确认完整，MdView 自带打字机/高亮/复制，与二代一致。
                  child: MdView(
                    data: text,
                    streaming: msg.streaming,
                    selectable: !msg.streaming,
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

// ============================================================
    // 【气泡已整体换成 Operit2 的实现（message_bubble.dart）】
    //   旧：AI 无容器全宽平铺 + User RikkaBubble(24/6 尾巴角)
    //   新：两边都是 16 圆角气泡，宽度 86%（有代码块/表格时撑满）
    //     AI   → surfaceAlt 底 + 左对齐 + 左侧模型 LOGO
    //     User → accentSoft 底 + 右对齐
    // ============================================================
    if (!isUser) {
      // ---------------- 助手消息：AI 气泡 ----------------
      final modelName = (msg.message.model ?? '').trim();
      final stats = NerdStats.fromMessage(msg.message);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AiBubble(
            // 主人定案：去掉 AI 头像（模型名匹配不到 logo 时兜底显示首字母
            // "A" 方块很难看）。无头像，正文平铺。
            header: modelName.isEmpty ? null : Text(modelName),
            body: content,
            metadata: _buildMetaRow(msg, stats),
            // 有代码块/表格/图片/公式时撑满宽度（照抄真源）
            needsFullWidth: messageNeedsFullWidth(_lastMdNodes(msg)),
          ),
          // 操作栏（仅成功的助手消息）；无头像后直接左对齐，不缩进
          if (!msg.streaming && msg.errorText == null)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: MessageActionRow(
                onCopy: cleanText.isEmpty
                    ? null
                    : () => Clipboard.setData(ClipboardData(text: cleanText)),
                onRegenerate: () => controller.regenerate(),
                branchCount: branchCount,
                onBranchChange: (i) => controller.selectBranch(msg.id, i),
                onDelete: () =>
                    controller.deleteMessage(msg.id, withPair: false),
              ),
            ),
        ],
      );
    }

    // ---------------- 用户消息：用户气泡 ----------------
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        UserBubble(
          body: content,
          // 用户气泡不放头像（照抄真源默认 bubbleShowAvatar = false）
          needsFullWidth: messageNeedsFullWidth(_lastMdNodes(msg)),
        ),
        if (!msg.streaming && msg.errorText == null)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: MessageActionRow(
              onCopy: cleanText.isEmpty
                  ? null
                  : () => Clipboard.setData(ClipboardData(text: cleanText)),
              onEdit: onEditMessage == null ? null : () => onEditMessage!(msg),
              onDelete: () => controller.deleteMessage(msg.id),
            ),
          ),
      ],
    );
  }

  /// 构建气泡下方的元数据行：用量统计 + 智能时间戳。
  ///
  /// 【为什么要合在一行】
  ///   真源 formatMessageStatsText 就是把 token / 耗时 / 时间戳
  ///   用 「 · 」拼成一串。拆成两行会多占一行高度，
  ///   而且视觉上两行小字叠在一起很乱。
  Widget? _buildMetaRow(ChatMessage msg, NerdStats stats) {
    final parts = <Widget>[];

    // ① 用量统计（步数/速度/上下文）
    if (stats.hasAnyData) {
      parts.add(NerdLine(stats: stats));
    }

    // ② 智能时间戳（今天只结尾时分）
    final createdAt = msg.message.createdAt;
    if (showTimestamp && createdAt != null) {
      parts.add(
        Text(
          formatSmartMessageTimestamp(createdAt),
          style: TextStyle(fontSize: 10.5, color: AColors.faint),
        ),
      );
    }

    if (parts.isEmpty) return null;
    if (parts.length == 1) return parts.first;

    // 用 「 · 」 连接（与真源 join(' · ') 对齐）
    final children = <Widget>[];
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '·',
              style: TextStyle(fontSize: 10.5, color: AColors.faint),
            ),
          ),
        );
      }
      children.add(parts[i]);
    }
    return Row(mainAxisSize: MainAxisSize.min, children: children);
  }

  /// 取本消息的 Markdown 节点树（用于判断是否需要撑满宽度）。
  ///
  /// 【为什么需要这个】
  ///   气泡宽度策略要看「消息里有没有代码块/表格」，
  ///   而那信息只在解析后的节点树里。
  List<MarkdownNodeStable> _lastMdNodes(ChatMessage msg) {
    final text = msg.text;
    if (text.trim().isEmpty) return const [];
    try {
      return parseMarkdownNodes(text, isStreaming: msg.streaming);
    } catch (_) {
      return const [];
    }
  }

}
/// 「思考了 X.X 秒」——流式中实时走秒的文本（3.2.0 `deep_thinking_seconds`）。
///
/// 【为什么单独做组件（3.2.0 rememberReasoningState:111-118 原文）】
///   ```kotlin
///   LaunchedEffect(loading) {
///       if (loading) {
///           while (isActive) {
///               state.duration = (reasoning.finishedAt ?: Clock.System.now()) - reasoning.createdAt
///               delay(50)
///           }
///       }
///   }
///   ```
///   时长是组件自身状态，流式中持续重算。这里用 100ms（肉眼连续、
///   重建次数减半），且只在流式中开 Timer —— 结束后立刻停，
///   不给历史消息留后台定时器。
class _ThinkingDurationText extends StatefulWidget {
  const _ThinkingDurationText({
    required this.startedAt,
    required this.finishedAt,
    required this.style,
    this.compact = false,
  });

  final DateTime? startedAt;
  final DateTime? finishedAt;
  final TextStyle style;

  /// true = 只输出「X.Xs」（extra 位用），false = 「思考了 X.X 秒」。
  final bool compact;

  @override
  State<_ThinkingDurationText> createState() => _ThinkingDurationTextState();
}

class _ThinkingDurationTextState extends State<_ThinkingDurationText> {
  Timer? _ticker;
  int _ms = 0;

  bool get _loading => widget.finishedAt == null;

  @override
  void initState() {
    super.initState();
    _ms = _elapsed();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _ThinkingDurationText old) {
    super.didUpdateWidget(old);
    if (old.finishedAt != widget.finishedAt ||
        old.startedAt != widget.startedAt) {
      _syncTicker();
    }
  }

  int _elapsed() {
    final start = widget.startedAt;
    if (start == null) return 0;
    final end = widget.finishedAt ?? DateTime.now();
    final ms = end.difference(start).inMilliseconds;
    return ms < 0 ? 0 : ms;
  }

  void _syncTicker() {
    _ticker?.cancel();
    _ticker = null;
    if (_loading) {
      _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (!mounted) return;
        setState(() => _ms = _elapsed());
      });
    } else {
      _ms = _elapsed();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _fmt(int ms) {
    final s = ms / 1000.0;
    return s < 0.1 ? '0.1' : s.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.compact ? '${_fmt(_ms)}s' : '思考了 ${_fmt(_ms)} 秒';
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.style,
    );
  }
}

/// 助手消息顶部的模型标识行（3.2.0 `ChatMessageAssistantAvatar`）。
///
/// 【本轮按 3.2.0 校正的数值】
///   · 图标 28dp（AutoAIIcon 的 size），原来是 15dp
///   · 图标与名字间距 8dp（Arrangement.spacedBy(8.dp)）
///   · 名字 labelLargeEmphasized = 14sp / w600，maxLines 2 省略
///   · 颜色用正文色（onSurface），不再半透明压到背景里
///   · 整行在消息最顶部（3.2.0 是 content 之前的独立 Row）
class _ModelHeader extends StatelessWidget {
  const _ModelHeader({this.model});

  final String? model;

  @override
  Widget build(BuildContext context) {
    final name = (model == null || model!.trim().isEmpty)
        ? 'AI'
        : model!.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 3.2.0：AutoAIIcon(modifier = Modifier.size(28.dp))
          AutoModelLogo(name: name, size: 28),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              // 3.2.0：labelLargeEmphasized
              style: TextStyle(
                fontSize: 14,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: AColors.inkSoft,
              ),
            ),
          ),
        ],
      ),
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

/// 思考内容体（放进 CotStep.content）。
///
/// 【为什么独立成一个组件】
///   ChainOfThought 的时间线已经提供卡片外壳和 label 行，
///   这里只负责「内容怎么画」，不再自带第二层卡片。
///
///   所以：
///     · isPreview = true  限高 100dp + 内部滚动 + 上下 64px 渐隐
///                         （3.2.0 ChatMessageReasoning.kt:132-172）
///     · isPreview = false 完整平铺，随外层列表滚
///
/// 【状态由谁管】
///   本组件只按传入的 isPreview 渲染。
///   preview / expanded 的切换权在 CotStep 的 _open（_StepTileState）。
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
        // 3.2.0：ReasoningContent 用 bodySmall × fontSizeRatio
        //   bodySmall = 12sp / lineHeight 16sp = 1.33
        style: TextStyle(fontSize: 12, height: 1.33, color: AColors.muted),
        // 【3.2.0 ChatMessageReasoning.kt:175】思考内容走 MarkdownBlock，
        //   streaming = loading，流式中不补全的语法也不闪。
        child: MdView(
          data: widget.text.trim(),
          selectable: false,
          streaming: widget.isPreview,
        ),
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

/// 【2026-12-10】任务规划锚定浮层内容：像加号那样长出来的浮层里展示模型规划。
/// 走 showAnchoredPopup，动画由外部 anim 驱动；关闭靠 dismiss.value=true。
class _PlanPopupBody extends StatelessWidget {
  const _PlanPopupBody({
    required this.plan,
    required this.transition,
    required this.dismiss,
  });

  final List<(String, String, String)> plan; // (id, text, status)
  final Animation<double> transition;
  final ValueNotifier<bool> dismiss;

  void _close() => dismiss.value = true;

  @override
  Widget build(BuildContext context) {
    final reveal = Curves.easeOutCubic
        .transform(((transition.value - 0.05) / 0.5).clamp(0.0, 1.0));
    return Opacity(
      opacity: (reveal * 1.4).clamp(0.0, 1.0),
      child: Transform.translate(
        offset: Offset(0, (1 - reveal) * 10),
        child: Container(
          padding: const EdgeInsets.fromLTRB(
              QSpace.lg, QSpace.md, QSpace.lg, QSpace.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(Icons.checklist_outlined, size: 17, color: AColors.accent),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('任务规划',
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                ),
                InkWell(
                  onTap: _close,
                  borderRadius: BorderRadius.circular(999),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 16, color: AColors.muted),
                  ),
                ),
              ]),
              const SizedBox(height: QSpace.md),
              if (plan.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: QSpace.lg),
                  child: Text(
                    '当前没有任务规划。AI 执行多步任务时会自动创建计划。',
                    style: TextStyle(fontSize: 13, color: AColors.muted),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < plan.length; i++)
                          _planRow(i, plan[i].$1, plan[i].$2, plan[i].$3),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 单行规划：按 status 显示勾选/进行中/待办（照一代侧栏 planItems 语义）。
  Widget _planRow(int index, String id, String text, String status) {
    final done = status == 'done';
    final inProgress = status == 'in_progress';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
              color: done
                  ? AColors.success.withValues(alpha: 0.18)
                  : inProgress
                      ? AColors.accent.withValues(alpha: 0.18)
                      : AColors.accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Center(
              child: done
                  ? Icon(Icons.check, size: 12, color: AColors.success)
                  : Text('${index + 1}',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: inProgress ? AColors.accent : AColors.muted)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                color: done ? AColors.muted : AColors.ink,
                decoration: done ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
          if (inProgress)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text('进行中',
                  style: TextStyle(fontSize: 10, color: AColors.accent)),
            ),
        ],
      ),
    );
  }
}

/// 文件大小人类可读（附件路径提示用）。
String _humanSize(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  if (n < 1024 * 1024 * 1024) return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(n / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}
