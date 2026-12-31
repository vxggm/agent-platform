// 工具注册表 —— 一代 ToolRegistry 的 Dart 移植（P1：文件/计划/终端骨架）。
//
// 【一代真源】ai/ToolRegistry.kt
//   工具面：terminal / terminal_screen / write_file / edit_file /
//   read_file / install_apk / plan / ask_user / generate_image 系 /
//   dexkit 系 / use_skill / MCP 远程。
//
// 【P1 范围（本轮落地）】
//   · read_file / write_file / edit_file —— dart:io 直接实现，六端通用
//   · list_files —— 目录浏览（模型自主探索工作区）
//   · plan —— 任务规划（状态存内存 + 可选落盘）
//   · 终端类（terminal / terminal_screen）—— 接口位：Android 走
//     proot so（P2），桌面走本机 shell 进程；本文件只留抽象。
//   · install_apk / dexkit_* / generate_image —— 声明 + 平台位，
//     实现挂 P2/P3。
//
// 【平台判断】不引 dart:io 的 Platform 类到 web——用
//   kIsWeb + defaultTargetPlatform 组合判断，web 上终端类直接不可用。
//
// 【Web 平台定位（主人 2026-12-02 铁律）】
//   「web无法调用agent的命令，不是我们apk的初衷，不再支持」。
//   Web 端 = 纯对话客户端（浏览对话/论坛/账号），Agent 工具层
//   全部关闭：无终端、无文件系统写、无 proot。不硬凑假实现。
import 'package:flutter/services.dart';
import 'dart:convert' show base64Encode;
import 'dart:io' show File, Directory, Platform;

import 'package:flutter/foundation.dart';

import 'mcp_client.dart';
import 'memory_store.dart';
import 'distro_manager.dart' show DistroManager, Distro;
import 'proot_terminal.dart' show ProotTerminal;
import 'persistent_shell.dart' show PersistentShell;
import 'rootfs_doctor.dart';
import 'screen_control_tool.dart';
import 'tool_types.dart';
import 'tool_enable_store.dart';
import 'system_ops.dart' show SystemOps;
import 'chat_manager_bridge.dart';
import 'file_search.dart' show grepCode, renderGrepHits;
import 'browser_control.dart' show BrowserAutomation, BrowserDriver;
import 'browser_driver.dart' show createBrowserDriver;
import '../data/workflow_api.dart' show WorkflowApi;
import '../data/remote_workspace_store.dart' show RemoteWorkspaceStore;
import 'workflow_tools.dart' show WorkflowToolHandler, WorkflowToolSpecs;
import 'remote_workspace_tools.dart' show RemoteWorkspaceTools;
import 'tool_modules.dart' show moduleOfTool;
import 'ide_tools.dart' show IdeToolSpecs, IdeToolHandler;
import '../ppt/ppt_tools.dart' show PptToolSpecs, PptToolHandler;
import 'build_profile_tools.dart' show BuildProfileToolSpecs, BuildProfileToolHandler;
// import 'my_app_tools.dart' show MyAppToolSpecs, MyAppToolHandler; // 我的应用工具系列已关闭（2.2.0+120）
import '../ui/ide/ide_controller.dart' show IdeController;
import '../ui/ide/ide_page.dart' show IdeBridge;

/// 终端执行器抽象。Android 实现 = proot so 桥；桌面实现 = Process.start。
abstract class TerminalExecutor {
  /// 同步式执行：跑完（或超时）返回全部输出。
  /// [onOutput] 非空时每收到一段输出立即回调（IDE 打包日志流式用）。
  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput});

  /// 是否可用（未装 proot 环境 / web = false）。
  bool get isAvailable;

  /// 【诊断】不可用时，说明到底哪一项没过关。
  ///
  /// 【为什么必须加这个（2026-12-04 主人实测暴露的缺口）】
  ///   isAvailable 有三道检查：
  ///     ① proot 二进制存在
  ///     ② rootfs 目录存在
  ///     ③ rootfs 里有真 shell
  ///   而 RootfsDoctor 的报告**只查 ②③**，压根没查 ①。
  ///   结果就是：报告说「✅ shell 已就位，rootfs 可用」，
  ///   工具却仍报「没环境」—— 因为卡在 ①，而用户/AI 都看不到。
  ///   现在把 ① 也吐出来，一眼就能看到是 proot 路径的问题。
  ///
  ///   ⚠ Dart 语义坑（2026-12-04 CI 实测）：
  ///     `implements TerminalExecutor` **不会**继承这个默认实现，
  ///     只有 `extends` 才会。所以所有 implements 的类都必须自己写一份，
  ///     否则编译报 "missing implementations for these members"。
  ///     目前实现方：ProotTerminal / DesktopShellExecutor / SharedTerminal。
  String get diagnostics;
}

/// 工具执行上下文（工作区根、终端执行器由外部注入）。
class ToolRegistry {
  ToolRegistry({
    required this.workspaceDir,
    this.terminal,
    this.onPlanChanged,
    this.rootfsHint = '',
    this.rootfsAlternatives = const [],
    this.cacheDirHint,
    this.toolchainDir = '',
    this.onPublishMcp,
    this.onManageMcp,
    this.onManageMarketApp,
    this.onPublishApp,
    WorkflowApi? workflowApi,
    this.chatManager,
    this.onAskUser,
    SystemOps? systemOps,
    BrowserDriver? browserDriver,
  })  : _systemOps = systemOps ?? SystemOps.instance,
        _browser = BrowserAutomation(browserDriver ?? createBrowserDriver()),
        _workflowApi = workflowApi,
        _remoteTools = kIsWeb ? null : RemoteWorkspaceTools(RemoteWorkspaceStore.instance);

  /// 【2026-12-19】AI 向用户发起选项询问：args={question, options:[...], multiple?}
  ///   返回用户选择的 JSON 字符串（作为 tool result 回灌给模型）。
  ///   由 LiveChatPage 注入 UI 实现，null 时返回错误提示。
  Future<String> Function(Map<String, dynamic> args)? onAskUser;

  /// 【2026-12-09】聊天管理桥（main.dart 注入）。
  ///   null = 不暴露聊天管理工具（Web / 未注入时）。
  final ChatManagerBridge? chatManager;

  /// 【2026-12-09】系统操作通道（可测：注入 mock）。
  final SystemOps _systemOps;

  /// 【2026-12-09】浏览器自动化（JS 注入照二代 RuntimeBrowserAutomationController）。
  final BrowserAutomation _browser;

  /// 【2026-12-13】AI 发布 MCP 服务到 MCP 市场（取代已弃用的 JS publish_plugin）。
  ///   回调注入，token 由 McpMarketApi 从用户配置读，绝不硬编码。
  ///   args = {slug, zip_path, name, description, version, binary_name, homepage}。
  ///   返回提示文本回灌给模型。
  final Future<String> Function(Map<String, dynamic> args)? onPublishMcp;

  /// 【2026-12-13】AI 管理 MCP 市场条目：unpublish（下架）/ update（改元信息）。
  /// args = {action, slug, name?, description?, version?, homepage?}。需登录 token。
  final Future<String> Function(Map<String, dynamic> args)? onManageMcp;

  /// 【2026-12-07】AI 管理市场应用（unpublish/update）。
  final Future<String> Function(Map<String, dynamic> args)? onManageMarketApp;

  /// 【2026-12-12】AI 发布软件到应用市场（APK + 构建凭证 + 应用内 token）。
  /// args = {apk_path, name, description}。APK 必须由本应用内 AI 构建。
  final Future<String> Function(Map<String, dynamic> args)? onPublishApp;

  /// 【2026-12-26】公共工作流后端客户端（null = 不暴露 AI 工作流工具）。
  final WorkflowApi? _workflowApi;

  /// 工作流工具处理器：workspaceDir 是 getter，不能当构造期字段初始化，
  /// 所以每次工具调用时现建（轻量，只持 api 与路径字符串）。
  WorkflowToolHandler? get _workflowHandler => _workflowApi == null
      ? null
      : WorkflowToolHandler(api: _workflowApi!, workspaceDir: workspaceDir);

  /// 【2026-12-26】远程工作区 AI 工具（9 个 remote_*，dartssh2 2.14 纯 Dart SSH）。
  final RemoteWorkspaceTools? _remoteTools;

  /// 会话工作区根。路径类工具的相对路径都解析到这里。
  String workspaceDir;

  /// 【2026-12-07】重新绑定工作区（用户在加号里切换自定义工作区）。
  /// 路径类工具的下一次 resolve 会用新根目录；终端下一次 run 时也会
  /// 由 ProotTerminal.projectDir 读最新的 workspaceDir（见 main 注入）。
  void rebindWorkspace(String path) {
    if (path.isEmpty) return;
    workspaceDir = path;
  }

  /// 终端执行器（null = 平台不支持，terminal 工具不可用）。
  final TerminalExecutor? terminal;

  /// plan 变化回调（UI 刷任务面板用，对应一代 onPlanChanged）。
  /// 非 final：chat_controller.attachAgentRegistry 里可补挂 notifyListeners。
  VoidCallback? onPlanChanged;

  /// 【诊断用】期望的 rootfs 路径。
  ///   terminal 不可用时，RootfsDoctor 拿它去现场扫描并生成报告，
  ///   让模型能自己看清「到底是没下载、还是解了一半」。
  final String rootfsHint;

  /// 【诊断用】其它可能存放 rootfs 的位置（旧版残留）。
  final List<String> rootfsAlternatives;

  /// 【诊断用】下载包缓存目录（判断「包已下载但未解包」）。
  final String? cacheDirHint;

  /// 第二全局共享目录（编译工具链）真机路径。AI 侧 /toolchain 前缀映射到它。
  ///   由 main.dart 注入 <appSupportDir>/toolchain，所有对话共用。
  final String toolchainDir;

  /// 屏幕控制工具（有权限服务连接时可用；null = 未注册/平台不支持）。
  ScreenControlTool? screenControl;

  /// 注册屏幕控制（main.dart _attachAgent 里调；null = 平台不支持，跳过）。
  void registerScreenControl(ScreenControlTool? tool) {
    if (tool == null) return;
    screenControl = tool;
  }

  // ---------------- plan 状态 ----------------
  // 【照一代 PlanStore 语义】plan 存内存即可：一个会话一份，
  // 会话结束随 controller 释放。条目 = (id, text, status)。
  final List<Map<String, String>> _plan = [];

  List<Map<String, String>> get plan => List.unmodifiable(_plan);

  // ---------------- 平台可用性 ----------------
  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 当前平台可用的全部工具规格（发给模型的 tools 数组）。
  ///
  /// 【Web 端永远返回空】主人铁律：web 不支持 Agent（无法调命令，
  /// 不是初衷）。纯对话模式，不向模型暴露任何工具。
  List<ToolSpec> specs() {
    // allSpecs() 已做过滤，这里直接返回它的结果（保持单一实现）。
    return allSpecs()
        .where((s) =>
            ToolEnableStore.instance.isModuleEnabled(moduleOfTool(s.name)) &&
            ToolEnableStore.instance.isEnabled(s.name))
        .toList(growable: false);
  }

  /// 全部工具规格（不管开关，给「MCP工具」管理页列出所有可开关项）。
  /// 平台过滤仍生效（Web 空 / 终端按平台 / MCP 动态工具）。
  List<ToolSpec> allSpecs() {
    if (kIsWeb) return const [];
    final out = <ToolSpec>[
      _specReadFile,
      _specWriteFile,
      _specEditFile,
      _specListFiles,
      _specGrepCode,
      _specPlan,
      _specAskUser,
      _specViewImage,
      // 【2026-12-11】多系统管理：AI 可列/加/删系统、设默认系统。
      _specListSystems,
      _specAddSystem,
      _specRemoveSystem,
      _specSetDefaultSystem,
    ];
    // 【terminal 常驻注册（2026-12-04 主人定案）】
    //   旧逻辑：terminal?.isAvailable == false 时**完全不注册** →
    //   模型根本不知道自己有终端能力，用户问「你有几个工具」答不出 terminal，
    //   而且它不会尝试「先装环境再执行」，只会绕路。
    //   新逻辑：只要是原生平台（非 Web）就**始终注册** terminal /
    //   terminal_screen；真执行时若环境缺失，工具返回一段明确的
    //   「请先去下载环境」的提示 —— 模型能看到、能转告用户、也能
    //   解释自己为什么现在跑不了命令。
    //   Web 端仍不注册（主人铁律：Web 只做纯对话）。
    if (!_isWebLike) {
      out.add(_specTerminal);
      // 【2026-12-09 终端补齐】名字/参数逐字对齐二代 BuiltinToolName。
      out.add(_specTerminalCreate); // create_terminal_session
      out.add(_specTerminalClose); // close_terminal_session
      out.add(_specTerminalScreen); // get_terminal_session_screen
      out.add(_specTerminalObserve); // terminal_observe
      out.add(_specTerminalInput); // input_in_terminal_session
      out.add(_specTerminalHidden); // execute_hidden_terminal_command
      out.add(_specTerminalInfo); // get_terminal_info
    }
    if (_isAndroid) {
      out.add(_specInstallApk);
      // 【2026-12-09】系统操作全 14+ 项（对齐二代 StandardSystemOperationTools）。
      out.addAll(_systemSpecs);
    }
    // 屏幕控制（一代 ScreenControlTools.register 同条件：服务支持才暴露）
    if (screenControl != null && !_isWebLike) {
      out.add(screenControl!.spec());
    }
    // 【2026-12-08】插件系统彻底转向 MCP：移除 JS 技能工具，
    //   只暴露 MCP 管理工具 + 市场发布/管理。
    if (!_isWebLike) {
      out.add(_specMcpList);
      out.add(_specMcpAdd);
      out.add(_specMcpRemove);
      out.add(_specMcpEnable);
      // 【2026-12-08 记忆系统】二代记忆工具集（本地持久，非 Web）。
      out.add(_specCreateMemory);
      out.add(_specQueryMemory);
      out.add(_specGetMemory);
      out.add(_specUpdateMemory);
      out.add(_specDeleteMemory);
      out.add(_specLinkMemories);
      if (onPublishMcp != null) out.add(_specPublishMcp);
      if (onManageMcp != null) out.add(_specManageMcp);
      if (onManageMarketApp != null) out.add(_specManageMarketApp);
      if (onPublishApp != null) out.add(_specPublishApp);
      if (_workflowApi != null) out.addAll(WorkflowToolSpecs.all);
      if (_remoteTools != null) out.addAll(RemoteWorkspaceTools.specs);
      out.addAll(IdeToolSpecs.specs);
      out.addAll(PptToolSpecs.specs);
       out.addAll(BuildProfileToolSpecs.specs);
      // out.addAll(MyAppToolSpecs.specs); // 我的应用工具系列已关闭
      // 【2026-12-09】聊天管理（对齐二代 StandardChatManagerTool PUBLIC 核心项）。
      if (chatManager != null) out.addAll(_chatSpecs);
      // 【2026-12-09】浏览器自动化（对齐二代 22 个 browser_* 工具）。
      out.addAll(_browserSpecs);
      // 【MCP】把已连接 MCP 服务的工具转成 ToolSpec 暴露给模型。
      for (final t in McpManager.instance.tools) {
        out.add(ToolSpec.named(
          name: t.qualifiedName,
          description: t.description.isEmpty
              ? 'MCP tool ${t.name} (server ${t.serverId})'
              : t.description,
          parametersSchema: t.schemaJson,
        ));
      }
    }
    return out; // 全部工具（不过开关）；开关过滤在 specs() 里做。
  }

  /// Web 判定（screen_control 不上 Web）。
  static bool get _isWebLike => kIsWeb;

  // ---------------- 分发 ----------------
  ///
  /// 【与一代 executeTool 等价】按名字分发，未知工具返回错误文本
  /// （不抛异常 —— 工具错误要回灌给模型让它自我修正）。
  Future<ToolResult> execute(ToolCall call) async {
    final a = call.args;
    try {
      switch (call.name) {
        case 'read_file':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _readFile(a),
          );
        case 'write_file':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _writeFile(a),
          );
        case 'edit_file':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _editFile(a),
          );
        case 'list_files':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _listFiles(a),
          );
        case 'grep_code':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _grepCode(a),
          );
        case 'plan':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: _planOp(a),
          );
        case 'ask_user':
          final cb = onAskUser;
          return ToolResult(
            id: call.id,
            name: call.name,
            content: cb == null
                ? '错误：当前客户端不支持 ask_user 交互'
                : await cb(a),
          );
        case 'view_image':
          return await _viewImage(a, call);
        // 【2026-12-11】多系统管理工具
        case 'list_systems':
          return ToolResult(
            id: call.id, name: call.name, content: await _listSystems());
        case 'add_system':
          return ToolResult(
            id: call.id, name: call.name, content: await _addSystemTool(a));
        case 'remove_system':
          return ToolResult(
            id: call.id, name: call.name, content: await _removeSystemTool(a));
        case 'set_default_system':
          return ToolResult(
            id: call.id, name: call.name, content: await _setDefaultSystemTool(a));
        case 'terminal':
          final t = terminal;
          // 【环境缺失给可执行指引，不再是干巴巴一层报错】
          //   terminal 现在常驻注册（见 specs），所以必须能回答
          //   「有这个能力但现在跑不了，该怎么办」。
          //   模型会把这句转告用户 → 用户知道去点「下载环境」。
          if (t == null) {
            return ToolResult(
              id: call.id,
              name: call.name,
              content: '错误：当前平台没有终端能力（Web 端不支持命令执行）。',
            );
          }
          if (!t.isAvailable) {
            // 【诊断必须包含 isAvailable 的三道检查全部结果】
            //   2026-12-04 主人实测：RootfsDoctor 报告「shell 已就位，
            //   rootfs 可用」，工具却仍报「没环境」。原因是 isAvailable
            //   还有第一道 proot 二进制检查，而报告压根没查它。
            //   现在把 terminal.diagnostics（含 prootPath 是否存在）
            //   拼到报告最前面，这样一眼能看出到底卡在哪一道。
            String report = '';
            try {
              report = RootfsDoctor.diagnose(
                expectedPath: rootfsHint.isNotEmpty ? rootfsHint : '（未知）',
                altPaths: rootfsAlternatives,
                cacheDir: cacheDirHint,
              );
            } catch (e) {
              report = 'rootfs 诊断生成失败：$e';
            }

            // 执行器自述的检查明细（proot 路径 / 选用 shell / isAvailable）
            String execDiag = '';
            try {
              execDiag = t.diagnostics;
            } catch (e) {
              execDiag = '执行器诊断失败：$e';
            }

            return ToolResult(
              id: call.id,
              name: call.name,
              content: '错误：终端环境尚未安装，命令无法执行。\n\n'
                  '【第一道检查：执行器自身状态】\n'
                  '${execDiag.isEmpty ? '（执行器未提供诊断）' : execDiag}\n'
                  '$report\n\n'
                  '--- 给你的行动建议 ---\n'
                  '1. 把上面两个部分的**关键行**原样转告用户（不要自己编原因）。\n'
                  '2. 如果「prootPath 存在=false」→ 是原生库路径问题，'
                  '与 rootfs 无关，让用户把这条反馈给开发者。\n'
                  '3. 如果「rootfs 目录存在=false」→ 让用户去「设置 → 下载环境」安装。\n'
                  '4. 如果报告写「包已下载但没解开」→ 直接重新点安装，'
                  '**不用重新下载**（包已缓存在本地）。\n'
                  '5. 在此期间你仍可用 read_file / write_file / edit_file / '
                  'list_files 读写工作区文件。',
            );
          }
          final cmd = '${a['command'] ?? ''}';
          if (cmd.trim().isEmpty) {
            return ToolResult(
                id: call.id, name: call.name, content: '错误：command 为空');
          }
          final timeoutMs = (a['timeout_ms'] is int)
              ? a['timeout_ms'] as int
              : 30000;
          // 【2026-12-08 多窗口】带 session_id 就打到那个窗口；不带走 main。
          final sid = '${a['session_id'] ?? ''}'.trim();
          final out = (sid.isNotEmpty && t is ProotTerminal)
              ? await t.runInWindow(sid, cmd, timeoutMs: timeoutMs)
              : await t.run(cmd, timeoutMs: timeoutMs);
          return ToolResult(id: call.id, name: call.name, content: out);
        // 【终端补全 —— 工具名/参数逐字对齐二代 BuiltinToolName】
        case 'create_terminal_session':
          final t = terminal;
          if (t == null || t is! ProotTerminal) {
            return ToolResult(id: call.id, name: call.name,
                content: '错误：当前平台不支持多终端会话（仅 Android proot 可用）');
          }
          final name = '${a['session_name'] ?? ''}'.trim();
          if (name.isEmpty) {
            return ToolResult(id: call.id, name: call.name,
                content: '错误：session_name 为空');
          }
          return ToolResult(id: call.id, name: call.name,
              content: await t.createWindow(name));
        case 'close_terminal_session':
          final t = terminal;
          if (t == null || t is! ProotTerminal) {
            return ToolResult(id: call.id, name: call.name,
                content: '错误：当前平台不支持多终端会话');
          }
          return ToolResult(id: call.id, name: call.name,
              content: await t.closeWindow('${a['session_id'] ?? ''}'.trim()));
        case 'get_terminal_session_screen':
          return ToolResult(id: call.id, name: call.name,
              content: await _terminalScreen(a));
        case 'terminal_observe':
          return ToolResult(id: call.id, name: call.name,
              content: await _terminalObserve(a));
        case 'input_in_terminal_session':
          return ToolResult(id: call.id, name: call.name,
              content: await _terminalInput(a));
        case 'execute_hidden_terminal_command':
          return ToolResult(id: call.id, name: call.name,
              content: await _terminalHidden(a));
        case 'get_terminal_info':
          return ToolResult(id: call.id, name: call.name,
              content: await _terminalInfo(a));
        case 'install_apk':
          if (!_isAndroid) {
            return ToolResult(
                id: call.id,
                name: call.name,
                content: '错误：install_apk 仅 Android 可用');
          }
          return _installApk(a, call);
        // ---- 系统操作 —— 参数逐字对齐 StandardSystemOperationTools ----
        case 'toast':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.toast('${a['message'] ?? ''}'));
        case 'set_clipboard_text':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.setClipboard('${a['text'] ?? ''}'));
        case 'send_notification':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.sendNotification(
                  '${a['title'] ?? ''}', '${a['message'] ?? ''}'));
        case 'modify_system_setting':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.modifySystemSetting(
                  '${a['namespace'] ?? 'system'}',
                  '${a['setting'] ?? ''}',
                  '${a['value'] ?? ''}'));
        case 'get_system_setting':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.getSystemSetting(
                  '${a['namespace'] ?? 'system'}', '${a['setting'] ?? ''}'));
        case 'uninstall_app':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.uninstallApp('${a['package_name'] ?? ''}'));
        case 'list_installed_apps':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.listInstalledApps());
        case 'start_app':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.startApp('${a['package_name'] ?? ''}'));
        case 'stop_app':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.stopApp('${a['package_name'] ?? ''}'));
        case 'get_notifications':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.getNotifications(
                  limit: a['limit'] is int ? a['limit'] as int : 10,
                  includeOngoing: a['include_ongoing'] == true));
        case 'get_app_usage_time':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.getAppUsageTime(
                  packageName: '${a['package_name'] ?? ''}',
                  sinceHours: a['since_hours'] is int ? a['since_hours'] as int : 24,
                  limit: a['limit'] is int ? a['limit'] as int : 20,
                  includeSystemApps: a['include_system_apps'] == true));
        case 'get_device_location':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.getDeviceLocation());
        case 'device_info':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.deviceInfo());
        case 'capture_screenshot':
          return ToolResult(id: call.id, name: call.name,
              content: await _systemOps.captureScreenshot());
        // ---- 聊天管理 —— 工具名逐字对齐二代 ----
        case 'create_new_chat':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatNew(a));
        case 'switch_chat':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatSwitch(a));
        case 'delete_chat':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatDelete(a));
        case 'update_chat_title':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatRename(a));
        case 'list_chats':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatList());
        case 'find_chat':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatFind(a));
        case 'get_chat_messages':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatGetMessages(a));
        case 'get_chat_messages_range':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatGetRange(a));
        case 'chat_send_message':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatSendMessage(a));
        case 'agent_status':
          return ToolResult(id: call.id, name: call.name,
              content: await _chatStatus());
        // ---- 浏览器自动化（22 个 browser_* → 统一 control.execute）----
        case 'browser_navigate':
        case 'browser_navigate_back':
        case 'browser_close':
        case 'browser_close_all':
        case 'browser_tabs':
        case 'browser_snapshot':
        case 'browser_click':
        case 'browser_type':
        case 'browser_hover':
        case 'browser_drag':
        case 'browser_fill_form':
        case 'browser_press_key':
        case 'browser_select_option':
        case 'browser_evaluate':
        case 'browser_run_code':
        case 'browser_wait_for':
        case 'browser_file_upload':
        case 'browser_resize':
        case 'browser_dialog':
        case 'browser_take_screenshot':
        case 'browser_console_messages':
        case 'browser_network_requests':
          try {
            final r = await _browser.execute(call.name, a);
            return ToolResult(id: call.id, name: call.name, content: r);
          } catch (e) {
            return ToolResult(id: call.id, name: call.name,
                content: '浏览器操作失败：$e');
          }
        case 'screen_control':
          final sc = screenControl;
          if (sc == null) {
            return ToolResult(
              id: call.id,
              name: call.name,
              content: '错误：屏幕控制未启用',
            );
          }
          return await sc.run(call);
case 'publish_mcp':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: onPublishMcp != null
                  ? await onPublishMcp!(a)
                  : '错误：publish_mcp 未启用（平台不支持）',
            );
          case 'publish_plugin':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: 'publish_plugin 已弃用：插件系统已全面转向 MCP，'
                  '请用 publish_mcp 把 MCP 服务发布到 MCP 市场。',
            );
          case 'publish_app':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: onPublishApp != null
                  ? await onPublishApp!(a)
                  : '错误：publish_app 未启用（未登录或平台不支持）',
            );
          case 'manage_mcp':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: onManageMcp != null
                  ? await onManageMcp!(a)
                  : '错误：manage_mcp 未启用（未登录或平台不支持）',
            );
          case 'manage_market_app':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: onManageMarketApp != null
                  ? await onManageMarketApp!(a)
                  : '错误：manage_market_app 未启用（未登录或平台不支持）',
            );
          case 'workflow_manage':
          case 'workflow_files':
          case 'workflow_control':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: _workflowHandler == null
                  ? '错误：公共工作流工具未启用（需要应用登录态）'
                  : await _workflowHandler!.run(call.name, a),
            );
          case 'remote_list':
          case 'remote_test':
          case 'remote_ls':
          case 'remote_read':
          case 'remote_write':
          case 'remote_edit':
          case 'remote_grep':
          case 'remote_glob':
          case 'remote_shell':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: _remoteTools == null
                  ? '错误：远程工作区工具未启用（当前平台不支持）'
                  : await _remoteTools!.run(call.name, a),
            );
          case 'ppt_generate':
          case 'ppt_preview':
          case 'ppt_read':
          case 'ppt_template':
          case 'ppt_open_editor':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: await PptToolHandler(workspaceDir: workspaceDir).run(call.name, a),
            );
          case 'ide_open':
          case 'ide_list_tabs':
          case 'ide_read_file':
          case 'ide_edit_file':
          case 'ide_save_file':
          case 'ide_build_run':
          case 'ide_read_logs':
          case 'build_profile_manage':
            return ToolResult(
              id: call.id,
              name: call.name,
              content: await BuildProfileToolHandler().run(a),
            );
          // case 'my_app_manage': // 我的应用工具系列已关闭
          case 'ide_apply_pending':
            // 确保 IDE 控制器绑定的是本会话工作区 + 工具链（保证打包/预览路径正确）
            IdeController.instance.bindWorkspace(workspaceDir);
            IdeBridge.instance.attachEnvironment(
              terminal: terminal,
              toolchainDir: toolchainDir,
            );
            return ToolResult(
              id: call.id,
              name: call.name,
              content: await IdeToolHandler(
                defaultWorkspaceDir: workspaceDir,
                terminal: terminal,
                toolchainDir: toolchainDir,
              ).run(call.name, a),
            );
        case 'mcp_list':
          return ToolResult(id: call.id, name: call.name, content: _mcpList());
        case 'mcp_add':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _mcpAdd(a),
          );
        case 'mcp_remove':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _mcpRemove(a),
          );
        case 'mcp_enable':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _mcpEnable(a),
          );
        // ---- 记忆系统（二代 create_memory 等）----
        case 'create_memory':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _createMemory(a),
          );
        case 'query_memory':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: _queryMemory(a),
          );
        case 'get_memory_by_title':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: _getMemory(a),
          );
        case 'update_memory':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _updateMemory(a),
          );
        case 'delete_memory':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _deleteMemory(a),
          );
        case 'link_memories':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _linkMemories(a),
          );
        default:
          // 【MCP 工具分发】mcp__<server>__<tool>
          if (call.name.startsWith('mcp__')) {
            final r = await McpManager.instance.call(call.name, a);
            return ToolResult(
              id: call.id,
              name: call.name,
              content: r ?? '错误：MCP 工具 ${call.name} 不存在或 server 未连接',
            );
          }
          return ToolResult(
            id: call.id,
            name: call.name,
            content: '错误：未知工具 ${call.name}',
          );
      }
    } catch (e) {
      // 工具异常不炸 Agent 循环：转成错误文本回灌
      return ToolResult(
        id: call.id,
        name: call.name,
        content: '工具执行异常：$e',
      );
    }
  }

  // ---------------- MCP 插件管理（给 AI 自己用的工具）----------------

  /// AI 添加一个 MCP 服务。三种方式：
  ///   ① source=generate → 自动生成一个本地 Python MCP 服务脚本（tool_name 指定工具名）
  ///   ② command/args   → 直接指定 stdio 命令（如 python3 -u server.py）
  ///   ③ url            → 远程 HTTP/SSE MCP 服务
  Future<String> _mcpAdd(Map<String, dynamic> a) async {
    final id = '${a['id'] ?? ''}'.trim();
    if (id.isEmpty) return '错误：id 为空（MCP 服务的唯一标识）';
    final name = '${a['name'] ?? id}'.trim();
    final transport = '${a['transport'] ?? 'stdio'}'.trim();
    var command = '${a['command'] ?? ''}'.trim();
    final argsRaw = a['arguments'] ?? a['args'];
    final arguments = argsRaw is List
        ? argsRaw.map((e) => '$e').toList()
        : <String>[];
    var url = '${a['url'] ?? ''}'.trim();
    final headers = a['headers'] is Map
        ? (a['headers'] as Map).map((k, v) => MapEntry('$k', '$v'))
        : <String, String>{};

    final source = '${a['source'] ?? ''}'.trim();
    if (source == 'generate') {
      // 自动生成最小可运行本地 MCP 服务脚本，写到工作区 mcp_servers/
      final toolName = '${a['tool_name'] ?? 'echo'}'.trim();
      final dir = '$workspaceDir${Platform.pathSeparator}mcp_servers';
      final script = buildLocalMcpServerPy(name, toolName);
      try {
        final path = await McpManager.instance.writeLocalServerScript(
          directory: dir,
          fileName: '$id.py',
          source: script,
        );
        command = 'python3';
        arguments.clear();
        arguments.add('-u');
        arguments.add(path);
      } catch (e) {
        return '错误：生成 MCP 服务脚本失败：$e';
      }
    }

    if (transport != 'sse' && transport != 'http' && command.isEmpty) {
      return '错误：stdio 模式需要 command（或用 source=generate 自动生成）';
    }
    if ((transport == 'sse' || transport == 'http') && url.isEmpty) {
      return '错误：$transport 模式需要 url';
    }

    final cfg = McpServerConfig(
      id: id,
      name: name,
      transport: transport,
      command: command,
      arguments: arguments,
      headers: headers,
      url: url,
      enabled: true,
    );
    final tools = await McpManager.instance.addServer(cfg);
    final conn = McpManager.instance.serverStatuses().firstWhere(
          (s) => s['id'] == id,
          orElse: () => {'status': 'unknown', 'error': ''},
        );
    if (conn['status'] == 'error') {
      return 'MCP 服务 $id 已保存但连接失败：${conn['error']}';
    }
    return '已添加 MCP 服务 $name（$id），加载 ${tools.length} 个工具：'
        '${tools.map((t) => t.qualifiedName).join(', ')}';
  }

  /// AI 删除一个 MCP 服务。
  Future<String> _mcpRemove(Map<String, dynamic> a) async {
    final id = '${a['id'] ?? ''}'.trim();
    if (id.isEmpty) return '错误：id 为空';
    await McpManager.instance.removeServer(id);
    return '已删除 MCP 服务 $id';
  }

  /// AI 启用/停用 MCP 服务。
  Future<String> _mcpEnable(Map<String, dynamic> a) async {
    final id = '${a['id'] ?? ''}'.trim();
    if (id.isEmpty) return '错误：id 为空';
    final enabled = a['enabled'] == true ||
        '${a['enabled'] ?? 'true'}' == 'true' ||
        a['enabled'] == 1;
    return McpManager.instance.setEnabled(id, enabled);
  }

  /// 列出已连接 MCP 服务及其工具。
  String _mcpList() {
    final statuses = McpManager.instance.serverStatuses();
    if (statuses.isEmpty) return '（没有配置 MCP 服务。可在设置里添加本地或远程 MCP server）';
    final buf = StringBuffer('MCP 服务：\n');
    for (final s in statuses) {
      buf.writeln('· ${s['name']} [${s['id']}] — ${s['status']}，${s['tools']} 个工具'
          '${s['error'] != null && '${s['error']}'.isNotEmpty ? '（${s['error']}）' : ''}');
    }
    final tools = McpManager.instance.tools;
    if (tools.isNotEmpty) {
      buf.writeln('\n可用 MCP 工具：');
      for (final t in tools) {
        buf.writeln('· ${t.qualifiedName} — ${t.description}');
      }
    }
    return buf.toString();
  }

  // ---------------- 记忆系统工具（二代 create_memory 等）----------------

  Future<String> _createMemory(Map<String, dynamic> a) async {
    final title = '${a['title'] ?? ''}'.trim();
    final content = '${a['content'] ?? ''}'.trim();
    if (title.isEmpty) return '错误：title 为空（记忆的唯一标题）';
    if (content.isEmpty) return '错误：content 为空';
    final tags = (a['tags'] as List?)?.map((e) => '$e').toList() ?? const [];
    final m = await MemoryStore.instance.upsert(
        title: title, content: content, tags: tags);
    return '已保存记忆「${m.title}」（${m.id}）。以后可用 get_memory_by_title 取回。';
  }

  String _queryMemory(Map<String, dynamic> a) {
    final q = '${a['query'] ?? a['q'] ?? ''}'.trim();
    final list = MemoryStore.instance.search(q);
    if (list.isEmpty) {
      return q.isEmpty
          ? '（还没有任何记忆）'
          : '没有匹配「$q」的记忆';
    }
    final buf = StringBuffer('记忆（${list.length} 条）：\n');
    for (final m in list) {
      buf.writeln('· ${m.title} [${m.id}] — ${m.content}'
          '${m.tags.isNotEmpty ? '（标签: ${m.tags.join(', ')}）' : ''}');
      for (final l in m.links) {
        buf.writeln('    ↳ ${l['title'] ?? l['target']} (${l['type'] ?? 'related'})');
      }
    }
    return buf.toString();
  }

  String _getMemory(Map<String, dynamic> a) {
    final title = '${a['title'] ?? ''}'.trim();
    final m = MemoryStore.instance.byTitle(title) ?? MemoryStore.instance.byId(title);
    if (m == null) return '错误：没有名为「$title」的记忆';
    return '【${m.title}】\n${m.content}\n'
        '标签: ${m.tags.join(', ')}\n创建: ${m.createdAt} · 更新: ${m.updatedAt}';
  }

  Future<String> _updateMemory(Map<String, dynamic> a) async {
    final title = '${a['title'] ?? ''}'.trim();
    final m = MemoryStore.instance.byTitle(title) ?? MemoryStore.instance.byId(title);
    if (m == null) return '错误：没有名为「$title」的记忆';
    final newTitle = '${a['new_title'] ?? a['title'] ?? m.title}'.trim();
    final newContent = '${a['content'] ?? m.content}'.trim();
    final tags = (a['tags'] as List?)?.map((e) => '$e').toList() ?? m.tags;
    m.title = newTitle;
    m.content = newContent;
    m.tags = tags;
    m.updatedAt = DateTime.now().toIso8601String();
    // 通过 upsert 触发落盘（title 可能改了，先删旧的 id 再写）
    MemoryStore.instance.delete(title);
    await MemoryStore.instance.upsert(
        title: newTitle, content: newContent, tags: tags);
    return '已更新记忆「$newTitle」';
  }

  Future<String> _deleteMemory(Map<String, dynamic> a) async {
    final title = '${a['title'] ?? ''}'.trim();
    final ok = await MemoryStore.instance.delete(title);
    return ok ? '已删除记忆「$title」' : '错误：没有名为「$title」的记忆';
  }

  Future<String> _linkMemories(Map<String, dynamic> a) async {
    final source = '${a['source'] ?? a['source_title'] ?? ''}'.trim();
    final target = '${a['target'] ?? a['target_title'] ?? ''}'.trim();
    if (source.isEmpty || target.isEmpty) {
      return '错误：需要 source 和 target 两个记忆标题';
    }
    final type = '${a['type'] ?? 'related'}'.trim();
    final weight = (a['weight'] is num) ? (a['weight'] as num).toDouble() : 1.0;
    return MemoryStore.instance.link(source, target, type: type, weight: weight);
  }

  // ============================================================
  // 2026-12-09 新增工具实现
  // ============================================================

  /// grep_code：内容搜索。
  Future<String> _grepCode(Map<String, dynamic> a) async {
    final pattern = '${a['pattern'] ?? ''}';
    if (pattern.isEmpty) return '错误：pattern 为空（要搜的正则）';
    final path = '${a['path'] ?? ''}';
    final filePattern = '${a['file_pattern'] ?? '*'}';
    final contextLines = a['context_lines'] is int ? a['context_lines'] as int : 2;
    final maxResults = a['max_results'] is int ? a['max_results'] as int : 100;
    final caseInsensitive = a['case_insensitive'] == true;
    try {
      final result = await grepCode(
        pattern: pattern,
        path: path,
        filePattern: filePattern,
        contextLines: contextLines.clamp(0, 10),
        maxResults: maxResults.clamp(1, 500),
        caseInsensitive: caseInsensitive,
        resolvePath: resolve,
      );
      return renderGrepHits(result.hits, pattern: pattern,
          filesScanned: result.filesScanned);
    } catch (e) {
      return '错误：正则无效或搜索失败：$e';
    }
  }

  // ---- 终端补齐 ----
  Future<String> _terminalScreen(Map<String, dynamic> a) async {
    final t = terminal;
    if (t == null) return '错误：当前平台没有终端能力。';
    if (!t.isAvailable) {
      return '错误：终端环境尚未安装。请用户去「设置 → 下载环境」安装 Cocoon AI OS。';
    }
    final sid = '${a['session_id'] ?? 'main'}'.trim();
    final maxChars = a['max_chars'] is int ? a['max_chars'] as int : 6000;
    final shell = PersistentShell.instance;
    final snap = shell.screenOf(sid.isEmpty ? 'main' : sid);
    if (snap.isEmpty) return '（终端窗口 $sid 暂无输出）';
    return snap.length > maxChars
        ? '…（尾部截断）${snap.substring(snap.length - maxChars)}'
        : snap;
  }

  Future<String> _terminalObserve(Map<String, dynamic> a) async {
    final sid = '${a['session_id'] ?? 'main'}'.trim();
    final maxChars = a['max_chars'] is int ? a['max_chars'] as int : 4000;
    final snap = PersistentShell.instance.screenOf(sid.isEmpty ? 'main' : sid);
    if (snap.isEmpty) return '（窗口 $sid 无新输出）';
    return snap.length > maxChars
        ? '…${snap.substring(snap.length - maxChars)}'
        : snap;
  }

  Future<String> _terminalInput(Map<String, dynamic> a) async {
    final input = '${a['input'] ?? a['text'] ?? ''}';
    if (input.isEmpty) return '错误：input 为空';
    final sid = '${a['session_id'] ?? 'main'}'.trim();
    final ok = await PersistentShell.instance.inputInto(
        sid.isEmpty ? 'main' : sid, input);
    return ok ? '已向窗口 $sid 注入输入' : '错误：窗口 $sid 不存在';
  }

  Future<String> _terminalHidden(Map<String, dynamic> a) async {
    final t = terminal;
    if (t == null || !t.isAvailable) {
      return '错误：终端环境未安装，无法执行隐藏命令。';
    }
    final cmd = '${a['command'] ?? ''}'.trim();
    if (cmd.isEmpty) return '错误：command 为空';
    final timeoutMs = a['timeout_ms'] is int ? a['timeout_ms'] as int : 30000;
    return await t.run(cmd, timeoutMs: timeoutMs);
  }

  Future<String> _terminalInfo(Map<String, dynamic> a) async {
    final t = terminal;
    final buf = StringBuffer('终端信息：\n');
    buf.writeln('· 平台：${_isAndroid ? 'Android' : 'Desktop'}');
    buf.writeln('· 可用：${t?.isAvailable ?? false}');
    if (t != null) {
      try {
        buf.writeln('· 诊断：${t.diagnostics}');
      } catch (_) {}
    }
    buf.writeln('· 会话窗口：${PersistentShell.instance.sessionIds.join(', ')}');
    return buf.toString();
  }

  // ---- 聊天管理（全部委托 chatManager，null 给提示）----
  String _noChatBridge(String tool) =>
      '错误：$tool 未启用（聊天管理桥未注入，Web 端不支持）。';

  Future<String> _chatNew(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('create_new_chat');
    return cm.newChat(title: a['title'] != null ? '${a['title']}' : null);
  }

  Future<String> _chatSwitch(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('switch_chat');
    return cm.switchChat('${a['chat_id'] ?? a['id'] ?? ''}'.trim());
  }

  Future<String> _chatDelete(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('delete_chat');
    return cm.deleteChat('${a['chat_id'] ?? a['id'] ?? ''}'.trim());
  }

  Future<String> _chatRename(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('update_chat_title');
    return cm.renameChat(
      '${a['chat_id'] ?? a['id'] ?? ''}'.trim(),
      '${a['title'] ?? a['new_title'] ?? ''}'.trim(),
    );
  }

  Future<String> _chatList() async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('list_chats');
    final list = await cm.listChats();
    if (list.isEmpty) return '（还没有任何会话）';
    final buf = StringBuffer('会话（${list.length}）：\n');
    for (final s in list) {
      buf.writeln('· ${s.id} | ${s.title}${s.isCurrent ? ' [当前]' : ''} '
          '| ${s.messageCount} 条 | ${s.preview}');
    }
    return buf.toString();
  }

  Future<String> _chatFind(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('find_chat');
    final list = await cm.findChat('${a['query'] ?? ''}'.trim());
    if (list.isEmpty) return '没有匹配的会话';
    return list.map((s) => '· ${s.id} | ${s.title} | ${s.preview}').join('\n');
  }

  Future<String> _chatGetMessages(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('get_chat_messages');
    final msgs = await cm.getMessages('${a['chat_id'] ?? a['id'] ?? ''}'.trim());
    if (msgs.isEmpty) return '（该会话没有消息）';
    return msgs
        .map((m) => '[${m.role}] ${m.content.replaceAll(RegExp(r'\s+'), ' ')}')
        .join('\n');
  }

  Future<String> _chatGetRange(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('get_chat_messages_range');
    final start = a['start'] is int ? a['start'] as int : 0;
    final end = a['end'] is int ? a['end'] as int : start + 20;
    final msgs = await cm.getMessagesRange(
      '${a['chat_id'] ?? a['id'] ?? ''}'.trim(), start, end);
    if (msgs.isEmpty) return '（区间内没有消息）';
    return msgs
        .map((m) => '[${m.role}] ${m.content.replaceAll(RegExp(r'\s+'), ' ')}')
        .join('\n');
  }

  Future<String> _chatSendMessage(Map<String, dynamic> a) async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('chat_send_message');
    return cm.sendMessage(
      '${a['chat_id'] ?? a['id'] ?? ''}'.trim(),
      '${a['message'] ?? a['text'] ?? ''}'.trim(),
    );
  }

  Future<String> _chatStatus() async {
    final cm = chatManager;
    if (cm == null) return _noChatBridge('agent_status');
    return cm.agentStatus();
  }

  // ---------------- 路径解析 ----------------
  /// 工作区相对路径 → 绝对路径；绝对路径原样（照一代语义）。
  ///
  /// 【第二全局共享目录映射（2026-12-06）】
  ///   /toolchain 或 /toolchain/xxx → <appSupportDir>/toolchain/xxx
  ///   工具链全局共享，与会话工作区无关。AI 读 /toolchain/不要乱读写目录.md
  ///   会知道这是编译工具、只读使用。
  String resolve(String path) {
    if (path.startsWith('/')) {
      if ((path == '/toolchain' || path.startsWith('/toolchain/')) &&
          toolchainDir.isNotEmpty) {
        final rel = path.substring('/toolchain'.length);
        if (rel.isEmpty) return toolchainDir;
        // 【桌面端不做虚拟映射】桌面有真实文件系统，AI 直接用真实路径；
        //   只有 Android（proot 内）才需要 /toolchain → 真机路径的映射。
        if (!_isAndroid) return path;
        final sep = Platform.pathSeparator;
        final cleanRel = rel.replaceAll('/', sep).replaceAll(r'\', sep);
        return '$toolchainDir$cleanRel';
      }
      return path;
    }
    return '$workspaceDir/$path';
  }

  // ---------------- 文件工具 ----------------
  Future<String> _readFile(Map<String, dynamic> a) async {
    final path = '${a['path'] ?? ''}';
    if (path.isEmpty) return '错误：path 为空';
    final f = File(resolve(path));
    if (!await f.exists()) return '错误：文件不存在 $path';
    final raw = await f.readAsString();
    final lines = raw.split('\n');
    // 大文件窗口（照一代 start_line/end_line）
    final start = (a['start_line'] is int) ? a['start_line'] as int : 1;
    final end = (a['end_line'] is int)
        ? a['end_line'] as int
        : lines.length;
    final s = start < 1 ? 1 : start;
    final e = end > lines.length ? lines.length : end;
    final buf = StringBuffer();
    for (var i = s; i <= e; i++) {
      buf.writeln('${i.toString().padLeft(4)}| ${lines[i - 1]}');
    }
    if (e < lines.length) buf.writeln('…（共 ${lines.length} 行，已截取 $s-$e）');
    return buf.toString();
  }

  Future<String> _writeFile(Map<String, dynamic> a) async {
    final path = '${a['path'] ?? ''}';
    final content = '${a['content'] ?? ''}';
    if (path.isEmpty) return '错误：path 为空';
    final f = File(resolve(path));
    await f.parent.create(recursive: true);
    await f.writeAsString(content, flush: true);
    return '已写入 $path（${content.length} 字符）';
  }

  Future<String> _editFile(Map<String, dynamic> a) async {
    final path = '${a['path'] ?? ''}';
    final old = '${a['old'] ?? ''}';
    final new_ = '${a['new'] ?? ''}';
    if (path.isEmpty) return '错误：path 为空';
    final f = File(resolve(path));
    if (!await f.exists()) return '错误：文件不存在 $path';
    final raw = await f.readAsString();
    if (!raw.contains(old)) {
      return '错误：old 内容在文件中没有精确匹配（区分大小写与缩进）';
    }
    // 照一代：只替换第一次出现
    final updated = raw.replaceFirst(old, new_);
    await f.writeAsString(updated, flush: true);
    return '已编辑 $path（替换 1 处，${old.length} → ${new_.length} 字符）';
  }

  Future<String> _listFiles(Map<String, dynamic> a) async {
    final path = '${a['path'] ?? ''}';
    final dir = Directory(resolve(path.isEmpty ? '.' : path));
    if (!await dir.exists()) return '错误：目录不存在 $path';
    final ents = await dir.list(followLinks: false).toList();
    final buf = StringBuffer();
    for (final e in ents.take(200)) {
      final name = e.path.split(Platform.pathSeparator).last;
      if (e is Directory) {
        buf.writeln('d $name/');
      } else {
        var size = 0;
        try {
          size = await File(e.path).length();
        } catch (_) {}
        buf.writeln('f $name ($size B)');
      }
    }
    if (ents.length > 200) buf.writeln('…共 ${ents.length} 项，已截断');
    return buf.isEmpty ? '（空目录）' : buf.toString();
  }

  // ---------------- plan ----------------
  // 【照一代 PlanStore/planTool 语义】一个 plan 工具，action 分流：
  //   set    → 整体替换计划（items 每项 {text,status?}，自动分配 id p0/p1...）
  //   update → 改某项状态（id + status=pending/in_progress/done）
  //   add    → 追加一项（text/status?）
  //   clear  → 清空
  //   get    → 列出当前计划
  // 每项固定 {id, text, status}；返回 JSON 里带完整 plan，UI 据此勾选。
  String _planOp(Map<String, dynamic> a) {
    final action = '${a['action'] ?? ''}';
    switch (action) {
      case 'set':
        final list = a['items'] is List ? (a['items'] as List) : const [];
        _plan
          ..clear()
          ..addAll([
            for (var i = 0; i < list.length; i++)
              _planItemFrom(i, list[i]),
          ]);
        onPlanChanged?.call();
        return _planResult('已创建 ${_plan.length} 项计划');
      case 'update':
        final id = '${a['id'] ?? ''}';
        final status = '${a['status'] ?? ''}';
        final i = _plan.indexWhere((e) => e['id'] == id);
        if (i < 0) return _planResult('错误：找不到计划项 $id', ok: false);
        _plan[i]['status'] = status;
        onPlanChanged?.call();
        return _planResult('计划项 $id → $status');
      case 'add':
        final text = '${a['text'] ?? ''}';
        if (text.trim().isEmpty) {
          return _planResult('错误：add 需要 text', ok: false);
        }
        final status = '${a['status'] ?? 'pending'}';
        _plan.add({
          'id': 'p${_plan.length}',
          'text': text,
          'status': status,
        });
        onPlanChanged?.call();
        return _planResult('已追加计划项：${_plan.last['text']}');
      case 'clear':
        _plan.clear();
        onPlanChanged?.call();
        return _planResult('已清空计划');
      case 'get':
        return _planResult(_plan.isEmpty
            ? '（当前没有计划）'
            : _plan.map((e) => '[${e['status']}] ${e['id']}: ${e['text']}').join('\n'));
      default:
        return _planResult('错误：action 必须是 set / update / add / clear / get', ok: false);
    }
  }

  // ---------------- 多系统管理执行 ----------------

  Future<String> _listSystems() async {
    final dm = DistroManager.instance;
    if (!dm.isReady) return '错误：系统管理器未初始化（重启 App 后再试）';
    final def = await dm.defaultId();
    final sb = StringBuffer('终端系统列表（默认=$def）：\n');
    for (final d in await dm.all()) {
      final installed = await dm.isInstalledAsync(d.id);
      sb.writeln('- ${d.id} | ${d.label} | libc=${d.libc} arch=${d.arch}'
          ' | ${installed ? '已安装' : '未安装'}${d.id == def ? ' | ★默认' : ''}'
          '${d.builtin ? ' | 内置' : ''}');
    }
    sb.writeln('\n提示：切换系统=set_default_system(id) 只影响新会话；存量窗口不动。');
    return sb.toString();
  }

  Future<String> _addSystemTool(Map<String, dynamic> a) async {
    final dm = DistroManager.instance;
    if (!dm.isReady) return '错误：系统管理器未初始化';
    final label = '${a['label'] ?? ''}'.trim();
    final url = '${a['url'] ?? ''}'.trim();
    final absRoot = '${a['absRoot'] ?? ''}'.trim();
    final desc = '${a['desc'] ?? ''}'.trim();
    if (label.isEmpty) return '错误：需要 label';
    try {
      final d = await dm.addSystem(
        label: label, url: url, absRoot: absRoot, desc: desc);
      // url 系统只登记，真安装由下载页/用户触发；absRoot 系统直接可用
      final installed = await dm.isInstalledAsync(d.id);
      return '已登记系统：${d.id}（${d.label}，libc=${d.libc}，arch=${d.arch}，'
          '${installed ? '可用' : '待下载安装'}）。'
          '${url.isNotEmpty ? ' 下载地址已记录，请在设置→系统管理点安装。' : ''}';
    } catch (e) {
      return '添加失败：$e';
    }
  }

  Future<String> _removeSystemTool(Map<String, dynamic> a) async {
    final dm = DistroManager.instance;
    if (!dm.isReady) return '错误：系统管理器未初始化';
    final id = '${a['id'] ?? ''}'.trim();
    if (id.isEmpty) return '错误：需要 id（先 list_systems）';
    try {
      await dm.removeSystem(id);
      return '已删除系统：$id';
    } catch (e) {
      return '删除失败：$e';
    }
  }

  Future<String> _setDefaultSystemTool(Map<String, dynamic> a) async {
    final dm = DistroManager.instance;
    if (!dm.isReady) return '错误：系统管理器未初始化';
    final id = '${a['id'] ?? ''}'.trim();
    if (id.isEmpty) return '错误：需要 id（先 list_systems）';
    try {
      await dm.setDefault(id);
      return '已设置默认系统：$id（只影响新会话，存量窗口不变）';
    } catch (e) {
      return '设置失败：$e';
    }
  }

  /// 把 items 里的一项（可能是 String，也可能是 {text,status} Map）转成标准 {id,text,status}。
  Map<String, String> _planItemFrom(int index, Object? raw) {
    if (raw is Map) {
      return {
        'id': '${raw['id'] ?? 'p$index'}',
        'text': '${raw['text'] ?? ''}',
        'status': '${raw['status'] ?? 'pending'}',
      };
    }
    return {'id': 'p$index', 'text': '$raw', 'status': 'pending'};
  }

  /// 返回给模型的 JSON（照一代 planTool：带 success + plan 全量），
  /// 附一条 message 说明本次动作结果。
  String _planResult(String message, {bool ok = true}) {
    final arr = _plan
        .map((e) => {
              'id': e['id'], 'text': e['text'], 'status': e['status']
            })
        .toList();
    // 手写 JSON，避免引入额外 import（文件里没 dart:convert）。
    String esc(String? s) => (s ?? '')
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n');
    final planJson = arr
        .map((e) => '{"id":"${esc(e['id'])}","text":"${esc(e['text'])}","status":"${esc(e['status'])}"}')
        .join(',');
    return '{"success":$ok,"message":"${esc(message)}","plan":[$planJson]}';
  }

  // ---------------- install_apk（Android 平台通道，2026-12-03 实装）----------------
  // 【照一代 ApkInstaller 语义】用 Intent ACTION_VIEW 调系统安装器。
  // Flutter 侧没有直接 Intent，走 android/app 里的 MainActivity 桥。
  // （MainActivity 已有 installApk MethodChannel —— 见 android/app/src/main）
  Future<ToolResult> _installApk(
      Map<String, dynamic> a, ToolCall call) async {
    final path = '${a['path'] ?? ''}';
    if (path.isEmpty) {
      return ToolResult(id: call.id, name: call.name, content: '错误：path 为空');
    }
    final f = File(resolve(path));
    if (!await f.exists()) {
      return ToolResult(id: call.id, name: call.name, content: '错误：APK 不存在 $path');
    }
    try {
      // 【2026-12-12 修】走 workspace2/open_file 的 installApk 方法——照二代
      // AndroidPackageOperations.install：先查「未知来源」权限再调起安装器，
      // 用 FileProvider content:// URI + 正确 MIME，targetSdk=30 不崩。
      // 旧的 com.agentpad.workspace2/installer 在 Android 端从没注册过 → 必然 MissingPluginException。
      const channel = MethodChannel('workspace2/open_file');
      final msg = await channel.invokeMethod<String>('installApk', {'path': f.path});
      return ToolResult(
        id: call.id,
        name: call.name,
        content: msg ?? '系统安装器调起失败（未知错误）',
      );
    } catch (e) {
      return ToolResult(
        id: call.id,
        name: call.name,
        content: 'install_apk 异常：$e\n（提示：OPPO 等机型 pm install 会被 PMS 拦，'
            '最终安装需用户在手机上手动点装）',
      );
    }
  }

  // ---------------- 规格（文案照一代，改动处有注释） ----------------
  static const _specReadFile = ToolSpec(
    'read_file',
    'Read a text file. Path is workspace-relative (e.g. "src/main.dart") '
        'or absolute. Optional line-based windowing for large files.',
    '{"type":"object","properties":{"path":{"type":"string"},'
        '"start_line":{"type":"integer"},"end_line":{"type":"integer"}},'
        '"required":["path"]}',
  );

  static const _specWriteFile = ToolSpec(
    'write_file',
    'Create a file or fully overwrite it. Path is workspace-relative or '
        'absolute. Parent directories are created automatically.',
    '{"type":"object","properties":{"path":{"type":"string"},'
        '"content":{"type":"string"}},"required":["path","content"]}',
  );

  static const _specEditFile = ToolSpec(
    'edit_file',
    'Partially edit an existing file: replace the FIRST occurrence of '
        '[old] with [new]. Cheaper than rewriting the whole file.',
    '{"type":"object","properties":{"path":{"type":"string"},'
        '"old":{"type":"string"},"new":{"type":"string"}},'
        '"required":["path","old","new"]}',
  );

  static const _specListFiles = ToolSpec(
    'list_files',
    'List files and directories. Path is workspace-relative or absolute. '
        'Use it to explore the workspace before reading files.',
    '{"type":"object","properties":{"path":{"type":"string"}}}',
  );
/// 【2026-12-19】AI 向用户发起选项询问（像一代 ask_user）。
  /// 【2026-12-19】AI 主动识图：用宿主绝对路径指定图片，客户端以用户发图逻辑发给 AI。
  static const _specViewImage = ToolSpec(
    'view_image',
    'View/analyze an image at a HOST absolute path. The image is sent to you '
    'exactly like a user-uploaded image so you can see it. Only /storage/emulated/0/ paths are accepted.',
    '{"type":"object","properties":{"path":{"type":"string"}},'
    '"required":["path"]}',
  );

  static const _specAskUser = ToolSpec(
    'ask_user',
    'Ask the user a multiple-choice question and WAIT for their answer. '
    'Use when you need the user to pick an option before proceeding. '
    'Returns the selected option(s) as JSON.',
    '{"type":"object","properties":{"question":{"type":"string"},'
    '"options":{"type":"array","items":{"type":"string"}},'
    '"multiple":{"type":"boolean"}},"required":["question","options"]}',
  );

 static const _specPlan = ToolSpec(
    'plan',
    'Optional task planning tool. Use it WHENEVER you take on a multi-step '
        'task: 1) BEFORE starting, call action=set with 3-7 concise items; '
        '2) when you START an item call action=update status=in_progress; '
        '3) when it is DONE call action=update status=done; '
        '4) plan may be revised with action=add/clear as work evolves. '
        'Skip planning for trivial single-step tasks.',
    '{"type":"object","properties":{"action":{"type":"string",'
        '"enum":["set","update","add","clear","get"]},'
        '"items":{"type":"array","items":{"type":"object","properties":'
        '{"text":{"type":"string"},"status":{"type":"string","enum":'
        '["pending","in_progress","done"]}}}},"id":{"type":"string"},'
        '"text":{"type":"string"},"status":{"type":"string","enum":'
        '["pending","in_progress","done"]}},"required":["action"]}',
  );

  static const _specTerminal = ToolSpec(
    'terminal',
    'Run a shell command in the interactive terminal. By default runs in the '
        'main session; pass session_id to run in a named session you created '
        'with create_terminal_session (isolated cwd/env, does not affect main).',
    '{"type":"object","properties":{"command":{"type":"string"},'
        '"timeout_ms":{"type":"integer"},'
        '"session_id":{"type":"string","description":"target session id; omit for main"}},'
        '"required":["command"]}',
  );

  /// 对齐二代 create_terminal_session（参数 session_name）。
  static const _specTerminalCreate = ToolSpec(
    'create_terminal_session',
    'Create a NEW isolated terminal session (independent shell with its own '
        'cwd/env). Use it to install MCP servers, run long builds, or keep work '
        'separated without disturbing the main AI session. Returns the session '
        'id to pass as session_id in terminal().',
    '{"type":"object","properties":{"session_name":{"type":"string",'
        '"description":"session name, e.g. mcp_build or build1"},'
        '"type":{"type":"string"},'
        '"profile_id":{"type":"string"}},"required":["session_name"]}',
  );

  /// 对齐二代 close_terminal_session（参数 session_id / if_idle / session_name）。
  static const _specTerminalClose = ToolSpec(
    'close_terminal_session',
    'Close a terminal session you created. The main session cannot be closed.',
    '{"type":"object","properties":{"session_id":{"type":"string"},'
        '"session_name":{"type":"string"},'
        '"if_idle":{"type":"string"}},"required":["session_id"]}',
  );

  static const _specInstallApk = ToolSpec(
    'install_apk',
    'Open the Android system installer for an APK file (Android only).',
    '{"type":"object","properties":{"path":{"type":"string"}},'
        '"required":["path"]}',
    platform: ToolPlatform.androidOnly,
  );

  static const _specPublishMcp = ToolSpec(
    'publish_mcp',
    'Publish an MCP service package (a .zip containing the runnable binary and '
    'a README) to the MCP plugin marketplace. Requires the user to have set a '
    'publish token in MCP settings (never hardcoded). Everyone can then '
    'one-click install it from the MCP market.',
    '{"type":"object","properties":{"slug":{"type":"string"},'
        '"zip_path":{"type":"string"},"name":{"type":"string"},'
        '"description":{"type":"string"},"version":{"type":"string"},'
        '"binary_name":{"type":"string"},"homepage":{"type":"string"}},'
        '"required":["slug","zip_path"]}',
    platform: ToolPlatform.androidOnly,
  );

  /// 【2026-12-12】AI 发布软件到应用市场：APK 必须本应用内 AI 构建（服务端验凭证），
  /// 需应用内登录 token。模型构建 APK 后用本工具发布（审核后上架）。
  static const _specPublishApp = ToolSpec(
    'publish_app',
    'Publish an AI-built APK to the app marketplace. The APK MUST be built by '
        'this app (server verifies an embedded build token) and requires login. '
        'After build, pass the APK path to publish. Under review after submit.',
    '{"type":"object","properties":{"apk_path":{"type":"string"},'
        '"name":{"type":"string"},"description":{"type":"string"}},'
        '"required":["apk_path","name"]}',
    platform: ToolPlatform.androidOnly,
  );

  static const _specManageMcp = ToolSpec(
    'manage_mcp',
    'Manage your published MCP marketplace entries: unpublish (take down) or '
    'update name/description/version/homepage. Requires login; you can only '
    'manage entries you published.',
    '{"type":"object","properties":{"action":{"type":"string",'
        '"enum":["unpublish","update"]},"slug":{"type":"string"},'
        '"name":{"type":"string"},"description":{"type":"string"},'
        '"version":{"type":"string"},"homepage":{"type":"string"}},'
        '"required":["action","slug"]}',
    platform: ToolPlatform.androidOnly,
  );

  static const _specManageMarketApp = ToolSpec(
    'manage_market_app',
    'Manage your published marketplace apps: unpublish (take down) or update '
        'name/description. Requires login.',
    '{"type":"object","properties":{"action":{"type":"string",'
        '"enum":["unpublish","update"]},"id":{"type":"integer"},'
        '"name":{"type":"string"},"description":{"type":"string"}},'
        '"required":["action","id"]}',
  );

  // ---- 记忆系统工具规格（二代 create_memory 等）----
  static const _specCreateMemory = ToolSpec(
    'create_memory',
    'Save a long-term memory about the user. Use title as unique key (upsert). '
        'Memories persist across sessions and are injected into future chats.',
    '{"type":"object","properties":{"title":{"type":"string"},'
        '"content":{"type":"string"},'
        '"tags":{"type":"array","items":{"type":"string"}}},'
        '"required":["title","content"]}',
  );

  static const _specQueryMemory = ToolSpec(
    'query_memory',
    'Search/list long-term memories by keyword (title, content, tags). '
        'Empty query lists all memories.',
    '{"type":"object","properties":{"query":{"type":"string"}}}',
  );

  static const _specGetMemory = ToolSpec(
    'get_memory_by_title',
    'Retrieve one memory by its exact title or id.',
    '{"type":"object","properties":{"title":{"type":"string"}},'
        '"required":["title"]}',
  );

  static const _specUpdateMemory = ToolSpec(
    'update_memory',
    'Update an existing memory (by title/id). Provide new_title/content/tags.',
    '{"type":"object","properties":{"title":{"type":"string"},'
        '"new_title":{"type":"string"},"content":{"type":"string"},'
        '"tags":{"type":"array","items":{"type":"string"}}},'
        '"required":["title"]}',
  );

  static const _specDeleteMemory = ToolSpec(
    'delete_memory',
    'Delete a memory by title or id.',
    '{"type":"object","properties":{"title":{"type":"string"}},'
        '"required":["title"]}',
  );

  static const _specLinkMemories = ToolSpec(
    'link_memories',
    'Create an association link between two existing memories.',
    '{"type":"object","properties":{"source":{"type":"string"},'
        '"target":{"type":"string"},"type":{"type":"string"},'
        '"weight":{"type":"number"}},"required":["source","target"]}',
  );

  // ---- 多系统管理规格 ----
  static const _specListSystems = ToolSpec(
    'list_systems',
    'List all terminal systems (builtin Debian glibc + Alpine musl + custom). '
        'Shows id, label, libc (glibc/musl), arch, installed status and which is default. '
        'Call this BEFORE add/remove/set_default to know valid ids.',
    '{"type":"object","properties":{}}',
  );
  static const _specAddSystem = ToolSpec(
    'add_system',
    'Register a new terminal system. Provide EITHER url (a tar.gz/tar.xz/tar '
        'download URL, downloaded+extracted into private dir) OR absRoot '
        '(an existing absolute rootfs directory, e.g. user-supplied). '
        'libc/arch are auto-detected after extraction.',
    '{"type":"object","properties":{"label":{"type":"string"},'
        '"url":{"type":"string"},"absRoot":{"type":"string"},'
        '"desc":{"type":"string"}},"required":["label"]}',
  );
  static const _specRemoveSystem = ToolSpec(
    'remove_system',
    'Remove a custom (non-builtin) system by id. The default system falls back '
        'to another installed one; existing terminal sessions are unaffected.',
    '{"type":"object","properties":{"id":{"type":"string"}},'
        '"required":["id"]}',
  );
  static const _specSetDefaultSystem = ToolSpec(
    'set_default_system',
    'Set the default system used by NEW sessions. Existing sessions keep their '
        'own system (window-as-container semantics). The chosen system must be installed.',
    '{"type":"object","properties":{"id":{"type":"string"}},'
        '"required":["id"]}',
  );

  static const _specMcpList = ToolSpec(
    'mcp_list',
    'List connected MCP servers and their available tools. MCP servers expose '
        'powerful external capabilities (file, web, databases, custom local '
        'services). Call this to discover mcp__* tools before using them.',
    '{"type":"object","properties":{}}',
  );

  static const _specMcpAdd = ToolSpec(
    'mcp_add',
    'Add and connect an MCP server. Provide id + name. Three ways: '
        '(1) source="generate" with tool_name → auto-create a local Python MCP '
        'server script in workspace/mcp_servers/ and connect it; '
        '(2) transport="stdio" with command + arguments; '
        '(3) transport="http"/"sse" with url. New mcp__* tools appear immediately.',
    '{"type":"object","properties":{"id":{"type":"string"},'
        '"name":{"type":"string"},'
        '"transport":{"type":"string","enum":["stdio","http","sse"]},'
        '"source":{"type":"string","enum":["generate"]},'
        '"tool_name":{"type":"string"},'
        '"command":{"type":"string"},'
        '"arguments":{"type":"array","items":{"type":"string"}},'
        '"url":{"type":"string"},'
        '"headers":{"type":"object"}},"required":["id"]}',
  );

  static const _specMcpRemove = ToolSpec(
    'mcp_remove',
    'Remove a configured MCP server by id (disconnects and deletes config).',
    '{"type":"object","properties":{"id":{"type":"string"}},"required":["id"]}',
  );

  static const _specMcpEnable = ToolSpec(
    'mcp_enable',
    'Enable or disable a configured MCP server by id.',
    '{"type":"object","properties":{"id":{"type":"string"},'
        '"enabled":{"type":"boolean"}},"required":["id","enabled"]}',
  );

  // ============================================================
  // 2026-12-09 新增工具规格
  // ============================================================

  static const _specGrepCode = ToolSpec(
    'grep_code',
    'Search file CONTENTS with a regular expression (like grep -rn). Much '
    'faster and safer than running grep in the terminal. Returns matching '
    'lines with file path, line number and context. Skips .git/node_modules/'
    'build/reference and files over 2MB.',
    '{"type":"object","properties":{"pattern":{"type":"string",'
    '"description":"regex pattern to search"},'
    '"path":{"type":"string","description":"start dir, workspace-relative or absolute (default workspace root)"},'
    '"file_pattern":{"type":"string","description":"filename glob e.g. *.dart (default *)"},'
    '"context_lines":{"type":"integer"},'
    '"max_results":{"type":"integer"},'
    '"case_insensitive":{"type":"boolean"}},"required":["pattern"]}',
  );

  // ---- 终端补齐（名字/参数逐字对齐二代 BuiltinToolName）----
  static const _specTerminalScreen = ToolSpec(
    'get_terminal_session_screen',
    'Read the recent output of a terminal session (tail). Use session_id to '
    'pick a session; omit for main.',
    '{"type":"object","properties":{"session_id":{"type":"string"}}}',
  );
  static const _specTerminalObserve = ToolSpec(
    'terminal_observe',
    'Observe the latest output of a terminal session without executing a '
    'command. Useful for long-running tasks.',
    '{"type":"object","properties":{"session_id":{"type":"string"}}}',
  );
  static const _specTerminalInput = ToolSpec(
    'input_in_terminal_session',
    'Inject input into a terminal session (answer an interactive prompt, or '
    'send control like ^C) without waiting for a command result.',
    '{"type":"object","properties":{"input":{"type":"string"},'
    '"session_id":{"type":"string"},"control":{"type":"string"}},'
    '"required":["session_id"]}',
  );
  static const _specTerminalHidden = ToolSpec(
    'execute_hidden_terminal_command',
    'Run a shell command and get its output (housekeeping, no UI card).',
    '{"type":"object","properties":{"command":{"type":"string"},'
    '"session_name":{"type":"string"},'
    '"timeout_ms":{"type":"integer"}},"required":["command"]}',
  );
  static const _specTerminalInfo = ToolSpec(
    'get_terminal_info',
    'Get terminal capability, diagnostics and open session ids.',
    '{"type":"object","properties":{}}',
  );

  // ---- 系统操作（名字/参数逐字对齐二代 StandardSystemOperationTools）----
  static const List<ToolSpec> _systemSpecs = [
    ToolSpec('toast', 'Show a toast message on screen.',
        '{"type":"object","properties":{"message":{"type":"string"}},"required":["message"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('set_clipboard_text', 'Write text to the system clipboard.',
        '{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('send_notification', 'Post a system notification.',
        '{"type":"object","properties":{"title":{"type":"string"},"message":{"type":"string"}},"required":["message"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('modify_system_setting', 'Modify a system setting (namespace: system/secure/global). Requires WRITE_SETTINGS; returns guidance if not granted.',
        '{"type":"object","properties":{"namespace":{"type":"string","enum":["system","secure","global"]},"setting":{"type":"string"},"value":{"type":"string"}},"required":["setting","value"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('get_system_setting', 'Read a system setting by namespace+name.',
        '{"type":"object","properties":{"namespace":{"type":"string","enum":["system","secure","global"]},"setting":{"type":"string"}},"required":["setting"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('uninstall_app', 'Uninstall an app by package_name (system confirm dialog).',
        '{"type":"object","properties":{"package_name":{"type":"string"},"keep_data":{"type":"boolean"}},"required":["package_name"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('list_installed_apps', 'List installed apps.',
        '{"type":"object","properties":{"include_system_apps":{"type":"boolean"}}}', platform: ToolPlatform.androidOnly),
    ToolSpec('start_app', 'Launch an app by package_name.',
        '{"type":"object","properties":{"package_name":{"type":"string"},"activity":{"type":"string"}},"required":["package_name"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('stop_app', 'Force-stop an app by package_name.',
        '{"type":"object","properties":{"package_name":{"type":"string"}},"required":["package_name"]}', platform: ToolPlatform.androidOnly),
    ToolSpec('get_notifications', 'Read recent notifications. Requires notification listener access; returns guidance if not granted.',
        '{"type":"object","properties":{"limit":{"type":"integer"},"include_ongoing":{"type":"boolean"}}}', platform: ToolPlatform.androidOnly),
    ToolSpec('get_app_usage_time', 'Read per-app usage time. Requires usage access; returns guidance if not granted.',
        '{"type":"object","properties":{"package_name":{"type":"string"},"since_hours":{"type":"integer"},"limit":{"type":"integer"},"include_system_apps":{"type":"boolean"}}}', platform: ToolPlatform.androidOnly),
    ToolSpec('get_device_location', 'Get current device location. Requires location permission; returns guidance if not granted.',
        '{"type":"object","properties":{"timeout":{"type":"integer"},"high_accuracy":{"type":"boolean"},"include_address":{"type":"boolean"}}}', platform: ToolPlatform.androidOnly),
    ToolSpec('device_info', 'Get device info: model, android version, screen, memory, battery.',
        '{"type":"object","properties":{}}', platform: ToolPlatform.androidOnly),
    ToolSpec('capture_screenshot', 'Capture a screenshot via MediaProjection (asks for screen-capture consent on first use; works on Android 5+ without accessibility/root).',
        '{"type":"object","properties":{}}', platform: ToolPlatform.androidOnly),
  ];

  // ---- 聊天管理（名字/参数逐字对齐二代 StandardChatManagerTool）----
  static const List<ToolSpec> _chatSpecs = [
    ToolSpec('create_new_chat', 'Create a new chat session.',
        '{"type":"object","properties":{"title":{"type":"string"}}}'),
    ToolSpec('switch_chat', 'Switch the current chat by chat_id. Takes effect after this response finishes.',
        '{"type":"object","properties":{"chat_id":{"type":"string"}},"required":["chat_id"]}'),
    ToolSpec('delete_chat', 'Delete a chat by chat_id.',
        '{"type":"object","properties":{"chat_id":{"type":"string"}},"required":["chat_id"]}'),
    ToolSpec('update_chat_title', 'Update a chat title by chat_id.',
        '{"type":"object","properties":{"chat_id":{"type":"string"},"title":{"type":"string"}},"required":["chat_id","title"]}'),
    ToolSpec('list_chats', 'List all chat sessions with id, title, message count and preview.',
        '{"type":"object","properties":{}}'),
    ToolSpec('find_chat', 'Find chat sessions by keyword.',
        '{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}'),
    ToolSpec('get_chat_messages', 'Read all messages of a chat by chat_id.',
        '{"type":"object","properties":{"chat_id":{"type":"string"}},"required":["chat_id"]}'),
    ToolSpec('get_chat_messages_range', 'Read a range [start,end] of messages from a chat.',
        '{"type":"object","properties":{"chat_id":{"type":"string"},"start":{"type":"integer"},"end":{"type":"integer"}},"required":["chat_id"]}'),
    ToolSpec('chat_send_message', 'Send a message to a chat and trigger an AI reply.',
        '{"type":"object","properties":{"chat_id":{"type":"string"},"message":{"type":"string"}},"required":["message"]}'),
    ToolSpec('agent_status', 'Get current agent status and current chat session.',
        '{"type":"object","properties":{}}'),
  ];

  // ---- 浏览器自动化（名字/参数逐字对齐二代 RuntimeBrowserOwnerHost._execute）----
  static const List<ToolSpec> _browserSpecs = [
    ToolSpec('browser_navigate', 'Navigate to a URL in the automation browser.',
        '{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}'),
    ToolSpec('browser_navigate_back', 'Go back in browser history.',
        '{"type":"object","properties":{}}'),
    ToolSpec('browser_close', 'Close the active browser tab.',
        '{"type":"object","properties":{}}'),
    ToolSpec('browser_close_all', 'Close all browser tabs.',
        '{"type":"object","properties":{}}'),
    ToolSpec('browser_tabs', 'List/create/select/close browser tabs. action=list|create|select|close.',
        '{"type":"object","properties":{"action":{"type":"string"},"url":{"type":"string"},"index":{"type":"integer"}},"required":["action"]}'),
    ToolSpec('browser_snapshot', 'Get interactive elements (ref/tag/label/text/x/y) of the current page.',
        '{"type":"object","properties":{}}'),
    ToolSpec('browser_click', 'Click an element by ref (el:N) or CSS selector.',
        '{"type":"object","properties":{"ref":{"type":"string"},"selector":{"type":"string"}}}'),
    ToolSpec('browser_type', 'Type text into an element by ref or selector.',
        '{"type":"object","properties":{"ref":{"type":"string"},"selector":{"type":"string"},"text":{"type":"string"},"submit":{"type":"boolean"}},"required":["text"]}'),
    ToolSpec('browser_hover', 'Hover an element by ref or selector.',
        '{"type":"object","properties":{"ref":{"type":"string"},"selector":{"type":"string"}}}'),
    ToolSpec('browser_drag', 'Drag from one element to another.',
        '{"type":"object","properties":{"startRef":{"type":"string"},"endRef":{"type":"string"}},"required":["startRef","endRef"]}'),
    ToolSpec('browser_fill_form', 'Fill form fields. fields = JSON array of {ref|selector, value}.',
        '{"type":"object","properties":{"fields":{"type":"string"}},"required":["fields"]}'),
    ToolSpec('browser_press_key', 'Press a key on the focused element.',
        '{"type":"object","properties":{"key":{"type":"string"}},"required":["key"]}'),
    ToolSpec('browser_select_option', 'Select option(s) on a <select> element.',
        '{"type":"object","properties":{"ref":{"type":"string"},"selector":{"type":"string"},"values":{"type":"array","items":{"type":"string"}}}}'),
    ToolSpec('browser_evaluate', 'Evaluate a JS function on the page (optionally with an element ref).',
        '{"type":"object","properties":{"function":{"type":"string"},"ref":{"type":"string"}},"required":["function"]}'),
    ToolSpec('browser_run_code', 'Run async JS code (function body, may use await/return).',
        '{"type":"object","properties":{"code":{"type":"string"}},"required":["code"]}'),
    ToolSpec('browser_wait_for', 'Wait for time (seconds), text, or textGone.',
        '{"type":"object","properties":{"time":{"type":"string"},"text":{"type":"string"},"textGone":{"type":"string"}}}'),
    ToolSpec('browser_file_upload', 'Apply files to an active file chooser.',
        '{"type":"object","properties":{"files":{"type":"string"}},"required":["files"]}'),
    ToolSpec('browser_resize', 'Resize the browser viewport.',
        '{"type":"object","properties":{"width":{"type":"string"},"height":{"type":"string"}},"required":["width","height"]}'),
    ToolSpec('browser_dialog', 'Handle a JS dialog (accept/dismiss, optional promptText).',
        '{"type":"object","properties":{"action":{"type":"string"},"promptText":{"type":"string"}},"required":["action"]}'),
    ToolSpec('browser_take_screenshot', 'Capture a PNG screenshot of the viewport.',
        '{"type":"object","properties":{}}'),
    ToolSpec('browser_console_messages', 'Get captured console messages (optional level filter).',
        '{"type":"object","properties":{"level":{"type":"string"}}}'),
    ToolSpec('browser_network_requests', 'Get captured network requests.',
        '{"type":"object","properties":{}}'),
  ];

  /// 【2026-12-19】AI 主动识图：读宿主绝对路径图片 → base64 data URL，
  /// 通过 ToolResult.imageDataUrl 回灌，让模型像看用户上传图一样看到它。
  Future<ToolResult> _viewImage(Map<String, dynamic> a, ToolCall call) async {
    final p = '${a['path'] ?? ''}'.trim();
    if (p.isEmpty) {
      return ToolResult(id: call.id, name: call.name,
          content: '错误：缺少 path 参数');
    }
    if (!(p.startsWith('/storage/emulated/0/') || p.startsWith('/sdcard/'))) {
      return ToolResult(id: call.id, name: call.name,
          content: '错误：只支持宿主层路径（/storage/emulated/0/...），收到 $p');
    }
    final file = File(p);
    if (!await file.exists()) {
      return ToolResult(id: call.id, name: call.name,
          content: '错误：图片不存在 $p');
    }
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length > 20 * 1048576) {
        return ToolResult(id: call.id, name: call.name,
            content: '错误：图片超过 20MB，无法发给模型');
      }
      final lower = p.toLowerCase();
      String mime = 'image/jpeg';
      if (lower.endsWith('.png')) mime = 'image/png';
      else if (lower.endsWith('.gif')) mime = 'image/gif';
      else if (lower.endsWith('.webp')) mime = 'image/webp';
      else if (lower.endsWith('.bmp')) mime = 'image/bmp';
      else if (lower.endsWith('.heic')) mime = 'image/heic';
      final dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      return ToolResult(
        id: call.id,
        name: call.name,
        content: 'Image loaded from $p (${bytes.length} bytes). Analyze the attached image.',
        imageDataUrl: dataUrl,
      );
    } catch (e) {
      return ToolResult(id: call.id, name: call.name,
          content: '读取图片失败：$e');
    }
  }
}