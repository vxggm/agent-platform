// 对话控制器：把 AI 客户端、事件累加器、会话消息串起来。
//
// 【这是「让对话真正跑起来」的核心】
//   之前 chat_page 只吃静态 List<ChatMessageVM>，现在换成
//   由本控制器驱动的动态列表。
//
// 【状态机】
//   idle ──send()──> streaming ──Finish──> idle
//                       │
//                       └──error──> error ──retry()──> streaming
//
// 【为什么要节流】
//   SSE 每几毫秒就来一个 chunk，直接 setState 会把 UI 打满。
//   这里用 16ms（约 60fps）合并一次通知，肉眼完全流畅。
import 'dart:async';
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart';

import '../../agent/agent_loop.dart';
import '../../agent/memory_store.dart';
import '../../agent/tool_protocol.dart';
import '../../agent/tool_registry.dart';
import '../../ai/ai_client.dart';
import '../../ai/agent_attachment.dart';
import '../../ai/message_accumulator.dart';
import '../../ai/context_compressor.dart';
import '../../ai/title_generator.dart';
import '../../ai/models.dart';
import '../../data/context_budget.dart';
import '../../data/character_card_store.dart';
import '../../data/app_log.dart';
import '../../data/session_store.dart';
import '../../data/workspace_store.dart';

/// 对话状态。
enum ChatPhase { idle, streaming, error }

/// 一条可渲染的消息。
class ChatMessage {
  ChatMessage({
    required this.id,
    required this.isUser,
    required this.message,
    this.errorText,
    this.streaming = false,
    this.systemNotice = false,
  });

  final String id;
  final bool isUser;

  /// 系统提示消息（不是用户说的，也不是 AI 说的）。
  ///
  /// 【为什么要这个标记】
  ///   绑定/解绑工作区时，要在消息流里留一条**看得见的提示**
  ///   （「工作区已切换到 /sdcard/xxx」），让用户和 AI 都清楚环境变了。
  ///   之前只往请求里塞一段隐藏文本（_workspaceContextMessage），
  ///   UI 上一点痕迹都没有 —— 主人说「实际上会话也没有」就是这个。
  ///
  ///   这类消息：
  ///     · 渲染成居中的小字提示条（不是气泡）
  ///     · 会进历史、会随会话落盘
  ///     · 发给模型时按 system 角色（不是 user，避免污染对话）
  final bool systemNotice;

  /// 消息本体（部件化）。
  UIMessage message;

  /// 出错时显示的文字（红字）。
  String? errorText;

  /// 是否还在流式输出。
  bool streaming;

  /// 正文纯文本（Markdown 源）。
  String get text => message.textContent;

  /// 思考内容拼接。
  String get reasoning => message.reasoningContent;

  /// 是否还有未完成的思考。
  bool get hasStreamingReasoning => message.hasStreamingReasoning;
}

/// 对话控制器。一个会话一个实例。
class ChatController extends ChangeNotifier {
  ChatController({
    required this.config,
    AiClient? client,
    String? sessionId,
    String? title,
  })  : _client = client ?? AiClient(),
        sessionId = sessionId ??
            's${DateTime.now().microsecondsSinceEpoch}',
        sessionTitle = title ?? '新对话';

  /// 【会话工作区（主人 2026-12-07 升级：自定义工作区 + 保缓存）】
  ///
  /// 每个对话绑定一个工作目录，用于：
  ///   · 终端启动时的初始 cwd
  ///   · 工具读写文件的根目录
  ///
  /// 【2026-12-07 关键改造：不再写进 system prompt】
  ///   工作区路径以前拼进 systemPrompt，每会话不同 → systemPrompt 每次变，
  ///   prompt cache 全部失效（主人明确指出「提示词跟着发导致缓存丢失」）。
  ///   现在照二代做法：工作区信息作为**一条补充消息**（workspace-context）
  ///   注入 messages，systemPrompt 保持恒定 → 缓存命中。
  ///
  /// 【自定义工作区】
  ///   _customWorkspace != null 时用它（用户在加号里绑定），
  ///   否则用默认会话工作区（WorkspaceStore.forSession）。
  String? _workspacePath;

  /// 用户自定义绑定的工作区（null = 用默认会话工作区）。
  String? _customWorkspace;

  /// 当前会话工作区的绝对路径（null = 尚未初始化）。
  String? get workspacePath => _workspacePath;

  /// 是否用了自定义工作区（UI 显示用）。
  bool get hasCustomWorkspace =>
      _customWorkspace != null && _customWorkspace!.isNotEmpty;

  /// 绑定自定义工作区（用户在加号里选目录）。
  ///
  /// 切换后：
  ///   1. 更新终端 cwd / 工具根目录（_workspacePath）
  ///   2. 注入一条「工作区已更新」提示消息，让 AI 知道路径变了
Future<void> bindWorkspace(String path) async {
    final dir = Directory(path);
    if (!dir.existsSync()) {
      try {
        await dir.create(recursive: true);
      } catch (_) {}
    }
    _customWorkspace = path;
    _workspacePath = path;
    // 重建工具注册表的工作区根（终端/文件工具指向新目录）
    _agentRegistry?.rebindWorkspace(path);
    // 标记「本轮要告诉 AI 路径变了」（进请求，保持 prompt cache 语义）
    _workspaceChangedNotice = path;
    // 【2026-12-08 修「绑了没反应」】同时插一条**看得见**的系统提示。
    //   之前只设 _workspaceChangedNotice，UI 上零痕迹，用户以为没生效。
    _appendWorkspaceNotice('工作区已切换：$path');
    notifyListeners();
    // 【2026-12-12】立即落盘，重启/切会话后能恢复这个绑定。
    flush();
  }
  /// 恢复默认会话工作区（取消自定义绑定）。
  Future<void> resetWorkspace() async {
    _customWorkspace = null;
    _workspacePath = null;
    await ensureWorkspace();
    _agentRegistry?.rebindWorkspace(_workspacePath ?? '');
    _workspaceChangedNotice = _workspacePath ?? '';
    _appendWorkspaceNotice('已恢复默认工作区：${_workspacePath ?? ''}');
    notifyListeners();
    flush(); // 恢复默认也要清掉已落盘的自定义绑定
  }

  /// 往消息流里插一条「系统提示」（居中提示条，不是气泡）。
  ///
  /// 【为什么放在 _messages 里而不是 SnackBar】
  ///   SnackBar 一闪就没、切会话就丢；工作区绑定是**环境变更事件**，
  ///   必须留在会话历史里，用户回头翻能看见，AI 下次请求也能读到
  ///   （见 _toWireMessage 里 systemNotice 走 system 角色）。
  void _appendWorkspaceNotice(String text) {
    final msg = ChatMessage(
      id: 'notice-${DateTime.now().microsecondsSinceEpoch}',
      isUser: false,
      systemNotice: true,
      message: UIMessage(
        role: MessageRole.system,
        parts: [TextPart(text)],
      ),
    );
    _messages.add(msg);
    notifyListeners();
  }

  /// 本轮是否要发「工作区已更新」提示（发完清空）。
  String? _workspaceChangedNotice;

  /// 确保工作区目录存在并缓存路径（幂等，可重复调）。
  Future<String> ensureWorkspace() async {
    final cached = _workspacePath;
    if (cached != null && cached.isNotEmpty) return cached;
    if (_customWorkspace != null && _customWorkspace!.isNotEmpty) {
      _workspacePath = _customWorkspace;
      return _customWorkspace!;
    }
    final ws = await WorkspaceStore.instance.forSession(sessionId);
    _workspacePath = ws.path;
    return ws.path;
  }

  /// 本会话的 system prompt（用户配置 + **全局恒定**的工具链说明）。
  ///
  /// 【2026-12-07 保缓存关键】工作区路径**不再**进这里！
  ///   以前每会话路径不同 → systemPrompt 变化 → prompt cache 全部失效。
  ///   现在只放全局恒定的工具链段（所有会话都一样），工作区信息改走
  ///   [_workspaceContextMessage] 补充消息。systemPrompt 稳定 → 缓存命中。
  ProviderConfig buildConfigWithWorkspace() {
    final sections = <String>[];
    final toolchainSection = _toolchainPromptSection();
    if (toolchainSection.isNotEmpty) sections.add(toolchainSection);
    sections.add(AgentAttachments.promptHint);
    final base = config.systemPrompt ?? '';
    final extra = sections.join('\n\n');
    final merged = base.isEmpty ? extra : '$base\n\n$extra';
    return config.copyWith(systemPrompt: merged);
  }

  /// 工作区补充消息（二代 workspace-context 机制的等价物）。
  ///
  /// 【为什么要单独一条消息而不是拼进 systemPrompt】
  ///   主人明确指出「提示词跟着工作区发，导致缓存丢失」。
  ///   工作区路径每会话/每次绑定都不同，放 systemPrompt 会让 prompt cache
  ///   每次失效。改成一条独立的 user 消息附在历史最前：
  ///     · systemPrompt 恒定 → 缓存稳定
  ///     · 二代也是把 workspace 作为 `application/vnd.workspace-context+xml`
  ///       附件注入（见 reference/.../BubbleUserMessageComposable.dart:690），
  ///       本质是「补充信息消息」，不是系统提示词。
  ///
  /// 【每次都发】即使路径没变也发（内容固定 → 这部分也能被缓存），
  /// 【切换时】把「工作区已更新」的提示并入这条，让 AI 知道路径变了。
  UIMessage? _workspaceContextMessage() {
    final path = _workspacePath;
    if (path == null || path.isEmpty) return null;
    final changed = _workspaceChangedNotice != null;
    _workspaceChangedNotice = null; // 一次性
    final notice = changed
        ? '\n\nThe workspace has just been changed to this directory. '
            'Use the NEW path above from now on.'
        : '';
    final text = '''
[Workspace context — supplementary info, not a user request]
Current working directory: $path
All relative file paths resolve against it. The terminal already starts here.
Deliverables the user should see go in this directory.$notice''';
    return UIMessage(role: MessageRole.user, parts: [TextPart(text)]);
  }

  /// 【2026-12-08 记忆系统】把长期记忆作为补充消息注入对话（不进 systemPrompt，
  ///   保 prompt cache）。AI 用 create_memory 写入，这里让它在后续对话用得上。
  UIMessage? _memoryContextMessage() {
    final block = MemoryStore.instance.contextBlock();
    if (block.isEmpty) return null;
    return UIMessage(role: MessageRole.user, parts: [TextPart(block)]);
  }

  /// 工具链全局目录段（第二全局共享目录）。
  ///
  /// 【为什么要写进提示词】
  ///   之前只做了 /toolchain 路径映射，没告诉 AI 这个目录存在，
  ///   AI 根本不知道有编译工具、也不知道该去读提示文档 —— 主人实测发现。
  ///   这里明确告诉它：工具链在哪、怎么用、JRE/aapt2 在哪。
  String _toolchainPromptSection() {
    final reg = _agentRegistry;
    if (reg == null || reg.toolchainDir.isEmpty) return '';
    final d = reg.toolchainDir;
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    // Android 走 proot 虚拟映射 /toolchain；桌面直接给固定真实目录（不映射）。
    final root = isAndroid ? '/toolchain' : d;
    return '''
## Build Toolchain (global, shared)

A global build toolchain is installed at `$root` (real path: `$d`).
It is shared by all conversations, NOT your workspace. Read `$root/不要乱读写目录.md` for rules.

Available tools (read-only, never modify/delete) — ALL FILES ARE FLAT IN `$root`:
- `$root/aapt2` — Android resource compiler (2.19 / AOSP 35, Cocoon AI build).
- `$root/ecj.jar`, `$root/d8.jar`, `$root/apksigner.jar`, `$root/dexlib2.jar`, `$root/guava.jar`, `$root/util.jar` — Java compile / dex / sign. (NO `compiler/` subdirectory — they are directly in `$root`.)
- `$root/android.jar` — Android API 35 platform jar (use with aapt2 link `-I $root/android.jar`). (NO `platform/` subdirectory.)
- `$root/debug.keystore` — standard debug signing key.
- `$root/不要乱读写目录.md` — read this for rules.

## Extensible build script (shared, editable by AI)

The shared toolchain ships a **default build driver** at `$root/build.sh` (read-only template).
You MAY copy it to your session workspace as `.ide-build.sh` or `.ide/build.sh` and edit it freely
with `ide_edit_file` / `write_file` to define your OWN build pipeline: absolute tool paths,
custom compiler flags, NDK/clang/kotlinc, arbitrary step order. The IDE executes your workspace
script **first** on "完整预览" / "打包 APK"; the built-in pipeline is only a fallback when no
workspace script exists.

Script contract (print at least one OK marker to stdout):
- dex preview: `IDE_DEX_OK: <absolute path to classes.dex>` → IDE launches `IdePreviewActivity` via `DexClassLoader`.
- APK build:   `IDE_APK_OK: <absolute path to app-debug.apk>` → IDE reports success.
- errors:      `IDE_ERROR: <message>` or compiler `file:line` lines → parsed into the error list.
- stdout/stderr stream live into the IDE log panel.

Do NOT modify `$root/build.sh` itself — copy it into the workspace first. Absolute paths only;
never rely on a pre-installed download-card tool beyond what actually exists on disk.

 ${isAndroid ? '''
Java 17 runtime (`java`) is in the proot rootfs. `java -version` works out of the box
(the launcher sets LD_LIBRARY_PATH for the bundled JRE automatically). Java source is
compiled with ecj.jar (a JRE has no javac by design). If java still fails, tell the user
to install "Java 17 runtime (JRE)" via Settings → Download Environment.
''' : 'Java source is compiled with ecj.jar. Use the system `java` if needed.'}

## Native MCP plugin template (C / gcc, OFFLINE)

`$root/mcp/` ships a **C MCP server template** you can compile with the OS's built-in `gcc`
(no uvx/npx, no network, no package download):
- `$root/mcp/MCP编译与发布手册.md` — READ THIS to learn how to build/change/publish an MCP in C.
- `$root/mcp/mcp_server_template.c` — compilable stdio JSON-RPC MCP source (echo + add demo tools).
- `$root/mcp/mcp-server` — prebuilt arm64 static binary (fallback; gcc recompile is preferred).

To make an MCP for the user: copy the .c into your workspace, edit `handle_tools_list` /
`handle_tools_call`, then `gcc -O2 -std=c11 -o my_mcp my_mcp.c`, and register it via `mcp_add`
(transport=stdio, path=<workspace>/my_mcp). Market MCPs use this same C template — installing
one = gcc compile locally. NEVER use uvx/npx/python for MCP anymore.

Rules:
 1. These are compile tools — use them, but never write into `$root` (except reading `$root/mcp/`).
 2. Put your project sources and APK outputs in the Session Workspace above.
 3. To build an APK: aapt2 compile/link (with `-I $root/android.jar`) → ecj → d8 → zip → apksigner.
 ''';
  }

  /// 生成注入到 system prompt 的工作区说明段。
  ///
  /// 【为什么要写进提示词】
  ///   模型不知道自己在哪台设备、哪个目录。不给它这段，
  ///   它会在终端里反复 pwd/ls 探路，或者直接猜一个不存在的路径。
  ///   写清楚之后：
  ///     · 它知道所有相对路径都相对这里
  ///     · 它知道写这里的文件用户能看到
  ///     · 它不会跑去改 /system、/data
  ///
  /// 【为什么纯英文（主人 2026-12-05 定案）】
  ///   之前是中英双语，同一段约束付费两次 token。
  ///   实测英文对中文模型的理解没有损失（中文模型都能读英文），
  ///   所以只留英文一份，省一半 token。
  String _workspacePromptSection(String workspacePath) {
    if (workspacePath.trim().isEmpty) return '';
    final p = workspacePath.trim();
    return '''
## Session Workspace

Your working directory for this conversation:

```
$p
```

Rules:
1. Resolve all relative paths against this directory. Write files here by default.
2. The terminal already starts in this directory; do not cd first.
3. Do not modify system directories outside it (e.g. /system, /data).
4. Put any deliverable the user should see inside this directory.
''';
  }

  /// 本会话的稳定 id（持久化文件名用它）。
  ///
  /// 【为什么 id 在构造时就要定】
  ///   之前完全没有会话概念，导致对话无法落盘 —— 主人反馈的
  ///   「你甚至对话数据都无法持久化」就是这个。现在每个 controller
  ///   天生带一个 id，写盘时直接用。
  final String sessionId;

  /// 会话标题（自动从首条用户消息生成，可在侧栏改）。
  String sessionTitle;

  /// 会话最后更新时间（索引排序用）。
  DateTime _updatedAt = DateTime.now();
  DateTime get updatedAt => _updatedAt;

  /// 当前 provider 配置（可在设置页改）。
  ProviderConfig config;

  final AiClient _client;

  final List<ChatMessage> _messages = [];
  List<ChatMessage> get messages => List.unmodifiable(_messages);

  // ============================================================
  // 显示窗口分页（照一代 ChatStore.windowStartForNewestPages，
  // Operit ChatDisplayWindowPaging 同款：按「用户消息」切页）
  // ============================================================
  //
  // 【为什么不能把整段会话直接丢给 ListView】
  //   长对话（几百上千条，含大段思考/代码块）直接全量渲染，
  //   Markdown 解析 + 布局的成本随条数线性涨，列表一进会话就卡。
  //   分页后只有窗口内的条目参与渲染，UI 成本恒定。
  //
  // 【切页单位是用户消息】
  //   每 DISPLAY_PAGE_TRIGGER_COUNT 条用户消息结束一页 ——
  //   页边界永远落在一次完整提问上，往上翻不会把一问一答劈开；
  //   AI 一轮里插多少工具步骤都不影响页边界。
  static const int _pageTriggerCount = 5;
  static const int _maxDisplayPages = 2;

  /// 当前显示窗口起点。-1 = 未初始化（首次刷新自动锚到最新 2 页）。
  int _windowStart = -1;

  /// 用户是否主动翻过历史。翻过后不再自动重锚窗口，
  /// 避免流式新增时刚补的旧页又被裁掉。
  bool _userPagedBack = false;

  /// 上次窗口计算时的消息总数：数量没变就跳过重算。
  int _lastWindowCalcSize = -1;

  /// 从最新往回数「pageCount 页」的起始下标（含）。
  static int _windowStartForNewestPages(List<ChatMessage> list, int pageCount) {
    if (list.isEmpty) return 0;
    final pages = pageCount < 1 ? 1 : pageCount;
    var cursor = list.length - 1;
    var done = 0;
    while (cursor >= 0 && done < pages) {
      var triggerInPage = 0;
      var pageClosed = false;
      while (cursor >= 0 && !pageClosed) {
        if (list[cursor].isUser) {
          triggerInPage++;
          if (triggerInPage >= _pageTriggerCount) {
            pageClosed = true;
            cursor--; // 本页起点是 cursor
          }
        }
        if (!pageClosed) cursor--;
      }
      if (!pageClosed) cursor = -1; // 走到头了
      done++;
    }
    final s = cursor + 1;
    return s < 0 ? 0 : (s > list.length ? list.length : s);
  }

  /// 在 [beforeIndex] 之前再切一页，返回新窗口起点。
  static int _olderWindowStart(List<ChatMessage> list, int beforeIndex) {
    if (beforeIndex <= 0) return 0;
    final end = beforeIndex > list.length ? list.length : beforeIndex;
    return _windowStartForNewestPages(list.sublist(0, end), 1);
  }

  /// 维护窗口起点。每次 _messages 变化后由 [_recalcWindow] 调用。
  void _recalcWindow() {
    if (_windowStart < 0) {
      _windowStart = _windowStartForNewestPages(_messages, _maxDisplayPages);
      _lastWindowCalcSize = _messages.length;
    } else if (!_userPagedBack) {
      if (_messages.length != _lastWindowCalcSize) {
        _lastWindowCalcSize = _messages.length;
        final newest = _windowStartForNewestPages(_messages, _maxDisplayPages);
        if (newest > _windowStart) _windowStart = newest;
      }
    }
    if (_windowStart < 0) _windowStart = 0;
    if (_windowStart > _messages.length) _windowStart = _messages.length;
  }

  /// 当前窗口内应渲染的消息（分页后的子集）。
  List<ChatMessage> get visibleMessages {
    _recalcWindow();
    return _windowStart == 0
        ? List.unmodifiable(_messages)
        : List.unmodifiable(_messages.sublist(_windowStart));
  }

  /// 窗口之前是否还有更早的消息（顶部「加载更早」按钮的开关）。
  bool get hasOlderMessages {
    _recalcWindow();
    return _windowStart > 0;
  }

  /// 向上补一页历史。
  ///
  /// 【逐条照抄一代 ChatActivity.loadOlderPage():3082】
  ///   · loadingOlder 防重入：上一页还没算完不接新请求
  ///   · userPagedBack = true：翻过历史后窗口不再被流式自动重锚裁掉
  ///   · 记录补页前的窗口长度 previousCount，补完后算 added
  ///     —— UI 拿它把列表滚到「新补的第一条」，视线不跳
  ///   · 起点 coerceIn(0, all.size)：恢复/删除消息后旧起点可能越界
  bool _loadingOlder = false;

  /// 最近一次补页新增的条数（UI 用它做滚动锚定）。
  int olderPageAdded = 0;

  /// 补页锚定信号：每次自增代表一次新的滚动请求（同一下标也能重复触发）。
  int olderScrollSignal = 0;

  bool get isLoadingOlder => _loadingOlder;

  void loadOlderMessages() {
    if (_loadingOlder) return;
    _recalcWindow();
    if (_windowStart <= 0) {
      // 没有更早的了：照原版把 hasOlder 置 false（getter 会算出 false）
      return;
    }
    _loadingOlder = true;
    _userPagedBack = true;
    final previousStart = _windowStart;
    final previousCount = _messages.length - previousStart;
    final nextStart = _olderWindowStart(_messages, previousStart);
    _windowStart = nextStart.clamp(0, _messages.length);
    _loadingOlder = false;
    // 新补进来的条数 = 新窗口长度 - 旧窗口长度
    olderPageAdded = (_messages.length - _windowStart) - previousCount;
    if (olderPageAdded < 0) olderPageAdded = 0;
    olderScrollSignal++;
    notifyListeners();
  }

  // ============================================================
  // 消息搜索 + 跳转（方案 C：先分页把目标拉进窗口，再定位）
  // ============================================================

  /// 搜索命中结果（供搜索面板展示）。
  List<ChatSearchHit> searchMessages(String query) {
    final q = normalizeSearchText(query);
    if (q.isEmpty) return const <ChatSearchHit>[];
    final lower = q.toLowerCase();
    final hits = <ChatSearchHit>[];
    for (var i = 0; i < _messages.length; i++) {
      final m = _messages[i];
      // 只搜正文和思考，不搜工具 JSON（噪声太大，命中率低）
      final body = normalizeSearchText(m.text);
      if (body.isEmpty) continue;
      final idx = body.toLowerCase().indexOf(lower);
      if (idx < 0) continue;
      hits.add(ChatSearchHit(
        index: i,
        messageId: m.id,
        isUser: m.isUser,
        preview: buildSearchPreview(body, idx, q.length),
      ));
    }
    return hits;
  }

  /// 【方案 C 核心】跳到指定消息：先把窗口扩到包含它，再返回窗口内下标。
  ///
  /// 【为什么要扩窗口而不是直接算偏移】
  ///   分页机制下，窗口外的消息**根本没在 UI 里挂载**，
  ///   拿不到它的实际高度，也就无法算出准确的滚动偏移。
  ///   唯一正确的做法：把窗口起点一直往前推到包含目标消息，
  ///   让它真正被渲染出来，再让 UI 去定位。
  ///
  /// 【为什么不一次扩到底】
  ///   逐页扩（每次 loadOlderMessages 一页）能保持「每页 5 次提问」
  ///   的分页语义；一次性扩到底会让超长会话瞬间挂载几千行，直接卡死。
  ///   所以这里循环调用分页，最多 [maxPages] 页，防止极端情况死循环。
  ///
  /// 返回：目标消息在 visibleMessages 里的下标（-1 = 没找到）。
  int revealMessage(String messageId, {int maxPages = 200}) {
    _recalcWindow();
    var targetIndex = _messages.indexWhere((m) => m.id == messageId);
    if (targetIndex < 0) return -1;

    // 已经在窗口内 → 直接算相对下标
    if (targetIndex >= _windowStart) {
      return targetIndex - _windowStart;
    }

    // 在窗口外（更早）→ 逐页往前扩，直到把它包进窗口
    var pages = 0;
    while (_windowStart > 0 && targetIndex < _windowStart && pages < maxPages) {
      final before = _windowStart;
      loadOlderMessages();
      pages++;
      // 分页没进展说明到头了，避免死循环
      if (_windowStart >= before) break;
    }

    _recalcWindow();
    if (targetIndex < _windowStart) return -1; // 仍然没进来（异常兜底）
    return targetIndex - _windowStart;
  }

  /// 重锚到最新（照原版 onReturnToLatest / floatingSend / 清记录）：
  ///   userPagedBack = false + windowStartIndex = -1 → 下次刷新自动落最新 2 页。
  void reanchorWindow() {
    _userPagedBack = false;
    _windowStart = -1;
    _lastWindowCalcSize = -1;
    _recalcWindow();
    notifyListeners();
  }

  ChatPhase _phase = ChatPhase.idle;
  ChatPhase get phase => _phase;
  bool get isBusy => _phase == ChatPhase.streaming;

  String? _lastError;
  String? get lastError => _lastError;

  /// 最近一次的 token 用量（底栏显示）。
  TokenUsage? _lastUsage;
  TokenUsage? get lastUsage => _lastUsage;

  StreamSubscription<StreamChunk>? _sub;

  // ============================================================
  // Agent 层（工具循环）
  // ============================================================
  //
  // 【一代语义】send → startTurn → request（agentic loop）：
  //   非流式带工具请求 → tool_calls → 执行 → 回灌 → 循环 → 正文。
  //   一个 turn 内所有轮次的 parts 按到达顺序追加进**同一条** assistant
  //   消息 —— 二代等价实现：AgentLoop 事件映射成 ToolPart/TextPart
  //   追加进占位消息的 UIMessage.parts。
  //
  // 【什么时候走 Agent 循环 vs 纯流式】
  //   · 有工具可用（specs 非空，即装了 rootfs 的 Android / 桌面）→ Agent 循环
  //   · 无工具（未装环境 / Web）→ 原流式直调（行为与之前完全一致）
  ToolRegistry? _agentRegistry;
  AgentLoop? _agentLoop;

  /// 公开只读入口（终端页要拿 ProotTerminal 接管常驻 shell）。
  ToolRegistry? get agentRegistry => _agentRegistry;

  /// 【2026-12-09】当前任务规划（加号面板计数用；AI 用 plan 工具创建）。
  List<(String, String)> get plan {
    final reg = _agentRegistry;
    if (reg == null) return const [];
    return reg.plan.map((e) => (e['id'] ?? '', e['text'] ?? '')).toList();
  }

  /// 【2026-12-10】带状态的规划（规划浮层勾选用）。
  /// 每项 = (id, text, status)，status: pending / in_progress / done。
  List<(String, String, String)> get planWithStatus {
    final reg = _agentRegistry;
    if (reg == null) return const [];
    return reg.plan
        .map((e) => (
              e['id'] ?? '',
              e['text'] ?? '',
              e['status'] ?? 'pending',
            ))
        .toList();
  }

  /// 注入工具注册表（main.dart 在部署 native 后调用）。
  /// null = 本会话没有 Agent 能力，纯流式。
  void attachAgentRegistry(ToolRegistry registry) {
    _agentRegistry = registry;
    // AI 调 plan 工具时刷新 UI（加号面板计划条数随之更新）。
    registry.onPlanChanged ??= notifyListeners;
    // 【2026-12-19】ask_user：ToolRegistry 通过 controller 的回调弹 UI。
    //   onAskUser 由 LiveChatPage 注册（有 context 才能弹 sheet）。
    registry.onAskUser ??= (args) =>
        onAskUser?.call(args) ?? Future.value('{"answer":"当前界面不支持询问"}');
  }

  /// 当前流式消息的累加器（用于中断时保留已收到的内容）。
  StreamMessageAccumulator? _acc;
  ChatMessage? _streamingMessage;

  /// 【已固化前缀（2026-12-05 三修，照 3.2.0 单一有序 parts）】
  ///
  /// 语义：一条助手消息的 parts = `_settled + 本轮 acc 快照`。
  ///
  /// 【为什么要有它】
  ///   Agent 多轮循环里，每一轮的正文/思考/工具要按**真实时间序**拼进
  ///   同一条消息。之前两版都在「从 parts 里反推哪一段是本轮快照」：
  ///     · keep 非文本 → 历史正文被丢弃
  ///     · indexWhere(第一个 Text) 当边界 → 第 2 轮时 head 变空，
  ///       前轮内容整段被吞（主人报的「正文夹在工具流中间就被吞」）
  ///   反推边界必然出错。现在改为**由事件明确告知边界**：
  ///     AgentRoundEndEvent → 本轮快照并入 _settled，acc.clear()
  ///   之后每个 chunk 只重画 `_settled + 本轮快照`，
  ///   既不会吞、也不会重复。
  ///
  /// 【生命周期】
  ///   每次 send() / regenerate() 新建消息时清空；
  ///   stop() 时把当前 acc 快照也并入（中断也要保留已产出内容）。
  List<UIMessagePart> _settled = <UIMessagePart>[];

  /// 【工具结果精确回填下标（2026-12-05 修「每轮第二个工具无结果」）】
  ///
  /// 【为什么不能靠 toolCallId 反查】
  ///   AgentToolEndEvent 原来用 indexWhere(toolCallId == result.id) 回填，
  ///   但一些中转站/上游对同一响应的多个 tool_calls 给**相同或空 id**，
  ///   于是第 2 个工具的 End 又命中第 1 个 ToolPart → 第 2 个永远无结果。
  ///   原版 Operit2 把 tool / tool_result 当两个独立 part 顺序 append，
  ///   压根不回填，所以没这个问题。
  ///   AgentLoop 是严格 start→execute→end 串行（for 循环 await），
  ///   start 时记录刚加进 _settled 的下标，end 时按下标精确回填即可。
  int? _activeToolSettleIndex;

  /// 进行中那次 send() 的完成信号。
  ///
  /// 【为什么提到字段层】
  ///   原来它是 send() 里的局部 Completer：只有 onDone/onError 能完成，
  ///   stop() 碰不到它 → 中断后 send() 永远挂在 await 上，
  ///   finally 不执行、isBusy 降不下来。详见 stop() 的注释。
  Completer<void>? _completer;

  /// 当前这一轮流式输出的代号。
  ///
  /// 【为什么需要它】
  ///   中断 / 立刻再发一句之后，旧那轮的网络回调可能还会到达
  ///   （onData / onError / onDone 各来一次）。没有代号的话：
  ///     · 迟到的 chunk 会把已中断的消息又写长一截
  ///     · 迟到的 onDone 会把新一轮的 _phase 误置成 idle
  ///     · 旧 send() 的 finally 会把新一轮的 _sub / _completer 清成 null
  ///       → 新一轮再也收不到「停止」信号
  ///   每次 send() 取号，stop() 与下一次 send() 都 ++，回调一发号即失效。
  int _streamGen = 0;

  /// 本会话标题是否已由 AI 生成过（一代 isTitleAutoGenerated 的等价物）。
  ///
  /// 【为什么要这个标记】
  ///   一代 ChatActivity:2229 的判定是「本会话从未自动命名过」才触发。
  ///   没有这个标记的话，每轮对话都会重新命名，用户手动改的标题也会被覆盖。
  bool _titleAutoGenerated = false;

  /// 用户是否手动改过标题（一代 isTitleLocked）。
  ///   手动改过就永久不再自动覆盖。
  bool _titleLocked = false;

  /// 标题生成器（懒建，避免每个 controller 都开一个 http client）。
  TitleGenerator? _titleGen;

  /// 【2026-12-12】标题变化回调（含手动改名 / AI 自动命名）。
  /// main.dart 收到后 _reloadSessions() + setState()，让侧栏和顶栏立刻刷新。
  /// 之前 notifyListeners() 只通知对话页本身，main 的 build 不重跑 →
  /// 侧栏 _sessions / 顶栏 title 都是旧值，主人以为"标题没生成"。
  VoidCallback? onTitleChanged;

  /// 【2026-12-19】桌面快捷方式「拍照问 AI」：LiveChatPage 注册相机触发，
  /// main 收到 shortcut 后调用，走和加号相机完全一样的拍照链路。
  VoidCallback? onTakePhotoRequested;

  /// 【2026-12-19】ask_user 工具 UI：LiveChatPage 注册，ToolRegistry 调用。
  /// 返回用户选择的 JSON 字符串。
  Future<String> Function(Map<String, dynamic> args)? onAskUser;

  /// 标记「标题已被用户手动设置」，之后 AI 不再覆盖。
  void lockTitle(String title) {
    sessionTitle = title;
    _titleLocked = true;
    notifyListeners();
    flush();
  }

  /// 公开的自动命名入口（供打开已有会话时调用，照一代 ChatActivity:792）。
  /// 一代："Existing conversations can obtain a subject title immediately on open."
  Future<void> maybeAutoTitle() => _maybeAutoTitle();

  /// 触发 AI 自动命名（对应一代 maybeAutoTitle）。
  ///
  /// 【触发条件，逐条照一代 ChatActivity:2221-2257】
  ///   1. 已经在跑 → 直接返回（防重入，同一次收尾可能被多次调用）
  ///   2. 已经 AI 命名过 → 返回
  ///   3. 用户手动改过标题 → 返回（绝不覆盖用户的决定）
  ///   4. 至少要有一条 assistant 回复，否则模型没素材
  ///
  /// 【失败静默】
  ///   网络错误、解析失败、超时 —— 全部吞掉，保留占位标题。
  ///   一代也是 runCatching{}.getOrNull()，不打扰用户。
  Future<void> _maybeAutoTitle() async {
    if (_titleAutoRunning) return;
    if (_titleAutoGenerated) return;
    if (_titleLocked) return;

    final hasReply = _messages.any((m) => !m.isUser && m.text.trim().isNotEmpty);
    if (!hasReply) {
      appLog.w('autoTitle', '跳过：没有 assistant 回复（无可总结素材）');
      return;
    }

    // 配置不完整（没 key / 没 baseUrl）时不可能成功，直接跳过，
    // 否则会发一个必然失败的请求，白白等 20 秒超时。
    if (config.apiKey.trim().isEmpty || config.baseUrl.trim().isEmpty) {
      appLog.w('autoTitle', '跳过：config 缺 apiKey/baseUrl（apiKey=${config.apiKey.isEmpty ? "空" : "有"} baseUrl=${config.baseUrl.isEmpty ? "空" : "有"}）');
      return;
    }
    appLog.i('autoTitle', '触发自动命名：${_messages.length} 条消息，provider=${config.kind.label}');

    _titleAutoRunning = true;
    final sid = sessionId;
    final snapshot = List<ChatMessage>.from(_messages);

    try {
      final gen = _titleGen ??= TitleGenerator();
      // 映射成 TitleSourceMessage：ai/ 层不依赖 ui/ 层，避免循环 import
      final src = snapshot
          .map((m) => TitleSourceMessage(isUser: m.isUser, text: m.text))
          .toList();
      // 【2026-12-18 修】标题请求用与主请求完全一致的配置（含工作区 systemPrompt），
      // 否则 hub/官方渠道对「无 system 的裸请求」可能返回非 TextDelta 结构 → 标题静默失败。
      final title = await gen.generate(
        messages: src,
        config: buildConfigWithWorkspace(),
      );

      // 期间用户可能切了会话、或手动改了标题 —— 都要放弃写入
      if (!_titleAutoRunning || sessionId != sid) return;
      if (_titleLocked) return;
      if (title == null || title.isEmpty) {
        appLog.w('autoTitle', '模型返回空标题（请求成功但解析为空）');
        return;
      }

      sessionTitle = title;
      _titleAutoGenerated = true;
      appLog.i('autoTitle', '自动命名成功：$title');
      notifyListeners();
      // 【必须 await flush】否则侧栏索引里的标题还是旧的，
      // 重启后看不到新名字 —— 这就是「AI 生成未生效」的表现之一。
      await flush();
      // 【2026-12-12】通知 main 刷新侧栏 + 顶栏（notifyListeners 不够）。
      onTitleChanged?.call();
    } catch (e) {
      appLog.w('autoTitle', '自动命名请求失败：$e');
    } finally {
      if (sessionId == sid) _titleAutoRunning = false;
    }
  }

  /// 防重入标记。
  bool _titleAutoRunning = false;

  // 节流：16ms 内多次变化只通知一次
  Timer? _notifyTimer;
  bool _notifyPending = false;

  void _notifyThrottled() {
    if (_notifyPending) return;
    _notifyPending = true;
    _notifyTimer ??= Timer(const Duration(milliseconds: 16), () {
      _notifyPending = false;
      _notifyTimer = null;
      notifyListeners();
    });
  }

  // ============================================================
  // 持久化
  // ============================================================
  //
  // 【策略】
  //   · 流式期间：500ms 防抖，最多每 0.5s 落一次盘（不能每 16ms 写文件，
  //     那会把闪存写爆，也会卡主线程）
  //   · 流式结束 / 出错 / 中断：立即 flush
  //   · clear()：写一个空会话（不删文件，保留可回滚）
  //   · 每条消息落盘时不带 streaming 标记 —— 重启后不应又「装成在生成」
  //
  // 【为什么单独包一层 _persist 而不是散在各处 await】
  //   调用方（send/onDone/...）不该被写盘阻塞，也不该关心失败。
  //   这里统一 fire-and-forget，并用 _persisting 串行化，避免两次写
  //   交叉把文件写坏（原子写已经防了一半，串行更稳）。

  Timer? _persistTimer;
  bool _persisting = false;
  bool _persistQueued = false;

  /// 生成快照用于落盘（过滤掉临时 streaming 标记）。
  List<StoredMessage> _snapshotForDisk() {
    return _messages
        .map((m) => StoredMessage(
              id: m.id,
              message: m.message,
              errorText: m.errorText,
            ))
        .toList();
  }

  /// 立即写盘（串行化）。
  Future<void> flush() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_persisting) {
      _persistQueued = true;
      return;
    }
    _persisting = true;
    try {
      _updatedAt = DateTime.now();
      final msgs = _snapshotForDisk();

      // ---- 顺序说明（2026-12-04 调整）----
      //   必须先写索引再写消息：saveMessages 会把 title 写进会话文件
      //   （一代格式要求有 title 字段），而它从索引里读 title。
      //   如果先写消息，新会话的索引还不存在 → title 写成空串，
      //   一代导出/二代导入时标题会丢。
      //   2) 索引
      final last = msgs.isEmpty
          ? ''
          : msgs.last.message.textContent.replaceAll(RegExp(r'\s+'), ' ').trim();
      await SessionStore.upsertMeta(SessionMeta(
        id: sessionId,
        title: sessionTitle,
        updatedAt: _updatedAt,
        messageCount: msgs.length,
        preview: last.length <= 40 ? last : '${last.substring(0, 40)}…',
        // 【2026-12-12】自定义工作区随会话落盘，重启/切换不丢。
        customWorkspace: _customWorkspace ?? '',
        // 【2026-12-18】标题是否已 AI 生成，持久化（照一代 isTitleAutoGenerated）
        titleAutoGenerated: _titleAutoGenerated,
      ));

      // 1) 消息体（此时索引已有 title，能正确写进会话文件）
      await SessionStore.saveMessages(
        sessionId,
        msgs,
        title: sessionTitle,
      );
      // 3) 分支库（v2：真正持久化，重启/切会话不丢）
      await SessionStore.saveBranches(
        sessionId,
        {
          for (final e in _branchStore.entries)
            e.key: e.value
                .map((m) => StoredMessage(
                      id: m.id,
                      message: m.message,
                      errorText: m.errorText,
                    ))
                .toList(),
        },
        _replyToUserKey,
        _activeBranch,
      );
    } catch (_) {
      // 持久化失败绝不影响对话本身（存储满 / 权限异常等）
    } finally {
      _persisting = false;
      if (_persistQueued) {
        _persistQueued = false;
        // 递归下一轮，把排队期间的最新状态写下去
        await flush();
      }
    }
  }

  /// 防抖写盘：500ms 内多次调用只写一次。
  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 500), flush);
  }

  /// 发送一条用户消息并开始流式接收。
  Future<void> send(String text) async {
    await sendWithImages(text, const []);
  }

  /// 发送文本 + 图片（多模态）。
  ///
  /// 【为什么单独开一个方法而不是给 send 加可选参数】
  ///   send(text) 被大量地方调用（输入框、发送不请求回答等），
  ///   保持原签名不动，避免所有调用点都要改。
  ///
  /// 【图片格式】
  ///   [dataUrls] 里每个必须是 data:image/xxx;base64,.... 形式。
  ///   AiClient 对 OpenAI / Claude 都把 data URL 转成各自的 base64 结构，
  ///   所以这里不用关心具体 provider。
  Future<void> sendWithImages(
    String text,
    List<String> dataUrls,
  ) async {
    final trimmed = text.trim();
    // 只有图片没有文字也算合法消息
    if ((trimmed.isEmpty && dataUrls.isEmpty) || isBusy) return;

    // 【工作区就绪】发消息前确保本会话工作区已存在，
    //   否则 buildConfigWithWorkspace() 拿不到路径，
    //   提示词里的「会话工作区」段落就不会出现。
    //   幂等且缓存，重复调代价只是一次字段读。
    try {
      await ensureWorkspace();
    } catch (_) {
      // 工作区建不出来不能阻断发消息
    }

    // 照原版 floatingSend / send()：发新消息前重置分页窗口
    //   userPagedBack = false + windowStartIndex = -1，
    //   否则用户在翻历史时发消息，新消息会被裁出窗口。
    _userPagedBack = false;
    _windowStart = -1;

    // 1. 落用户消息
    // 首条用户消息 → 先给一个**临时占位标题**（截断第一句）。
    //
    // 【为什么要保留这个临时标题】
    //   一代 ChatActivity 也是这么做的：先把第一句截断当占位，
    //   等 AI 首轮回复收尾后，再用 requestAutoTitle 生成真正的标题覆盖它。
    //   好处是侧栏立刻有东西可看，不会一直挂着「新对话」。
    //
    //   真正的 AI 标题在 send() 收尾时调用 _maybeAutoTitle() 生成。
    final isFirstUserMsg = !_messages.any((m) => m.isUser);
    if (isFirstUserMsg) {
      // 纯图片消息没有文字，占位标题给「图片对话」而不是空
      sessionTitle = placeholderTitle(
        trimmed.isEmpty ? '图片对话' : trimmed,
      );
      _titleAutoGenerated = false; // 还没被 AI 命名过
    }

    _messages.add(ChatMessage(
      id: 'u-${DateTime.now().microsecondsSinceEpoch}',
      isUser: true,
      message: UIMessage(
        role: MessageRole.user,
        // 【顺序：图片在前，文本在后】
        //   AiClient._toOpenAiMessage 会产出
        //   [{'type':'text',...}, {'type':'image_url',...}...]
        //   文本放前面各家模型识别率更高；纯图消息则只有 image_url。
        parts: [
          if (trimmed.isNotEmpty) TextPart(trimmed),
          for (final url in dataUrls) ImagePart(url),
        ],
        createdAt: DateTime.now(),
      ),
    ));
    notifyListeners();
    // 用户消息立即落盘：哪怕后续流失败，用户输入也不该丢
    await flush();

    await _startAssistantTurn();
  }

  /// 【诊断】最近一次真正发给模型的请求里，有多少张图片。
  ///
  /// 【为什么需要它（2026-12-04 主人实测）】
  ///   主人：「UI 上面都显示那个图片发送出去了，但 AI 压根收不到」
  ///         「每个对话只要发送过一次之后，第二次都无法发送」
  ///   可能存在两种状态，肉眼完全分不清：
  ///     · UI 层 _messages 里有 ImagePart（缩略图能显示）
  ///     · 真正发出去的 wire 里有没有 image_url（模型看到的）
  ///   这个字段就是后者 —— 由 wire 消息实际统计得出，不是猜。
  ///   UI 把它显示在 SnackBar 上，一眼就能对比：
  ///     「UI 有 1 张，wire 有 0 张」→ 就是转换层丢了；
  ///     「wire 有 1 张但模型说没看到」→ 才轮到网关/模型端。
  int lastWireImageCount = 0;

  /// 最近一次 wire 里图片的粗略字节量（base64 长度），用于判断是否超大。
  int lastWireImageBytes = 0;

  /// 统计一组 wire 消息里的图片数量与体量。
  ///
  /// 【只统计最后一条 user（2026-12-04 第二次修正）】
  ///   原来全量累加，history 里的旧图也算进去 —— 于是第二轮起总是显示
  ///   「2 张 / 3 张」，看起来「图片明明在 wire 里」，把排查方向骗去网关。
  ///   但真正决定模型看不看得见图的，是最后那条 user 消息。
  ///   所以这里只量它：显示 0 张 = 当前这条真的没带图；显示 1 张 = 图在里面。
  void _measureWire(List<Map<String, dynamic>> wire) {
    var count = 0;
    var bytes = 0;
    for (var i = wire.length - 1; i >= 0; i--) {
      if (wire[i]['role'] != 'user') continue;
      final c = wire[i]['content'];
      if (c is List) {
        for (final part in c) {
          if (part is Map && part['type'] == 'image_url') {
            count++;
            final u = (part['image_url'] as Map?)?['url'];
            if (u is String) bytes += u.length;
          }
        }
      }
      break; // 只看最近一条 user
    }
    lastWireImageCount = count;
    lastWireImageBytes = bytes;
  }

  /// 把一条 ChatMessage 转成「协议无关的多模态 wire 结构」。
  ///
  /// 【为什么不能直接复用 AiClient._toOpenAiMessage】
  ///   那个是 AiClient 私有方法，且只在「纯流式路径」被调用
  ///   （messages.map(_toOpenAiMessage)）。Agent 循环走的是
  ///   AgentLoop → _client.completeWithTools(msgs, ...)，
  ///   那里 msgs 已经是 List<Map>，不再经过 _toOpenAiMessage。
  ///   所以这里必须自己产一份**格式等价**的结构。
  ///
  /// 【格式对齐 ai_client.dart:168 _toOpenAiMessage】
  ///   · 纯文本 → 'content': '字符串'（兼容性最好，也省 token）
  ///   · 有图片 → 'content': [ {text}, {image_url:{url}} ... ]
  ///   · assistant 端的 ToolPart → 'tool_calls'
  Map<String, dynamic> _toWireMessage(ChatMessage m, {bool includeImages = true}) {
    final texts = m.message.parts.whereType<TextPart>().map((p) => p.text).join();
    final allImages = m.message.parts.whereType<ImagePart>().toList();
    final tools = m.message.parts.whereType<ToolPart>().toList();

    // 【历史图片预算（2026-12-04 第二次修正）】
    //   原来 history 全量带图，每发一张新图，之前所有图都会被**重发一遍**：
    //     第 1 轮 1 张（~500KB）→ 第 2 轮 2 张（~1000KB）→ 第 3 轮 3 张…
    //   第二次起 payload 直接翻倍，很容易撞中转站的请求体上限，
    //   超限时网关通常不报错、静默丢掉 image_url → 「AI 收不到图」。
    //   这正好对上主人「第一次能、之后都不行」。
    //   修法：老消息里的图不再回传，只留一行文字提示它曾经有图，
    //   真正需要重新看图时由模型主动 read 工作区文件。
    final images = includeImages ? allImages : const <ImagePart>[];
    final droppedImages = allImages.length - images.length;

    final map = <String, dynamic>{
      // 【2026-12-08】系统提示消息（工作区切换等）按 system 角色发，
      //   不能用 assistant —— 那会被模型当成「自己说过的话」，
      //   也不能用 user —— 那会污染对话语义（模型以为用户在陈述）。
      //   走 system 才是「环境说明」的正确角色。
      'role': m.systemNotice
          ? 'system'
          : (m.isUser ? 'user' : 'assistant'),
    };

    if (images.isEmpty) {
      map['content'] = droppedImages > 0
          ? '$texts\n（此处原有 $droppedImages 张图片，历史轮次不重复回传以控制请求体体积）'
          : texts;
    } else {
      map['content'] = <Map<String, dynamic>>[
        if (texts.isNotEmpty) {'type': 'text', 'text': texts},
        for (final img in images)
          {
            'type': 'image_url',
            'image_url': {
              // 图片可能是 data URL 或裸 base64，统一成 data URL
              'url': img.url.startsWith('data:')
                  ? img.url
                  : 'data:image/png;base64,${img.url}',
            },
          },
      ];
    }

    // assistant 侧的工具调用也要回传（否则模型看不到自己调过什么）
    if (tools.isNotEmpty) {
      map['tool_calls'] = [
        for (final t in tools)
          {
            'id': t.toolCallId,
            'type': 'function',
            'function': {
              'name': t.toolName,
              'arguments': t.input,
            },
          },
      ];
    }

    return map;
  }

  /// 【2026-12-09 兼容 workbuddy/kami 类网关】一条消息展开成多条 wire 消息。
  ///
  /// 为什么必须展开：OpenAI 协议要求 assistant 的每条 tool_calls 后面紧跟一条
  /// `role:tool, tool_call_id, content` 结果消息。二代把工具调用和结果塞在
  /// 同一个 ToolPart 里（output 字段），_toWireMessage 只吐了 tool_calls，
  /// 把 role:tool 丢了 —— 下一轮回放历史时网关校验「工具记录不完整」直接 400。
  /// （AgentLoop 当前轮内是配对的，问题只出在**跨轮历史回放**。）
  List<Map<String, dynamic>> _toWireMessages(
    ChatMessage m, {
    bool includeImages = true,
  }) {
    final base = _toWireMessage(m, includeImages: includeImages);
    final tools = m.message.parts.whereType<ToolPart>().toList();
    if (tools.isEmpty || m.systemNotice || base['role'] != 'assistant') {
      return [base];
    }
    final out = <Map<String, dynamic>>[base];
    for (final t in tools) {
      // 工具结果展平成纯文本（ToolPart.output 只会是 TextPart）。
      final resultText = t.output
          .whereType<TextPart>()
          .map((p) => p.text)
          .join('\n');
      out.add({
        'role': 'tool',
        'tool_call_id': t.toolCallId,
        'content': resultText.isEmpty ? '(no result)' : resultText,
      });
    }
    return out;
  }

  /// 发起一轮助手回复（建占位 + 订阅流 + 收尾）。
  ///
  /// 【为什么抽出来】
  ///   sendWithImages / editUserMessage / regenerate 都需要
  ///   「以当前 _messages 为历史发起一轮流式请求」。
  ///   之前这段逻辑内联在 sendWithImages 里，编辑/重新生成
  ///   只能曲线救国再调一次 sendWithImages —— 结果就是
  ///   _messages.add() 把用户消息重复加了一遍（主人反馈的
  ///   「两条消息重复」的根源）。
  ///
  /// 【前提】
  ///   调用方保证：用户消息已在 _messages 里，且 !isBusy。
  Future<void> _startAssistantTurn() async {
    // 【Agent 分支】有工具时走 agentic loop（一代 startTurn 语义）
    final registry = _agentRegistry;
    if (registry != null && registry.specs().isNotEmpty && !kIsWeb) {
      await _startAgentTurn(registry);
      return;
    }

    // 建占位的助手消息
    final assistantId = 'a-${DateTime.now().microsecondsSinceEpoch}';
    final placeholder = ChatMessage(
      id: assistantId,
      isUser: false,
      streaming: true,
      // ⚠ parts 必须可变列表：Agent 轮会 parts.add(ToolPart)。
      //   const [] 是 unmodifiable，一加就 UnsupportedError（真机实测）。
      message: UIMessage(role: MessageRole.assistant, parts: []),
    );
    _messages.add(placeholder);
    _streamingMessage = placeholder;

    // regenerate/edit 之后的新回复：把新 id 映射到分支 key（用户消息 id）。
    // UI 的 branchCountOf(回复id) 靠这个映射才能查到分支数。
    if (_lastRegenUserKey != null) {
      _replyToUserKey[assistantId] = _lastRegenUserKey!;
      _lastRegenUserKey = null; // 一次性
    }

    final acc = StreamMessageAccumulator(model: config.model);
    _acc = acc;
    _settled = <UIMessagePart>[]; // 新消息：清空已固化前缀
    _activeToolSettleIndex = null; // 新消息：重置工具回填下标
    _phase = ChatPhase.streaming;
    _lastError = null;
    notifyListeners();

    // 本轮取号：之后所有回调都要先验证「我还是当前这一轮」。
    // ⚠ 必须声明在 try 外面 —— finally 里要用它判断「该不该清理共享字段」。
    final gen = ++_streamGen;

    try {
      // 3. 组请求消息（工作区补充消息 + 历史 + 本轮）
      // 【2026-12-07 保缓存】工作区信息作为独立补充消息放最前，
      //   不进 systemPrompt（systemPrompt 恒定 → prompt cache 命中）。
      final ctxMsg = _workspaceContextMessage();
      final memMsg = _memoryContextMessage();
      final history = <UIMessage>[
        if (ctxMsg != null) ctxMsg,
        if (memMsg != null) memMsg,
        ..._messages
            .where((m) => m.id != assistantId)
            .map((m) => m.message),
      ];

      // 4. 订阅流（systemPrompt 已无工作区路径，稳定）
      final stream = _client.stream(history, buildConfigWithWorkspace());
      // 提到字段层，让 stop() 也能完成它（否则中断后 send 永远不返回）
      final completer = Completer<void>();
      _completer = completer;

      _sub = stream.listen(
        (chunk) {
          // 迟到的旧轮 chunk：这一轮已经被中断/替换，直接丢弃
          if (gen != _streamGen) return;
          acc.apply(chunk);
          // 每次事件都刷新占位消息的内容
          placeholder.message = acc.snapshot();
          if (chunk is Finish) {
            _lastUsage = acc.usage;
          }
          _notifyThrottled();
          _schedulePersist();
        },
        onError: (Object e, StackTrace st) {
          if (gen != _streamGen) return;
          _lastError = _friendlyError(e);
          placeholder.errorText = _lastError;
          placeholder.streaming = false;
          _phase = ChatPhase.error;
          notifyListeners();
          flush();
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          if (gen != _streamGen) return;
          placeholder.message = acc.snapshot();
          placeholder.streaming = false;
          _lastUsage = acc.usage;
          if (_phase != ChatPhase.error) _phase = ChatPhase.idle;
          notifyListeners();
          flush();
          if (!completer.isCompleted) completer.complete();
          // AI 自动命名：照一代 completeTurn 里的 runCatching { maybeAutoTitle() }
          // 放在 onDone 而不是 finally：中断（stop）不该触发命名，
          // 因为那时 AI 回复是半截的，生成出来的标题会很怪。
          unawaited(_maybeAutoTitle());
        },
        cancelOnError: true,
      );

      await completer.future;
    } catch (e) {
      if (_phase == ChatPhase.streaming) {
        _lastError = _friendlyError(e);
        placeholder.errorText = _lastError;
        placeholder.streaming = false;
        _phase = ChatPhase.error;
        notifyListeners();
      }
    } finally {
      // 只有「我还是当前这一轮」才允许清理共享字段。
      // 否则中断后立刻再发一句时，旧 send() 的 finally 会把
      // 新一轮刚设好的 _sub / _completer 一起清成 null。
      if (gen == _streamGen) {
        // 不该 await：Stream.cancel() 在长连 SSE 上可能永不返回，
        // await 会把整个收尾链连同 UI 状态一起冻住。见 stop() 注释。
        unawaited(_sub?.cancel());
        _sub = null;
        _acc = null;
        _streamingMessage = null;
        if (_phase == ChatPhase.streaming) _phase = ChatPhase.idle;
        _completer = null;
        notifyListeners();
        flush();
      }
      acc.dispose();
    }
  }


  /// Agent 工具轮循环（一代 request() 的 agentic loop 等价物）。
  ///
  /// 【事件 → 消息流映射】
  ///   · AgentRetryingEvent → 占位消息 errorText 显示「重试 n/5…」
  ///     （照一代顶栏副标题的重试提示；成功后由下一轮内容覆盖）
  ///   · AgentToolStartEvent → 追加 ToolPart（running 形态）
  ///   · AgentToolEndEvent  → 回填该 ToolPart 的输出
  ///   · AgentDoneEvent     → 最终文本作为 TextPart 追加
  ///   所有轮次追加进**同一条** assistant 消息（一代 allParts 语义）。
  ///
  /// 【历史如何喂给模型】
  /// 【2026-12-11 上下文压缩】用同一套 AI 客户端把历史总结成摘要。
  /// 复用 _client.stream（不新开连接逻辑），只收集 TextDelta 文本。
  /// 压缩请求用最简 config：关掉工具/思考，避免模型又去调工具或写思考。
  Future<String?> _summarizeForCompression(String prompt) async {
    try {
      // 压缩请求：关思考即可（stream 路径本身不带 tools，无需额外关）。
      final cfg = buildConfigWithWorkspace().copyWith(
        reasoningEffort: null,
        maxTokens: 1024, // 摘要不需要长输出
      );
      final messages = <UIMessage>[
        UIMessage(role: MessageRole.user, parts: [TextPart(prompt)]),
      ];
      final sb = StringBuffer();
      await for (final chunk in _client.stream(messages, cfg)) {
        if (chunk is TextDelta) {
          sb.write(chunk.text);
        } else if (chunk is Finish) {
          break;
        }
        // stream 的异常走外层 catch，没有 ErrorChunk 类型。
      }
      final out = sb.toString().trim();
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }

  /// 【2026-12-12】手动「立即压缩」：不经阈值自动触发，用户点按钮就压。
  ///
  /// 【为什么要单独一个公开方法】
  ///   _startAgentTurn 里的压缩是发送前被动触发（超阈值才压），UI 层够不着。
  ///   模型弹层加的「立即压缩」按钮需要一个 controller 入口，主动压当前会话历史。
  /// 【语义】复用同一套 ContextCompressor + _summarizeForCompression：
  ///   老消息 → AI 摘要 → 一条 system 检查点消息 + 保留最近原文（可退回）。
  ///   【2026-12-14】手动压缩不再用 savedTokens 判成败（摘要可能比原文长导致 0）：
    ///   返回实际被合并的原消息条数（>0 = 压缩成功），0 才是没压/失败。
  Future<int> compressNow() async {
    if (isBusy || _messages.isEmpty) return 0;
    try {
      final history =
          _messages.map((m) => _toWireMessage(m, includeImages: false)).toList();
      final maxTokens = await ContextPrefs.loadMaxTokens();
      // 自动压缩关掉（ratio=null）时，手动压缩仍按默认阈值工作。
      final ratio = await ContextPrefs.loadRatio() ?? ContextPrefs.defaultRatio;
      final revertible = await ContextPrefs.loadRevertible();
      final result = await ContextCompressor.compress(
        msgs: history,
        maxTokens: maxTokens,
        ratio: ratio,
        revertible: revertible,
        summarize: _summarizeForCompression,
        force: true, // 手动压缩：用户想压就压，绕过阈值/太新限制
      );
      if (!result.compressed) return 0;

      // result.messages = [checkpoint, ...recent]，recent 数量 = 保留的最近原文条数。
      final keptCount = result.messages.length - 1;
      final cut = _messages.length - keptCount;
      if (cut <= 0) return 0;
      _messages.removeRange(0, cut);
      _messages.insert(
        0,
        ChatMessage(
          id: 'checkpoint-${DateTime.now().microsecondsSinceEpoch}',
          isUser: false,
          systemNotice: true,
          message: UIMessage(
            role: MessageRole.system,
            parts: [
              TextPart('[上下文检查点 — 以下是对更早对话的摘要]\n${result.checkpoint}')
            ],
          ),
        ),
      );
      // 压缩后消息数变了：重算显示窗口，避免旧 windowStart 越界/错位。
      _windowStart = -1;
      _userPagedBack = false;
      notifyListeners();
      await flush();
      appLog.i('context', '手动压缩上下文：合并 ${result.compressedCount} 条，省约 ${result.savedTokens} tokens');
      return result.compressedCount; // >0 = 压缩成功（UI 据此提示，不再受 savedTokens=0 误判）
    } catch (e) {
      appLog.w('context', '手动压缩失败：$e');
      return 0;
    }
  }

  ///   AgentLoop 内部维护自己的 messages（OpenAI 侧协议无关结构），
  ///   首轮把会话历史转成 [{role, content}] 灌进去；工具轮由 loop 自己追加。
  Future<void> _startAgentTurn(ToolRegistry registry) async {
    final assistantId = 'a-${DateTime.now().microsecondsSinceEpoch}';
    final placeholder = ChatMessage(
      id: assistantId,
      isUser: false,
      streaming: true,
      // ⚠ parts 必须可变列表：Agent 轮会 parts.add(ToolPart)。
      message: UIMessage(role: MessageRole.assistant, parts: []),
    );
    _messages.add(placeholder);
    _streamingMessage = placeholder;
    final acc = StreamMessageAccumulator(model: config.model);
    _acc = acc;
    _settled = <UIMessagePart>[]; // 新消息：清空已固化前缀
    _activeToolSettleIndex = null; // 新消息：重置工具回填下标
    _phase = ChatPhase.streaming;
    _lastError = null;
    notifyListeners();

    final gen = ++_streamGen;
    final completer = Completer<void>();
    _completer = completer;

    // 会话历史 → 协议无关消息数组
    //
    // 会话历史 → 协议无关消息数组
    //
    // 【2026-12-04 真正的根因（第二次修正）】
    //   上一版只把 history 全量灌进 loop.messages，然后调 loop.run(userText)。
    //   但 run() 内部固定追加一条纯文本 user：
    //       messages.add({'role':'user','content': userText})
    //   于是发出去的 messages 末尾变成：
    //       [...(带图的 user, image_url), ...assistant..., {'role':'user','content':'纯文字'}]
    //   模型只看最后一条 user → 图片被这条纯文本彻底顶掉。
    //   “UI 有图、AI 没图”就是这么来的，跟网关一点关系都没有。
    //
    // 【修法（两件事必须同时做，缺一仍丢图）】
    //   ① 最后那条用户消息**单独取出**，用 runWithMessage() 原样追加
    //      （它已经过 _toWireMessage 转成含 image_url 的多模态数组）
    //   ② history 里必须**排除**这条，否则同一句话会因重复追加变成两条
    //   只做 ① 会重复，只做 ② 会缺当前提问，两个都必须。
    final lastUserMsg = _messages.lastWhere(
      (m) => m.isUser,
      orElse: () => placeholder,
    );
    final hasLastUser = lastUserMsg.id != placeholder.id;
    final lastUserWire = hasLastUser
        ? _toWireMessage(lastUserMsg)
        : <String, dynamic>{'role': 'user', 'content': '（见上方附件）'};

    // history：排除占位 assistant，也排除最后那条 user（由 runWithMessage 追加）
    //
    // 【旧消息的图一律不回传（includeImages: false）】
    //   history 里每条老消息的图片都要重发一遍 base64，第二轮起体积翻倍，
    //   中转站超限后静默丢图 —— 这就是「第二次收不到」的另一半原因。
    //   只让「当前这一条」带图，历史里的图缩成一行文字说明。
    //   （模型需要重新看图时，会自己 read 工作区里的文件）
    final ctxWire = _workspaceContextMessage();
    final memWire = _memoryContextMessage();
    // 【2026-12-11 角色卡】激活的角色卡人设作为 system 消息注入历史最前
    // （一代用 <assistant_role source="character_card"> 标签包裹，同款语义）。
    final activeCard = await CharacterCardStore.instance.active();
    final cardPrompt = activeCard?.systemPromptText ?? '';
    final history = <Map<String, dynamic>>[
      if (cardPrompt.isNotEmpty)
        {'role': 'system', 'content': cardPrompt},
      // 【2026-12-07 保缓存】工作区补充消息放最前，不进 systemPrompt。
      if (ctxWire != null)
        {'role': 'user', 'content': ctxWire.textContent},
      // 【2026-12-08】长期记忆补充消息（不进 systemPrompt，保缓存）。
      if (memWire != null)
        {'role': 'user', 'content': memWire.textContent},
      for (final m in _messages)
        if (m.id != assistantId && (!hasLastUser || m.id != lastUserMsg.id))
          ..._toWireMessages(m, includeImages: false),
    ];

    // 【2026-12-11 上下文压缩】真正执行：超阈值调 AI 总结历史。
    // 之前 context_budget.dart 只有 UI 读、发送链路没接 → 压缩是摆设。
    // 总开关 = ContextPrefs.ratio；null = 彻底关闭压缩。
    List<Map<String, dynamic>> effectiveHistory = history;
    try {
      final maxTokens = await ContextPrefs.loadMaxTokens();
      final ratio = await ContextPrefs.loadRatio();
      final revertible = await ContextPrefs.loadRevertible();
      // 【2026-12-14】用服务端上一轮真实 promptTokens 判阈值，不用粗估兜底。
      final realTokens = _lastUsage?.promptTokens;
      appLog.i('context',
          '自动压缩检查: realTokens=$realTokens / max=$maxTokens, ratio=$ratio, 阈值=${ratio == null ? "关闭" : (maxTokens * ratio).round()}');
      final result = await ContextCompressor.compress(
        msgs: history,
        maxTokens: maxTokens,
        ratio: ratio,
        revertible: revertible,
        summarize: _summarizeForCompression,
        realPromptTokens: realTokens,
      );
      effectiveHistory = result.messages;
      if (result.compressed) {
        appLog.i('context',
            '已压缩上下文：合并 ${result.compressedCount} 条，省约 ${result.savedTokens} tokens');
        // 【对齐原版】把检查点写回消息历史并落盘，UI 可见、重启不丢。
        final keptCount = result.messages.length - 1;
        final cut = _messages.length - keptCount;
        if (cut > 0) {
          _messages.removeRange(0, cut);
          _messages.insert(
            0,
            ChatMessage(
              id: 'checkpoint-${DateTime.now().microsecondsSinceEpoch}',
              isUser: false,
              systemNotice: true,
              message: UIMessage(
                role: MessageRole.system,
                parts: [
                  TextPart('[上下文检查点 — 以下是被压缩的更早对话的摘要]\n${result.checkpoint}')
                ],
              ),
            ),
          );
          _windowStart = -1;
          _userPagedBack = false;
          await flush();
        }
      }
    } catch (e) {
      // 压缩失败绝不影响正常对话，但要打出来，不再被静默吃掉。
      appLog.w('context', '压缩跳过/失败：$e');
    }

    final loop = AgentLoop(
      registry: registry,
      wire: _wireOf(config.kind),
      requestFn: (msgs, wireTools, {onChunk}) async {
        // 【诊断】在真正发请求这一刻统计 wire 里的图片数。
        //   这是模型实际会看到的字节 —— 不是 UI 层状态。
        try {
          _measureWire(msgs);
        } catch (_) {}
        // 【工作区提示词注入】
        //   用 buildConfigWithWorkspace() 而不是裸 config：
        //   只在发请求时拼上本会话的工作区路径，
        //   不污染全局 config（否则切会话会串路径）。
        final resp = await _client.completeWithTools(
            msgs, wireTools, buildConfigWithWorkspace(),
            onChunk: onChunk);
        // 用量统计：usage 由流式 chunk 收集，估算兜底照 _subtitleWithUsage
        return resp;
      },
    );
    // 首轮历史灌入（loop.run 只追加 user 消息，历史先手动铺）
    // 用 effectiveHistory（压缩后的），不是原始 history。
    for (final m in effectiveHistory) {
      loop.messages.add(m);
    }
    _agentLoop = loop;

    try {
      // 【必须走 runWithMessage（2026-12-04 第二次修正）】
      //   loop.run(userText) 内部固定追加一条纯文本 user：
      //       messages.add({'role':'user','content': userText})
      //   它会把上面带 image_url 的那条彻底顶掉（模型只看最后一条 user）。
      //   runWithMessage 原样追加调用方给的 wire 结构，图片才保得住。
      await loop.runWithMessage(lastUserWire, onEvent: (ev) {
        if (gen != _streamGen) return; // 迟到的旧轮事件丢弃
        switch (ev) {
          case AgentRetryingEvent(:final attempt, :final max):
            // 【2026-12-12 流式中断重试】
            // 断在「本轮 AI 说到一半」时，acc 里是这轮吐出的半截增量，
            // 必须只清它——否则重试的新内容会接在半截后面重复。
            // 【绝不清 _settled】那里是之前已完成的回复 + 工具调用
            //   （主人例子：轮1回复→工具1→轮2回复→工具2 全在 _settled，不动）。
            // 只把本轮 acc 清空 + 用 _settled 重画占位，等重试的新 chunk 重新灌。
            acc.clear();
            placeholder.message = UIMessage(
              role: MessageRole.assistant,
              parts: <UIMessagePart>[..._settled],
            );
            placeholder.errorText = '重试 $attempt/$max…';
            placeholder.streaming = true;
            _phase = ChatPhase.streaming;
            _activeToolSettleIndex = null;
            notifyListeners();
          case AgentToolStartEvent(:final call):
            // 【工具 part 追加进 _settled（三修关键）】
            //
            // 【为什么必须进 _settled 而不是直接 parts.add】
            //   chunk 处理用「_settled + 本轮 acc 快照」重建 parts，
            //   而 acc 只累加文本/思考，没有 ToolPart。
            //   工具若只 add 到 parts，下一个 chunk 到来就被冲掉 ——
            //   这就是「工具卡片一闪就没」。
            //
            // 【2026-12-06 修「工具卡片双显」根源】
            //   openai 解码器在流式阶段会把 tool_calls 也吐进 acc
            //   （openai_chat_decoder.dart ToolPart 进 chunks），
            //   RoundEnd 把 acc 快照固化进 _settled 时就带了一份
            //   ToolPart；Start 事件再追加一份 → 同一调用两张卡。
            //   修法：Start 先查 _settled 有没有同 toolCallId 的份，
            //   有 → 只更新下标复用它（不再追加）；没有 → 新建。
            final existingIdx = _settled.indexWhere(
                (p) => p is ToolPart && p.toolCallId == call.id);
            if (existingIdx >= 0) {
              // 复用 decoder 已吐的那份；若它 input 为空而 call 的全，补齐
              final tp = _settled[existingIdx] as ToolPart;
              final merged = (tp.input.trim().isEmpty &&
                      call.argumentsJson.trim().isNotEmpty)
                  ? ToolPart(
                      toolCallId: tp.toolCallId,
                      toolName: tp.toolName.trim().isEmpty
                          ? call.name
                          : tp.toolName,
                      input: call.argumentsJson,
                      output: tp.output,
                      approvalState: tp.approvalState,
                      startedAt: tp.startedAt ?? DateTime.now(),
                      finishedAt: tp.finishedAt,
                    )
                  : tp;
              _settled = <UIMessagePart>[
                ..._settled.sublist(0, existingIdx),
                merged,
                ..._settled.sublist(existingIdx + 1),
              ];
              _activeToolSettleIndex = existingIdx;
            } else {
              _settled = <UIMessagePart>[
                ..._settled,
                ToolPart(
                  toolCallId: call.id,
                  toolName: call.name,
                  input: call.argumentsJson,
                  // startedAt 供胶囊行实时计时，End 时补 finishedAt
                  startedAt: DateTime.now(),
                ),
              ];
              // 记录刚加进去的下标 —— End 时精确回填，不靠 id 反查
              _activeToolSettleIndex = _settled.length - 1;
            }
            placeholder.message = UIMessage(
              role: MessageRole.assistant,
              parts: <UIMessagePart>[
                ..._settled,
                ...acc.snapshot().parts,
              ],
            );
            placeholder.errorText = null;
            _notifyThrottled();
          case AgentToolEndEvent(:final result):
            // 【回填输出：用 start 记下的下标精确回填】
            //   原按 toolCallId 反查会因「多工具同 id / 空 id」把第 2 个工具
            //   的结果写回第 1 个 → 第二个永远无结果（主人报的 bug）。
            //   AgentLoop 严格 start→end 串行，下标一定指向刚 start 的那条。
            final si = _activeToolSettleIndex;
            if (si != null && si >= 0 && si < _settled.length &&
                _settled[si] is ToolPart) {
              final tp = _settled[si] as ToolPart;
              _settled = <UIMessagePart>[
                ..._settled.sublist(0, si),
                ToolPart(
                  toolCallId: tp.toolCallId,
                  toolName: tp.toolName,
                  input: tp.input,
                  output: [TextPart(result.content)],
                  // 保留 Start 的时间戳，End 补 finishedAt
                  startedAt: tp.startedAt,
                  finishedAt: DateTime.now(),
                ),
                ..._settled.sublist(si + 1),
              ];
            }
            _activeToolSettleIndex = null;
            placeholder.message = UIMessage(
              role: MessageRole.assistant,
              parts: <UIMessagePart>[
                ..._settled,
                ...acc.snapshot().parts,
              ],
            );
            _notifyThrottled();
            _schedulePersist();

          case AgentDoneEvent(:final finalText):
            // 【整轮收尾：拼接 _settled + 本轮最终快照】
            //
            // 【绝不能把 finalText 整段 append】
            //   流式阶段 AgentChunkEvent 已把全文累加进 acc，
            //   这里再 add(TextPart(finalText)) → 同一段文字出现两次。
            //   只在「一个字都没流过」时用 finalText 兜底
            //   （服务端只给整包、不给 chunk 的情形）。
            //
            // 【绝不能按类型重排 parts】
            //   旧代码 parts: [...Tool, ...Text, ...Reasoning] 是
            //   **按类型分组重排**，把真实交错顺序彻底打乱——
            //   主人看到的「工具全在上、思考全在下、正文被包围」就是它。
            //
            // 【边界来源（三修）】
            //   不再从 parts 里 indexWhere 反推（那样第 2 轮会把前轮吞掉），
            //   而是用事件维护的 _settled 前缀 + 当前 acc 快照：
            //     parts = _settled + acc.parts（没流式产出时补 finalText）
            final streamed = acc.snapshot();
            // 【2026-12-05 修「AI 话重复两遍」】
            //   AgentRoundEndEvent 会在 Done 之前把**最后一轮**的流式文本
            //   固化进 _settled 并 acc.clear()。所以 Done 时 acc 一定是空的，
            //   旧代码 hasStreamedText 恒 false → 又补一份 TextPart(finalText)，
            //   _settled 里一份 + tailParts 一份 = 同一段话显示两遍。
            //   修法：看整条消息（_settled + 本轮快照）有没有任何正文，
            //   有就不再补 finalText；只有纯整包（服务端不给 chunk、RoundEnd
            //   固化的是空）的极端情况才补，避免丢文本。
            final hasAnyText = <UIMessagePart>[
              ..._settled,
              ...streamed.parts,
            ].whereType<TextPart>().any((p) => p.text.trim().isNotEmpty);
            final tailParts = <UIMessagePart>[
              ...streamed.parts,
              if (!hasAnyText && finalText.trim().isNotEmpty)
                TextPart(finalText),
            ];
            placeholder.message = UIMessage(
              role: MessageRole.assistant,
              parts: <UIMessagePart>[
                ..._settled,
                ...tailParts,
              ],
            );
            // Done 之后不再变动，清空前缀（下次 send 重新开始）
            _settled = <UIMessagePart>[];
            _activeToolSettleIndex = null;
            placeholder.streaming = false;
            if (_phase != ChatPhase.error) _phase = ChatPhase.idle;
            notifyListeners();
            flush();
            if (!completer.isCompleted) completer.complete();
          case AgentRoundEndEvent(:final round):
            // 【轮次边界：把本轮快照固化进前缀】
            //   3.2.0 的语义是 parts **单一有序列表、只 append**。
            //   等价实现：
            //     parts = [已固化前缀 _settled] + [本轮 acc 快照]
            //   每轮结束时把本轮快照并入前缀，然后 acc.clear()，
            //   下一轮空着重新累积 —— 顺序天然是真实时间序。
            _settled = <UIMessagePart>[
              ..._settled,
              ...acc.snapshot().parts,
            ];
            acc.clear();
            _notifyThrottled();
          case AgentChunkEvent(:final chunk):
            // 【流式透传：只 append 不重拼】
            //
            // 【2026-12-05 三修：彻底放弃「切割尾部」】
            //   前两版都在猜「哪一段是尾部的本轮快照」：
            //     旧 A: keep = 非 Text/Reasoning → 历史正文被 where 丢掉
            //     旧 B: indexWhere(第一个 Text/Reasoning) 当尾巴起点 →
            //          第 2 轮开始时 tailStart 命中第 1 轮的思考，
            //          head 变成空列表 → **前轮全部内容被吞**
            //   两种都是「猜边界」，必然出错。
            //
            //   正确做法（照 3.2.0）：边界由事件明确告诉你 ——
            //     · AgentRoundEndEvent 到达 = 本轮结束 → 固化进 _settled
            //     · 之后每个 chunk = 重画「_settled + 本轮快照」
            //   不再从 parts 反推边界，因此永远不吞、也永远不重复。
            acc.apply(chunk as dynamic);
            placeholder.message = UIMessage(
              role: MessageRole.assistant,
              parts: <UIMessagePart>[
                ..._settled,
                ...acc.snapshot().parts,
              ],
            );
            if (chunk is Finish) {
              _lastUsage = acc.usage;
            }
            _notifyThrottled();
            _schedulePersist();
        }
      });

      if (gen == _streamGen) {
        placeholder.streaming = false;
        if (_phase == ChatPhase.streaming) _phase = ChatPhase.idle;
        notifyListeners();
        flush();
        unawaited(_maybeAutoTitle());
      }
    } catch (e) {
      if (gen == _streamGen && e.toString() != 'aborted') {
        _lastError = _friendlyError(e);
        placeholder.errorText = _lastError;
        placeholder.streaming = false;
        _phase = ChatPhase.error;
        notifyListeners();
      } else if (gen == _streamGen) {
        // 主动中止：保留已收到的部分（照一代 snapshotInterruptStats 语义）
        placeholder.streaming = false;
        _phase = ChatPhase.idle;
        notifyListeners();
      }
    } finally {
      if (gen == _streamGen) {
        _sub = null;
        _acc = null;
        _streamingMessage = null;
        _agentLoop = null;
        _completer = null;
        if (_phase == ChatPhase.streaming) _phase = ChatPhase.idle;
        notifyListeners();
        flush();
      }
      acc.dispose();
    }
  }

  /// ProviderKind → 工具协议线型。
  static dynamic _wireOf(ProviderKind kind) {
    switch (kind) {
      case ProviderKind.claude:
        return ToolWire.claude;
      case ProviderKind.gemini:
        return ToolWire.gemini;
      default:
        return ToolWire.openai; // openaiChat / grok 同 OpenAI 协议
    }
  }

  /// 中止 Agent 循环（stop() 里调用）。
  void _abortAgentLoop() {
    _agentLoop?.abort();
  }

  ///
  /// 【为什么必须把 completer 也完成掉，否则「中断」是假的】
  ///   send() 的流程是：
  ///       _sub = stream.listen(...);
  ///       await completer.future;   // ← 只有 onDone / onError 会完成它
  ///
  ///   stop() 如果只做 _sub.cancel()，那么：
  ///     · 订阅被取消，onDone **不会**再触发
  ///     · completer 永远悬着 → send() 里的 await 永远不返回
  ///     · finally 段（取消订阅、释放 accumulator、置 idle、flush）全部不执行
  ///   表现就是：点了停止，界面看似停了，但 controller 内部一直挂在
  ///   streaming 状态，下一句话发不出去（isBusy 恒真）。
  ///
  ///   修法：把 completer 提到字段层，stop() 里显式 complete 它。
  Future<void> stop() async {
    if (!isBusy) return;
    // ⓪ Agent 循环中止：正在跑的工具轮在当前步结束后立即退出，
    //   迟到事件被 gen 检查挡掉（照一代 abortActiveRequests）。
    _abortAgentLoop();

    // ① 先让本轮作废：之后所有迟到的 chunk / onDone / onError 都会被
    //    gen != _streamGen 挡掉，不会再往界面上写内容。
    _streamGen++;

    // ② 【顺序关键】先把 UI 状态置成 idle 并通知，再去做取消。
    //    原来第一句是 `await _sub?.cancel()`：SSE 是长连接，
    //    Stream.cancel() 在某些情况下 Future 永不返回，
    //    await 卡住 → 后面的 _phase/_notifyListeners 全都跑不到
    //    → 按钮点了等于没点。所以取消只能是「发起但不等待」。
    final msg = _streamingMessage;
    final acc = _acc;
    if (msg != null && acc != null) {
      // 【中断也要保完整（三修）】
      //   parts = _settled + 本轮 acc 快照。
      //   只写 acc.snapshot() 会把前几轮已固化的内容全丢掉——
      //   中止时用户应看到「已产出的全部内容」，而不是只剩最后一段。
      msg.message = UIMessage(
        role: MessageRole.assistant,
        parts: <UIMessagePart>[
          ..._settled,
          ...acc.snapshot().parts,
        ],
      );
      msg.streaming = false;
    }
    _settled = <UIMessagePart>[];
    final sub = _sub;
    _sub = null;
    _acc = null;
    _streamingMessage = null;
    _phase = ChatPhase.idle;
    notifyListeners();

    // ③ 放掉 send() 里的 await，让它的 finally 正常收尾
    final c = _completer;
    _completer = null;
    if (c != null && !c.isCompleted) c.complete();

    // ④ 真正断开网络：不 await，卡住也不影响界面
    if (sub != null) unawaited(sub.cancel());

    await flush();
  }

  // ============================================================
  // 消息操作：重新生成 / 分支 / 编辑 / 删除
  // ============================================================
  //
  // 【分支存储（v2：已持久化）】
  //   一代把分支存进消息树（数据库级）。二代消息是线性数组 + JSON，
  //   改成树要动存储结构，风险大。现在的方案：分支库单独落盘到
  //   sessions/<id>.branches.json（SessionStore.saveBranches /
  //   loadBranches），flush 时写、restore 时读 —— 切换会话 / 重启 App
  //   分支不再丢失。独立文件是为了不让主会话文件被分支体量拖大。

  /// 重新生成：把「用户消息 + 助手回复」这一整对都摘下来，
  /// 旧回复存为分支，然后以**原用户消息**重新请求一条新回复。
  ///
  /// 【为什么必须连用户消息一起摘】
  ///   之前的写法只删助手回复，然后调 sendWithImages() ——
  ///   而它会 _messages.add() 一条**新的用户消息**。
  ///   原来的用户消息还留在数组里 → 界面上同一个问题出现两次。
  ///   主人反馈的「两条消息重复」就是这个。
  ///
  /// 【分支怎么挂】
  ///   分支挂在新回复将出现的位置。这里用「用户消息 id」做 key
  ///   （位置稳定，回复换 id 也不乱），切分支时找到它后面那条。
  Future<void> regenerate() async {
    if (isBusy) return;

    // 找最后一条助手回复
    final lastAiIdx = _messages.lastIndexWhere((m) => !m.isUser);
    if (lastAiIdx < 0) return;
    final lastAi = _messages[lastAiIdx];

    // 它前面的用户消息
    var userIdx = -1;
    for (var i = lastAiIdx - 1; i >= 0; i--) {
      if (_messages[i].isUser) {
        userIdx = i;
        break;
      }
    }
    if (userIdx < 0) return;
    final userMsg = _messages[userIdx];
    final userText = userMsg.text;
    final userImages = userMsg.message.parts
        .whereType<ImagePart>()
        .map((p) => p.url)
        .toList();

    // 旧回复入分支库（key 用用户消息 id：位置稳定）
    final versions = _branchStore.putIfAbsent(userMsg.id, () => <ChatMessage>[]);
    if (!versions.any((m) => identical(m, lastAi))) {
      versions.add(lastAi);
    }

    // 一整对摘掉
    _messages.removeRange(userIdx, lastAiIdx + 1);
    notifyListeners();

    // 记住位置对应的分支 key，sendWithImages 的新回复结束后
    // UI 就能用 userMsg.id 查到分支数。
    _lastRegenUserKey = userMsg.id;

    await sendWithImages(userText, userImages);
  }

  /// 最近一次 regenerate 对应的用户消息 id（分支 key）。
  ///
  /// 【为什么需要它】
  ///   新回复拿到的是新 id，而分支库的 key 是用户消息 id。
  ///   UI 查 branchCountOf(回复id) 查不到 —— 需要把回复 id
  ///   映射到它的用户消息 id。这里记最近一次的映射。
  String? _lastRegenUserKey;
  final Map<String, String> _replyToUserKey = {};

  /// 分支仓库：用户消息 id → 该位置的历史回复版本。
  final Map<String, List<ChatMessage>> _branchStore = {};

  /// 用户消息 id → 当前显示的分支下标（持久化用，恢复后 UI 状态一致）。
  final Map<String, int> _activeBranch = {};

  /// 查某条助手消息的分支数。
  ///
  /// 【兼容两种 key】
  ///   · regenerate 后的新回复：经 _replyToUserKey 映射到用户消息 id
  ///   · 历史回复：直接用自己的 id（老数据可能直接存过）
  int branchCountOf(String messageId) {
    final key = _replyToUserKey[messageId] ?? messageId;
    return _branchStore[key]?.length ?? 1;
  }

  /// 切分支。这里的 messageId 是**当前显示的回复**的 id。
  void selectBranch(String messageId, int index) {
    final key = _replyToUserKey[messageId] ?? messageId;
    final versions = _branchStore[key];
    if (versions == null || index < 0 || index >= versions.length) return;

    final i = _messages.indexWhere((m) => m.id == messageId);
    if (i < 0) return;
    final current = _messages[i];

    // 当前显示的也入版本库（第一次切换时），保证能切回来
    if (!versions.any((m) => identical(m, current))) {
      versions.add(current);
    }
    final target = versions[index];
    _messages[i] = target;
    // id 可能变了，更新映射
    _replyToUserKey[target.id] = key;
    _activeBranch[key] = index;
    notifyListeners();
    flush();
  }

  /// 删除消息。删用户消息时连带同轮的助手回复（避免悬空回答）。
  Future<void> deleteMessage(String messageId, {bool withPair = true}) async {
    final i = _messages.indexWhere((m) => m.id == messageId);
    if (i < 0) return;
    final isUser = _messages[i].isUser;
    if (isUser) {
      // 连带清掉以这条用户消息为 key 的分支库（留着也没人能切到它）
      _branchStore.remove(messageId);
      _activeBranch.remove(messageId);
      _replyToUserKey.removeWhere((_, v) => v == messageId);
    }
    _messages.removeAt(i);
    if (withPair && isUser && i < _messages.length && !_messages[i].isUser) {
      _messages.removeAt(i);
    }
    notifyListeners();
    await flush();
  }

  /// 编辑用户消息：原地改文本 + 摘掉后面的旧回复，再重新请求。
  ///
  /// 【为什么不能调 sendWithImages】
  ///   它会 _messages.add() 一条新用户消息，而原消息还在原地 →
  ///   界面上出现两条（改前的 + 改后的）。这就是主人看到的重复。
  ///
  ///   正确流程：
  ///     1. 摘掉这条消息后面的旧回复（入分支库）
  ///     2. **原地**改这条用户消息的文本（不 add 新的）
  ///     3. 用内部请求流程重建助手占位并流式接收
  ///
  ///   第 3 步不能走 sendWithImages（会 add 用户消息），所以把
  ///   请求部分抽成 _startAssistantTurn 供两处复用。
  Future<void> editUserMessage(String messageId, String newText) async {
    if (isBusy) return;
    final i = _messages.indexWhere((m) => m.id == messageId);
    if (i < 0) return;
    final m = _messages[i];
    if (!m.isUser) return;
    final trimmed = newText.trim();
    if (trimmed.isEmpty || trimmed == m.text) return;

    // 1. 摘掉后面的旧回复，入分支库
    final removed = _messages.sublist(i + 1);
    _messages.removeRange(i + 1, _messages.length);
    for (final r in removed) {
      if (!r.isUser) {
        final versions = _branchStore.putIfAbsent(m.id, () => <ChatMessage>[]);
        if (!versions.any((x) => identical(x, r))) versions.add(r);
        _replyToUserKey[r.id] = m.id;
      }
    }

    // 2. 原地改文本（不 add 新消息！）
    m.message = UIMessage(
      role: MessageRole.user,
      parts: [TextPart(trimmed)],
      createdAt: m.message.createdAt,
    );
    notifyListeners();
    await flush();

    // 3. 以编辑后的内容重新请求（不 add 用户消息）
    await _startAssistantTurn();
  }

  /// 出错后重发最后一条用户消息。
  ///
  /// 【为什么重写】
  ///   旧实现 `removeWhere(errorText != null)` 后，
  ///   `_messages.last.isUser` 判断不可靠：如果这条用户消息
  ///   前面还有一轮成功的问答，last 就不是它 → 不删 →
  ///   send() 再 add 一条 → 用户消息重复。
  ///   现在严格按「失败回复 → 往前找它对应的用户消息」成对摘。
  Future<void> retry() async {
    if (isBusy) return;

    // 找最后一条出错的助手回复
    final errIdx = _messages.lastIndexWhere(
      (m) => !m.isUser && m.errorText != null,
    );
    if (errIdx < 0) return;

    // 它前面的用户消息
    var userIdx = -1;
    for (var i = errIdx - 1; i >= 0; i--) {
      if (_messages[i].isUser) {
        userIdx = i;
        break;
      }
    }
    if (userIdx < 0) return;

    final text = _messages[userIdx].text;
    final images = _messages[userIdx]
        .message.parts.whereType<ImagePart>()
        .map((p) => p.url)
        .toList();

    // 失败回复 + 用户消息一起摘（不存分支：失败内容没有保留价值）
    _messages.removeRange(userIdx, errIdx + 1);
    notifyListeners();
    await sendWithImages(text, images);
  }

  /// 清空会话。
  void clear() {
    _messages.clear();
    _branchStore.clear();
    _replyToUserKey.clear();
    _activeBranch.clear();
    // 照原版清记录：窗口重新锚定，否则旧分页起点指向已不存在的下标
    _windowStart = -1;
    _userPagedBack = false;
    _lastWindowCalcSize = -1;
    _phase = ChatPhase.idle;
    _lastError = null;
    _lastUsage = null;
    sessionTitle = '新对话';
    notifyListeners();
    // 清空也要落盘，否则重启会把已清空的对话又「复活」
    flush();
  }

  /// 从磁盘恢复本会话的消息（重启后调用）。
  ///
  /// 【为什么不在构造函数里做】
  ///   构造函数必须同步返回，而读盘是异步的。放这儿让调用方
  ///   （_RootHostState）自己 await，好控制启动时序。
  Future<void> restore() async {
    // 【2026-12-12】恢复该会话绑定的自定义工作区（重启/切换后不丢）。
    try {
      final metas = await SessionStore.list();
      for (final m in metas) {
        if (m.id == sessionId) {
          // 【2026-12-18】恢复"标题已 AI 生成"标记（照一代 isTitleAutoGenerated）
          _titleAutoGenerated = m.titleAutoGenerated;
          if (m.customWorkspace.isNotEmpty) {
            final ws = m.customWorkspace;
            // 目录还在才恢复（用户可能已手动删掉）
            if (Directory(ws).existsSync()) {
              _customWorkspace = ws;
              _workspacePath = ws;
              _agentRegistry?.rebindWorkspace(ws);
            }
          }
          break;
        }
      }
    } catch (_) {}
    final stored = await SessionStore.loadMessages(sessionId);
    // 分支库也一起恢复（v2 持久化：重启后分支还在）
    final b = await SessionStore.loadBranches(sessionId);
    _branchStore
      ..clear()
      ..addAll({
        for (final e in b.branches.entries)
          e.key: e.value
              .map((s) => ChatMessage(
                    id: s.id,
                    isUser: s.message.role == MessageRole.user,
                    message: s.message,
                    errorText: s.errorText,
                  ))
              .toList(),
      });
      _replyToUserKey
      ..clear()
      ..addAll(b.replyMap);
    _activeBranch
      ..clear()
      ..addAll(b.active);
    // 恢复后窗口重新锚定（原版 loadSession 后同样重置 windowStartIndex）
    _windowStart = -1;
    _userPagedBack = false;
    _lastWindowCalcSize = -1;
    if (stored.isEmpty) return;
    _messages
      ..clear()
      ..addAll(stored.map((s) => ChatMessage(
            id: s.id,
            isUser: s.message.role == MessageRole.user,
            // 【2026-12-08】从 role 反推 systemNotice：
            //   我们只往会话里写 system 角色的消息就是工作区提示，
            //   所以恢复时按 role 判定即可，无需额外持久化字段
            //   （session_store 的格式保持与一代兼容，不多塞键）。
            systemNotice: s.message.role == MessageRole.system,
            message: s.message,
            errorText: s.errorText,
          )));
    notifyListeners();
  }

  /// 拿一条已有消息塞进本控制器（换渠道重建 controller 时保留对话用）。
  ///
  /// 【为什么需要它】
  ///   _applyConfig 会 dispose 旧的 controller 再建新的：如果不搬消息，
  ///   用户只是改了个 API Key，整段对话就消失了 —— 这也是「无法持久化」
  ///   的一种表现。搬过去后再统一 flush 落盘。
  void adoptMessage(ChatMessage m) {
    _messages.add(m);
    notifyListeners();
  }

  /// 切模型 / 渠道（不改历史）。
  void updateConfig(ProviderConfig next) {
    config = next;
    notifyListeners();
  }

  /// 把异常翻译成「人话 + 原始信息」。
  ///
  /// 【为什么不能只给一句“网络连接失败”】
  ///   之前的实现把 SocketException 统一换成「网络连接失败，请检查网络或代理」，
  ///   原始信息（哪个域名、哪个端口、什么 errno）全被吃掉，主人根本没法排查。
  ///   现在：前缀给结论，换行后附原始异常文本 + 目标 URL。
  String _friendlyError(Object e) {
    if (e is AiHttpException) {
      // 带上请求 URL，方便判断是打到了真实端点还是打错了
      final u = e.url;
      final base = e.readableMessage;
      return u == null ? base : '$base\n$u';
    }
    if (e is AiProtocolException) return e.message;

    final s = e.toString();
    final url = config.trimmedBase;

    if (s.contains('HandshakeException')) {
      return 'TLS 握手失败（代理证书 / 系统时间 / SNI 拦截）\n目标: $url\n原始: $s';
    }
    if (s.contains('SocketException')) {
      return 'TCP 连接失败（域名不通 / 端口被封 / 无网络 / 缺 INTERNET 权限）\n'
          '目标: $url\n原始: $s';
    }
    if (s.contains('TimeoutException')) {
      return '请求超时\n目标: $url\n原始: $s';
    }
    if (s.contains('FormatException')) {
      return '响应不是合法 JSON（可能被网关/代理返回了 HTML 错误页）\n'
          '目标: $url\n原始: $s';
    }
    return '${e.runtimeType}: $s\n目标: $url';
  }

  @override
  void dispose() {
    _persistTimer?.cancel();
    _notifyTimer?.cancel();
    _sub?.cancel();
    _acc?.dispose();
    _client.close();
    super.dispose();
  }
}

// ============================================================
// 消息搜索辅助（移植自 Operit2 ChatMessageLocatorContent）
// ============================================================

/// 一条搜索命中。
class ChatSearchHit {
  const ChatSearchHit({
    required this.index,
    required this.messageId,
    required this.isUser,
    required this.preview,
  });

  /// 在 _messages 里的绝对下标。
  final int index;
  final String messageId;
  final bool isUser;

  /// 命中片段（前后各带一点上下文，命中词在中间）。
  final String preview;
}

/// 归一化搜索文本：换行/制表/连续空格统一成单个空格。
///
/// 【真源】Operit2 ChatMessageLocatorContent.normalizeMessageSearchText
///   为什么不直接搜原文：消息里有大量换行和代码缩进，
///   直接搜「foo bar」会匹配不到「foo\n    bar」。
String normalizeSearchText(String text) {
  if (text.isEmpty) return '';
  final buffer = StringBuffer();
  var pendingWhitespace = false;
  for (final codePoint in text.runes) {
    final char = String.fromCharCode(codePoint);
    final normalizedChar =
        char == '\n' || char == '\r' || char == '\t' ? ' ' : char;
    if (normalizedChar.trim().isEmpty) {
      pendingWhitespace = buffer.isNotEmpty;
      continue;
    }
    if (pendingWhitespace) {
      buffer.write(' ');
      pendingWhitespace = false;
    }
    buffer.write(normalizedChar);
  }
  return buffer.toString().trim();
}

/// 生成命中预览片段：命中词居中，前后各留一点上下文。
///
/// 【真源】Operit2 ChatMessageLocatorContent.buildMessagePreview
const int _previewLength = 72;
const int _previewLeadContext = 18;

String buildSearchPreview(String content, int matchIndex, int matchLength) {
  if (content.isEmpty) return '';
  var preferredStart = matchIndex - _previewLeadContext;
  if (preferredStart < 0) preferredStart = 0;
  var start = preferredStart;
  final maxStart = content.length - _previewLength;
  if (maxStart > 0 && start > maxStart) start = maxStart;
  if (start < 0) start = 0;
  var end = start + _previewLength;
  if (end > content.length) end = content.length;
  if (end < start) end = start;

  final prefix = start > 0 ? '...' : '';
  final suffix = end < content.length ? '...' : '';
  final snippet = content.substring(start, end).trim();
  if (snippet.isEmpty) return content.length > _previewLength
      ? '${content.substring(0, _previewLength)}...'
      : content;
  return '$prefix$snippet$suffix';
}
