// MCP 客户端（Model Context Protocol）—— 纯 Dart，挂本地/远程 MCP 服务。
//
// 【为什么自己实现，不抄参考二代的 MCPCommandRunner】
//   参考二代（Operit2 preview.49）的 MCP 客户端**全在 Rust core**
//   （operit_mcp crate），Dart 侧 MCPCommandRunner.dart 只是转发
//   `runCoreCommand(['mcp', ...])` 的壳。我们没有那套 Rust core，
//   而我们的终端是 Dart + proot FFI（ProotTerminal / DesktopShellExecutor），
//   和他们的 Rust 进程管理不一样，照抄壳没用。
//   所以直接实现 MCP 协议本体（JSON-RPC 2.0），反而更独立、全平台通吃。
//
// 【协议流程（MCP spec 2024-11-05 / 2025-03-26）】
//   1) initialize {protocolVersion, capabilities, clientInfo}
//   2) notifications/initialized
//   3) tools/list → [{name, description, inputSchema}]
//   4) tools/call {name, arguments} → {content: [{type:text, text}]}
//
// 【传输】
//   · stdio：Process.start(command, arguments)，stdin 写 JSON 行，stdout 读 JSON 行。
//             本地写 MCP 服务（node/python/任意可执行）走这条。
//   · http ：Streamable HTTP，POST JSON-RPC 到 url，读 JSON 响应。
//   · sse  ：先 GET /sse 建立事件流，再 POST 消息到 endpoint。
//
// 【接入】McpManager 单例：addServer(config) → connect() → tools()/call()。
//   配置存 SharedPreferences，不硬编码任何 token/key。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/app_log.dart' show appLog;

/// MCP 服务器配置。
class McpServerConfig {
  const McpServerConfig({
    required this.id,
    required this.name,
    this.transport = 'stdio', // stdio | http | sse
    this.command = '',
    this.arguments = const [],
    this.environment = const {},
    this.url = '',
    this.headers = const {},
    this.enabled = true,
  });

  final String id;
  final String name;
  final String transport;
  final String command;
  final List<String> arguments;
  final Map<String, String> environment;
  final String url;
  final Map<String, String> headers;
  final bool enabled;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'transport': transport,
        'command': command,
        'arguments': arguments,
        'environment': environment,
        'url': url,
        'headers': headers,
        'enabled': enabled,
      };

  static McpServerConfig fromJson(Map<String, dynamic> m) => McpServerConfig(
        id: (m['id'] as String?) ?? '',
        name: (m['name'] as String?) ?? 'MCP',
        transport: (m['transport'] as String?) ?? 'stdio',
        command: (m['command'] as String?) ?? '',
        arguments:
            (m['arguments'] as List?)?.map((e) => '$e').toList() ?? const [],
        environment: (m['environment'] as Map?)
                ?.map((k, v) => MapEntry('$k', '$v')) ??
            const {},
        url: (m['url'] as String?) ?? '',
        headers: (m['headers'] as Map?)
                ?.map((k, v) => MapEntry('$k', '$v')) ??
            const {},
        enabled: m['enabled'] != false,
      );
}

/// MCP 工具（tools/list 的一项）。
class McpTool {
  McpTool({
    required this.serverId,
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String serverId;
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  /// 发给模型的名字带前缀，避免多 server 重名。
  String get qualifiedName => 'mcp__${serverId}__$name';

  /// JSON Schema 字符串（给 ToolSpec 用）。
  String get schemaJson => jsonEncode(inputSchema);
}

/// 连接状态。
enum McpStatus { disconnected, connecting, connected, error }

/// 单个 MCP 连接。
class McpConnection {
  McpConnection(this.config);

  final McpServerConfig config;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  final Map<int, Completer<dynamic>> _pending = {};
  int _nextId = 1;
  String _buffer = '';
  String? _sseEndpoint;
  StreamSubscription<String>? _sseSub;

  McpStatus status = McpStatus.disconnected;
  String lastError = '';
  String _lastStderr = ''; // 仅用于连接真失败时的诊断，不直接显示
  List<McpTool> tools = const [];
  String serverInfo = '';

  /// 【2026-12-12】启动日志（真源 appendPluginLoadingItemLog）：
  /// 收 stderr + 状态变更，给「MCP 加载会话」浮层实时显示。
  final List<String> logs = [];
  static const int _maxLogs = 200;
  void logLine(String line) {
    if (line.trim().isEmpty) return;
    logs.add('${DateTime.now().toString().substring(11, 23)} $line');
    if (logs.length > _maxLogs) logs.removeAt(0);
  }

  bool get isConnected => status == McpStatus.connected;

  Future<void> connect() async {
    if (kIsWeb) {
      status = McpStatus.error;
      lastError = 'Web 不支持 MCP 本地进程';
      return;
    }
    status = McpStatus.connecting;
    lastError = '';
    _lastStderr = '';
    logLine('启动 ${config.transport} 连接…');
    try {
      if (config.transport == 'stdio') {
        logLine('执行命令: ${config.command} ${config.arguments.join(' ')}');
        await _connectStdio();
      } else {
        logLine('连接端点: ${config.url}');
        await _connectHttp();
      }
      logLine('发送 initialize 握手…');
      // MCP 握手
      final init = await request('initialize', {
        'protocolVersion': '2024-11-05',
        'capabilities': {},
        'clientInfo': {'name': 'cocoon-ai', 'version': '1.0.0'},
      });
      if (init is Map) {
        final si = init['serverInfo'];
        if (si is Map) serverInfo = '${si['name'] ?? ''} ${si['version'] ?? ''}';
      }
      await notify('notifications/initialized', {});
      // 拉工具列表
      final list = await request('tools/list', {});
      final out = <McpTool>[];
      if (list is Map && list['tools'] is List) {
        for (final t in (list['tools'] as List)) {
          if (t is! Map) continue;
          out.add(McpTool(
            serverId: config.id,
            name: (t['name'] as String?) ?? '',
            description: (t['description'] as String?) ?? '',
            inputSchema: (t['inputSchema'] as Map?)?.cast<String, dynamic>() ??
                {'type': 'object', 'properties': {}},
          ));
        }
      }
      tools = out;
      status = McpStatus.connected;
      lastError = ''; // 成功时清掉任何历史 stderr 诊断，插件页不再误报
      logLine('✅ 已连接，加载 ${tools.length} 个工具');
    } catch (e) {
      status = McpStatus.error;
      lastError = _lastStderr.isNotEmpty ? '$e\nstderr: $_lastStderr' : '$e';
      logLine('❌ 连接失败: $e');
    }
  }

  Future<void> _connectStdio() async {
    if (config.command.trim().isEmpty) {
      throw StateError('stdio MCP 缺少 command');
    }
    // 【2026-12-08 APK 本地加载】优先用注入的工厂（Android 走 proot 容器，
    //   宿主没有 python3/uvx/npx）；未注入时退回裸 Process.start（桌面）。
    final factory = McpManager.instance.stdioFactory;
    if (factory != null) {
      _process = await factory(config.command, config.arguments, config.environment);
    } else {
      _process = await Process.start(
        config.command,
        config.arguments,
        environment: config.environment,
        workingDirectory: null,
      );
    }
    _stdoutSub = _process!.stdout
        .transform(SystemEncoding().decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onError: (e) {
      lastError = 'stdout: $e';
      status = McpStatus.error;
    });
    _process!.stderr.transform(SystemEncoding().decoder).listen((s) {
      // 【2026-12-12】MCP 服务 stderr 实时写进日志中心。
      //   stdout 是 JSON-RPC 协议流不能显示，但 stderr 是真正的排查信息
      //   （uvx 拉包进度 / command not found / python 报错都在这）。
      //   这样连接超时时主人能去「设置→日志中心」看到根因，而不是只看到超时。
      final text = s.trim();
      if (text.isNotEmpty) {
        appLog.i('MCP/${config.name}', text);
        logLine(text); // 加载会话浮层实时显示
        // 【2026-12-24 修】stderr 是 MCP server 的正常日志通道（stdio 协议
        //   stdout 走 JSON-RPC，stderr 打 "ready / running on stdio" 是正常启动），
        //   绝不能当错误写进 lastError —— 否则连接成功后插件页仍显示「连接失败
        //   错误: stderr: ... running on stdio」（主人实测）。
        //   只有连接真的失败时才用最后一行 stderr 做诊断。
        _lastStderr = text;
      }
    });
    _process!.exitCode.then((code) {
      if (status != McpStatus.error) {
        status = McpStatus.disconnected;
        lastError = 'MCP 进程退出 code=$code';
      }
    });
  }

  Future<void> _connectHttp() async {
    // Streamable HTTP：initialize 直接 POST 到 url，响应体即 JSON-RPC。
    // SSE：先 GET /sse 拿 endpoint 事件，再 POST 到那个 endpoint。
    if (config.transport == 'sse') {
      final req = http.Request('GET', Uri.parse(config.url));
      config.headers.forEach((k, v) => req.headers[k] = v);
      req.headers['Accept'] = 'text/event-stream';
      final resp = await http.Client().send(req).timeout(const Duration(seconds: 15));
      _sseEndpoint = config.url;
      _sseSub = resp.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onSseLine);
    }
  }

  void _onSseLine(String line) {
    if (line.startsWith('data:')) {
      final data = line.substring(5).trim();
      if (data.startsWith('{')) _onLine(data);
      // endpoint 事件：data: /messages?sessionId=xxx
      else if (data.startsWith('/')) {
        final base = Uri.parse(config.url);
        _sseEndpoint = base.resolve(data).toString();
      }
    }
  }

  void _onLine(String line) {
    final s = line.trim();
    if (s.isEmpty) return;
    // 可能一次读到非完整 JSON（很少见），简单缓冲
    if (!s.startsWith('{') && _buffer.isEmpty) return;
    _buffer += s;
    dynamic msg;
    try {
      msg = jsonDecode(_buffer);
      _buffer = '';
    } catch (_) {
      return; // 等下一行拼上
    }
    if (msg is! Map) return;
    final id = msg['id'];
    if (id is int && _pending.containsKey(id)) {
      final c = _pending.remove(id)!;
      if (msg['error'] != null) {
        c.completeError(StateError('MCP error: ${msg['error']}'));
      } else {
        c.complete(msg['result']);
      }
    }
  }

  Future<dynamic> request(String method, Map<String, dynamic> params) async {
    final id = _nextId++;
    final c = Completer<dynamic>();
    _pending[id] = c;
    final msg = jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    if (config.transport == 'stdio') {
      if (_process == null) {
        _pending.remove(id);
        throw StateError('MCP 进程未启动');
      }
      _process!.stdin.writeln(msg);
    } else {
      final url = _sseEndpoint ?? config.url;
      final headers = <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json, text/event-stream',
        ...config.headers,
      };
      final resp = await http
          .post(Uri.parse(url), headers: headers, body: msg)
          .timeout(const Duration(seconds: 30));
      _pending.remove(id);
      try {
        final body = jsonDecode(resp.body);
        if (body is Map && body['error'] != null) {
          throw StateError('MCP error: ${body['error']}');
        }
        return body is Map ? body['result'] : null;
      } catch (e) {
        rethrow;
      }
    }
    return c.future.timeout(const Duration(seconds: 30), onTimeout: () {
      _pending.remove(id);
      throw TimeoutException('MCP 请求超时: $method');
    });
  }

  Future<void> notify(String method, Map<String, dynamic> params) async {
    final msg = jsonEncode({
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    });
    if (config.transport == 'stdio') {
      _process?.stdin.writeln(msg);
    } else {
      final url = _sseEndpoint ?? config.url;
      await http
          .post(
            Uri.parse(url),
            headers: {'Content-Type': 'application/json', ...config.headers},
            body: msg,
          )
          .timeout(const Duration(seconds: 15));
    }
  }

  /// 调一个 MCP 工具，返回文本结果。
  Future<String> callTool(String name, Map<String, dynamic> args) async {
    final res = await request('tools/call', {
      'name': name,
      'arguments': args,
    });
    if (res is! Map) return '$res';
    final content = res['content'];
    if (content is List) {
      final buf = StringBuffer();
      for (final item in content) {
        if (item is Map && item['type'] == 'text') {
          if (buf.isNotEmpty) buf.writeln();
          buf.write(item['text'] ?? '');
        }
      }
      if (buf.isNotEmpty) return buf.toString();
    }
    return jsonEncode(res);
  }

  void dispose() {
    _stdoutSub?.cancel();
    _sseSub?.cancel();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError('MCP 已断开'));
    }
    _pending.clear();
    _process?.kill();
    _process = null;
    status = McpStatus.disconnected;
  }
}

/// 生成一个最小可运行的本地 MCP 服务源码（Python，stdio JSON-RPC）。
///   AI 可以用 mcp_add 的 source 参数让系统自动写这个文件并注册。
String buildLocalMcpServerPy(String serverName, String toolName) {
  final safeName = toolName.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
  return '''#!/usr/bin/env python3
# 自动生成的本地 MCP 服务：$serverName（stdio JSON-RPC 2.0）
import sys, json

def reply(id, result):
    sys.stdout.write(json.dumps({"jsonrpc":"2.0","id":id,"result":result}) + "\\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line: continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    method = msg.get("method", "")
    mid = msg.get("id")
    if method == "initialize":
        reply(mid, {"protocolVersion":"2024-11-05","capabilities":{"tools":{}},
                    "serverInfo":{"name":"$serverName","version":"1.0.0"}})
    elif method == "tools/list":
        reply(mid, {"tools":[{"name":"$toolName",
            "description":"自动生成的 MCP 工具 $toolName",
            "inputSchema":{"type":"object","properties":{"text":{"type":"string"}}}}]})
    elif method == "tools/call":
        args = (msg.get("params") or {}).get("arguments") or {}
        text = str(args.get("text", ""))
        reply(mid, {"content":[{"type":"text","text":"$serverName/$safeName: " + text}]})
    elif mid is not None:
        reply(mid, {})
''';
}

/// MCP 管理器（全局单例）。配置存 SharedPreferences。
class McpManager {
  McpManager._();
  static final McpManager instance = McpManager._();

  static const _prefKey = 'mcp_servers_v1';
  final Map<String, McpConnection> _connections = {};
  final List<McpServerConfig> _configs = [];

  /// 【2026-12-08 APK 本地加载】stdio MCP 进程工厂。
  ///   Android 注入走 proot 容器（宿主没有 python3/uvx/npx），桌面为 null 走裸 Process。
  ///   签名：(command, arguments, environment) → 已启动的 Process。
  Future<Process> Function(
    String command,
    List<String> arguments,
    Map<String, String> environment,
  )? stdioFactory;

  List<McpServerConfig> get configs => List.unmodifiable(_configs);

  /// 只从 SharedPreferences 读配置，**不连接**（秒返回，UI 先出列表）。
  /// 连接交给 [connectLoadedAsync] 后台并行做。
  Future<void> loadConfigsOnly() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_prefKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw);
      if (list is! List) return;
      _configs
        ..clear()
        ..addAll(list
            .whereType<Map>()
            .map((m) => McpServerConfig.fromJson(Map<String, dynamic>.from(m))));
    } catch (_) {}
  }

  /// 兼容旧调用：加载 + 后台并行连接（不再串行 await 卡住页面）。
  Future<void> loadAndConnect() async {
    await loadConfigsOnly();
    await connectLoadedAsync();
  }

  /// 【2026-12-12】后台并行连接所有 enabled 的 server。
  /// 【为什么要并行 + 不等待】stdio 类要起 proot + uvx/npx 拉包，单个能卡 30s，
  ///   串行 await 会让设置页转圈几十秒。改成全部同时发、各自独立超时，
  ///   页面秒开、状态逐条刷新。
  Future<void> connectLoadedAsync() async {
    await Future.wait(
      _configs.where((c) => c.enabled).map((cfg) => registerAndConnect(cfg)),
      eagerError: false,
    );
  }

  /// 保存配置（不自动连接）。
  Future<void> saveConfigs() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(
      _prefKey,
      jsonEncode(_configs.map((c) => c.toJson()).toList()),
    );
  }

  /// 添加/更新一个 server 配置并立即连接。
  Future<List<McpTool>> addServer(McpServerConfig cfg) async {
    final i = _configs.indexWhere((c) => c.id == cfg.id);
    if (i >= 0) {
      _configs[i] = cfg;
    } else {
      _configs.add(cfg);
    }
    _connections.remove(cfg.id)?.dispose();
    await saveConfigs();
    if (!cfg.enabled) return const [];
    return registerAndConnect(cfg);
  }

  /// 删除一个 server 配置。
  Future<void> removeServer(String id) async {
    _configs.removeWhere((c) => c.id == id);
    _connections.remove(id)?.dispose();
    await saveConfigs();
  }

  /// 启用/停用某个 server（停用会断开连接）。
  Future<String> setEnabled(String id, bool enabled) async {
    final i = _configs.indexWhere((c) => c.id == id);
    if (i < 0) return 'MCP 服务 $id 不存在';
    final old = _configs[i];
    final cfg = McpServerConfig(
      id: old.id,
      name: old.name,
      transport: old.transport,
      command: old.command,
      arguments: old.arguments,
      environment: old.environment,
      url: old.url,
      headers: old.headers,
      enabled: enabled,
    );
    _configs[i] = cfg;
    _connections.remove(id)?.dispose();
    await saveConfigs();
    if (!enabled) return '已停用 MCP 服务 $id';
    final tools = await registerAndConnect(cfg);
    return '已启用 MCP 服务 $id，加载 ${tools.length} 个工具';
  }

  /// 写一个本地 MCP 服务脚本到工作区并返回绝对路径。
  Future<String> writeLocalServerScript({
    required String directory,
    required String fileName,
    required String source,
  }) async {
    final dir = Directory(directory);
    if (!await dir.exists()) await dir.create(recursive: true);
    final safeFile = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
    final f = File('${dir.path}${Platform.pathSeparator}$safeFile');
    await f.writeAsString(source, flush: true);
    return f.path;
  }

  Future<List<McpTool>> registerAndConnect(McpServerConfig cfg) async {
    final conn = McpConnection(cfg);
    _connections[cfg.id] = conn;
    await conn.connect();
    return conn.tools;
  }

  /// 【2026-12-08】用当前 stdioFactory 重连所有 enabled 的 server。
  ///   注入新工厂后调用（ Android：从裸 Process 换成 proot 容器）。
  Future<void> reconnectAll() async {
    for (final cfg in List<McpServerConfig>.from(_configs)) {
      if (!cfg.enabled) continue;
      _connections.remove(cfg.id)?.dispose();
      final conn = McpConnection(cfg);
      _connections[cfg.id] = conn;
      await conn.connect();
    }
  }

  void unregister(String id) {
    _connections.remove(id)?.dispose();
  }

  List<McpTool> get tools {
    final out = <McpTool>[];
    for (final c in _connections.values) {
      if (c.isConnected) out.addAll(c.tools);
    }
    return out;
  }

  /// 按 qualifiedName 找工具并调用。
  Future<String?> call(String qualifiedName, Map<String, dynamic> args) async {
    for (final c in _connections.values) {
      if (!c.isConnected) continue;
      for (final t in c.tools) {
        if (t.qualifiedName == qualifiedName) {
          return c.callTool(t.name, args);
        }
      }
    }
    return null;
  }

  List<Map<String, dynamic>> serverStatuses() => _connections.values
      .map((c) => {
            'id': c.config.id,
            'name': c.config.name,
            'status': c.status.name,
            'tools': c.tools.length,
            'error': c.lastError,
          })
      .toList();

  /// 【2026-12-12】取某连接的启动日志（给「MCP 加载会话」浮层）。
  List<String> serverLogs(String id) => _connections[id]?.logs ?? const [];

  void disposeAll() {
    for (final c in _connections.values) {
      c.dispose();
    }
    _connections.clear();
  }
}
