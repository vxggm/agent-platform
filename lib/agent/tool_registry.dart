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
import 'dart:io' show File, Directory, Platform;

import 'package:flutter/foundation.dart';

import 'mcp_client.dart';
import 'plugin_installer.dart';
import 'rootfs_doctor.dart';
import 'screen_control_tool.dart';
import 'skill_engine.dart';
import 'tool_types.dart';

/// 终端执行器抽象。Android 实现 = proot so 桥；桌面实现 = Process.start。
abstract class TerminalExecutor {
  /// 同步式执行：跑完（或超时）返回全部输出。
  Future<String> run(String command, {int timeoutMs = 30000});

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
    this.onPublishPlugin,
    this.onManageMarketApp,
  });

  /// 【2026-12-07】AI 发布插件到市场：回调注入（不硬编码 token，
  ///   由持有 MarketApi 的 main 提供）。args = {plugin_id, name, description}。
  ///   返回提示文本回灌给模型。
  final Future<String> Function(Map<String, dynamic> args)? onPublishPlugin;

  /// 【2026-12-07】AI 管理市场应用（unpublish/update）。
  final Future<String> Function(Map<String, dynamic> args)? onManageMarketApp;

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
  final VoidCallback? onPlanChanged;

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
    if (kIsWeb) return const [];
    final out = <ToolSpec>[
      _specReadFile,
      _specWriteFile,
      _specEditFile,
      _specListFiles,
      _specPlan,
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
      out.add(_specTerminalScreen);
    }
    if (_isAndroid) {
      out.add(_specInstallApk);
    }
    // 屏幕控制（一代 ScreenControlTools.register 同条件：服务支持才暴露）
    if (screenControl != null && !_isWebLike) {
      out.add(screenControl!.spec());
    }
    // JS 技能（use_skill）：非 Web 平台常驻暴露。
    // 未加载时描述里给出「list」用法，模型可先 list 再看有哪些技能。
    if (!_isWebLike) {
      out.add(_specUseSkill);
      // 【2026-12-07】一代 AI 插件管理全家桶。
      out.add(_specInstallPlugin);
      out.add(_specListPlugins);
      out.add(_specCreateSkill);
      out.add(_specListSkills);
      out.add(_specDeleteSkill);
      out.add(_specMcpList);
      if (onPublishPlugin != null) out.add(_specPublishPlugin);
      if (onManageMarketApp != null) out.add(_specManageMarketApp);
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
    return out;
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
        case 'plan':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: _planOp(a),
          );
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
          final out = await t.run(
            cmd,
            timeoutMs: (a['timeout_ms'] is int)
                ? a['timeout_ms'] as int
                : 30000,
          );
          return ToolResult(id: call.id, name: call.name, content: out);
        case 'terminal_screen':
          // 常驻注册后必须回答「有这能力但暂时不可用」。
          return ToolResult(
            id: call.id,
            name: call.name,
            content: terminal?.isAvailable ?? false
                ? '错误：terminal_screen 尚未接入（P2 共享终端 so 落地后可用）'
                : '错误：终端环境尚未安装，无法读取终端输出。\n'
                    '请用户先在「设置 → 下载环境」安装 Cocoon AI OS 后再试。',
          );
        case 'install_apk':
          if (!_isAndroid) {
            return ToolResult(
                id: call.id,
                name: call.name,
                content: '错误：install_apk 仅 Android 可用');
          }
          return _installApk(a, call);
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
        case 'use_skill':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _useSkill(a),
          );
        case 'install_plugin':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _installPlugin(a),
          );
        case 'list_plugins':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await PluginInstaller.instance.listInstalled(),
          );
        case 'publish_plugin':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: onPublishPlugin != null
                ? await onPublishPlugin!(a)
                : '错误：publish_plugin 未启用（未登录或平台不支持）',
          );
        case 'manage_market_app':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: onManageMarketApp != null
                ? await onManageMarketApp!(a)
                : '错误：manage_market_app 未启用（未登录或平台不支持）',
          );
        case 'create_skill':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _createSkill(a),
          );
        case 'list_skills':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _listSkills(),
          );
        case 'delete_skill':
          return ToolResult(
            id: call.id,
            name: call.name,
            content: await _deleteSkill(a),
          );
        case 'mcp_list':
          // 管理入口：列出已连接 MCP 服务及其工具。
          return ToolResult(id: call.id, name: call.name, content: _mcpList());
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

  // ---------------- JS 技能（use_skill）----------------
  // 【照一代 use_skill】action=list 列技能；action=run 用 skill_id + params 调
  //   main.js 的 run(params)，返回 JSON 字符串回灌给模型。
  Future<String> _useSkill(Map<String, dynamic> a) async {
    final sm = SkillManager.instance;
    final action = '${a['action'] ?? ''}';
    if (action == 'list') {
      await sm.loadAll();
      final ms = sm.manifests;
      if (ms.isEmpty) return '（当前没有可用技能）';
      return ms
          .map((m) =>
              '${m.id} — ${m.name} v${m.version}\n  ${m.description}')
          .join('\n');
    }
    if (action == 'run') {
      final id = '${a['skill_id'] ?? a['skillId'] ?? ''}';
      if (id.isEmpty) return '错误：skill_id 为空（先用 action=list 看有哪些技能）';
      final rawParams = a['params'];
      final params = rawParams is Map
          ? Map<String, dynamic>.from(rawParams)
          : <String, dynamic>{};
      return await sm.invoke(id, params);
    }
    return '错误：action 必须是 list 或 run';
  }

  // ---------------- AI 插件管理全家桶（一代 ToolRegistry.kt:91-124）----------------
  Future<String> _installPlugin(Map<String, dynamic> a) async {
    final url = '${a['url'] ?? ''}';
    final path = '${a['path'] ?? ''}';
    if (url.isNotEmpty) {
      final r = await PluginInstaller.instance.installFromUrl(url);
      return r.ok
          ? '${r.message}\n提示：用 use_skill(action=run, skill_id=${r.id}) 立即调用；'
              '撤销发布用 manage_market_app(action=unpublish)'
          : r.message;
    }
    if (path.isNotEmpty) {
      final r = await PluginInstaller.instance.installFromPath(resolve(path));
      return r.message;
    }
    return '错误：url 和 path 至少给一个（url=市场下载直链，path=本地 zip）';
  }

  Future<String> _createSkill(Map<String, dynamic> a) async {
    final manifestJson = '${a['manifest'] ?? a['manifest_json'] ?? ''}';
    if (manifestJson.trim().isEmpty) {
      return '错误：manifest 为空（给完整 JSON，含 id/name/main）';
    }
    final rawFiles = a['files'];
    final files = <String, String>{};
    if (rawFiles is Map) {
      rawFiles.forEach((k, v) => files['$k'] = '$v');
    }
    final r = await PluginInstaller.instance.installFromSource(
      manifestJson: manifestJson,
      files: files,
    );
    return r.message;
  }

  Future<String> _listSkills() async {
    await SkillManager.instance.loadAll();
    final ms = SkillManager.instance.manifests;
    if (ms.isEmpty) return '（没有技能；用 create_skill 创建，或 install_plugin 安装）';
    return ms
        .map((m) => '${m.id} — ${m.name} v${m.version} (${m.main})\n  ${m.description}')
        .join('\n');
  }

  Future<String> _deleteSkill(Map<String, dynamic> a) async {
    final id = '${a['skill_id'] ?? a['id'] ?? ''}'.trim();
    if (id.isEmpty) return '错误：skill_id 为空';
    final ok = await PluginInstaller.instance.uninstall(id);
    return ok ? '已卸载技能 $id' : '卸载失败：技能 $id 不存在或路径非法';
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
  // 【照一代 PlanStore 语义】
  //   action=set        → 整体替换计划（3-7 项，每项一行）
  //   action=update     → 改某项状态（pending/in_progress/done）
  String _planOp(Map<String, dynamic> a) {
    final action = '${a['action'] ?? ''}';
    switch (action) {
      case 'set':
        final items = a['items'];
        final list = items is List ? items : const [];
        _plan
          ..clear()
          ..addAll([
            for (var i = 0; i < list.length; i++)
              {
                'id': 'p$i',
                'text': '${list[i]}',
                'status': 'pending',
              }
          ]);
        onPlanChanged?.call();
        return '已创建 ${_plan.length} 项计划';
      case 'update':
        final id = '${a['id'] ?? ''}';
        final status = '${a['status'] ?? ''}';
        final i = _plan.indexWhere((e) => e['id'] == id);
        if (i < 0) return '错误：找不到计划项 $id';
        _plan[i]['status'] = status;
        onPlanChanged?.call();
        return '计划项 $id → $status';
      case 'get':
        return _plan.isEmpty
            ? '（当前没有计划）'
            : _plan
                .map((e) => '[${e['status']}] ${e['id']}: ${e['text']}')
                .join('\n');
      default:
        return '错误：action 必须是 set / update / get';
    }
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
      const channel = MethodChannel('com.agentpad.workspace2/installer');
      final r = await channel.invokeMethod<bool>('installApk', {'path': f.path});
      return ToolResult(
        id: call.id,
        name: call.name,
        content: r == true
            ? '已调起系统安装器：$path（用户需手动点装）'
            : '系统安装器调起失败（可能缺少安装权限）',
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

  static const _specPlan = ToolSpec(
    'plan',
    'Optional task planning tool. Use it WHENEVER you take on a multi-step '
        'task: 1) BEFORE starting, call action=set with 3-7 items; '
        '2) when starting an item call action=update status=in_progress; '
        '3) when done call action=update status=done.',
    '{"type":"object","properties":{"action":{"type":"string",'
        '"enum":["set","update","get"]},'
        '"items":{"type":"array","items":{"type":"string"}},'
        '"id":{"type":"string"},'
        '"status":{"type":"string","enum":["pending","in_progress","done"]}},'
        '"required":["action"]}',
  );

  static const _specTerminal = ToolSpec(
    'terminal',
    'Run a shell command in the current interactive terminal directory',
    '{"type":"object","properties":{"command":{"type":"string"},'
        '"timeout_ms":{"type":"integer"}},"required":["command"]}',
  );

  static const _specTerminalScreen = ToolSpec(
    'terminal_screen',
    'Read output for a running or interactive task.',
    '{"type":"object","properties":{"session_id":{"type":"string"},'
        '"max_chars":{"type":"integer"}}}',
  );

  static const _specInstallApk = ToolSpec(
    'install_apk',
    'Open the Android system installer for an APK file (Android only).',
    '{"type":"object","properties":{"path":{"type":"string"}},'
        '"required":["path"]}',
    platform: ToolPlatform.androidOnly,
  );

  static const _specUseSkill = ToolSpec(
    'use_skill',
    'Run a JavaScript skill (plugin) to process text, JSON, or other tasks. '
        'Call action=list first to discover available skills and their ids, '
        'then action=run with skill_id and params. Skills return JSON.',
    '{"type":"object","properties":{"action":{"type":"string",'
        '"enum":["list","run"]},'
        '"skill_id":{"type":"string"},'
        '"params":{"type":"object"}},'
        '"required":["action"]}',
  );

  static const _specInstallPlugin = ToolSpec(
    'install_plugin',
    'Install a plugin/skill from a market download URL or a local zip path. '
        'Downloads, unpacks, verifies manifest.json, and makes it immediately '
        'callable via use_skill. Provide url OR path.',
    '{"type":"object","properties":{"url":{"type":"string"},'
        '"path":{"type":"string"}}}',
  );

  static const _specListPlugins = ToolSpec(
    'list_plugins',
    'List locally installed plugins/skills with id, name and version.',
    '{"type":"object","properties":{}}',
  );

  static const _specPublishPlugin = ToolSpec(
    'publish_plugin',
    'Publish a locally installed plugin to the app marketplace (no review). '
        'Everyone can then one-click install it. Use manage_market_app to revoke.',
    '{"type":"object","properties":{"plugin_id":{"type":"string"},'
        '"name":{"type":"string"},"description":{"type":"string"}},'
        '"required":["plugin_id","name"]}',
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

  static const _specCreateSkill = ToolSpec(
    'create_skill',
    'Create a JavaScript skill from source without packing a zip. Provide a '
        'full manifest JSON (id/name/main) and a files map (relative path -> '
        'content) that must include the entry JS file.',
    '{"type":"object","properties":{"manifest":{"type":"string"},'
        '"files":{"type":"object"}},"required":["manifest","files"]}',
  );

  static const _specListSkills = ToolSpec(
    'list_skills',
    'List available skills (same as use_skill action=list).',
    '{"type":"object","properties":{}}',
  );

  static const _specDeleteSkill = ToolSpec(
    'delete_skill',
    'Uninstall/delete a local skill by id.',
    '{"type":"object","properties":{"skill_id":{"type":"string"}},"required":["skill_id"]}',
  );

  static const _specMcpList = ToolSpec(
    'mcp_list',
    'List connected MCP servers and their available tools. MCP servers expose '
        'powerful external capabilities (file, web, databases, custom local '
        'services). Call this to discover mcp__* tools before using them.',
    '{"type":"object","properties":{}}',
  );
}