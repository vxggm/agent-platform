// 设备互联服务：UDP 发现 + 配对持久化 + TCP RPC + 远程执行/文件/会话接力。
//
// 【分工】
//   · Rust 核心（device_link_ffi）：报文编解码、注册表/配对表/文件分块状态机、RPC 帧
//   · device_link_rpc.dart：TCP ServerSocket/Socket + 请求响应对应
//   · 本文件：编排发现、配对、RPC server 生命周期、上层 handler 注册
//
// 【纯端对端】不碰云端服务器、不碰登录 token。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';

import 'device_link_ffi.dart';
import 'device_link_rpc.dart';
import '../agent/tool_registry.dart' show TerminalExecutor;

const int kLinkPort = 18899;
const int _kBroadcastIntervalMs = 3000;
const int _kPruneIntervalMs = 4000;

/// 设备互联服务（单例）。
class DeviceLinkService extends ChangeNotifier {
  DeviceLinkService._();
  static final DeviceLinkService instance = DeviceLinkService._();

  RawDatagramSocket? _socket;
  Timer? _broadcastTimer;
  Timer? _pruneTimer;
  String _deviceId = '';
  String _deviceName = '';
  String _localIpCached = '0.0.0.0';
  bool _running = false;
  String _status = '未启动';

  static const _kId = 'device_link_id_v1';
  static const _kName = 'device_link_name_v1';
  static const _kPaired = 'device_link_paired_v2';

  bool get running => _running;
  String get status => _status;
  String get deviceId => _deviceId;
  String get deviceName => _deviceName;
  bool get rustReady => deviceLinkRustAvailable;

  List<DiscoveredDevice> get devices => dlListDevices();
  List<PairedDevice> get paired => dlPairList();

  /// 初始化：读/生成本机 ID/名字，恢复配对表，启动 RPC server，注册默认 handler。
  Future<void> init() async {
    final sp = await SharedPreferences.getInstance();
    _deviceId = sp.getString(_kId) ?? '';
    if (_deviceId.isEmpty) {
      _deviceId = 'dl-${DateTime.now().microsecondsSinceEpoch}-${_random4()}';
      await sp.setString(_kId, _deviceId);
    }
    _deviceName = sp.getString(_kName) ?? '';
    if (_deviceName.isEmpty) {
      _deviceName = 'Cocoon 设备-${_deviceId.substring(3, 7)}';
      await sp.setString(_kName, _deviceName);
    }
    // 恢复已配对表：从 SharedPreferences → Rust 内存表
    final pairedJson = sp.getString(_kPaired) ?? '[]';
    try {
      for (final e in (jsonDecode(pairedJson) as List).whereType<Map>()) {
        final m = Map<String, dynamic>.from(e);
        dlPairAdd(
          '${m['id'] ?? ''}', '${m['name'] ?? ''}', '${m['ip'] ?? ''}',
          (m['port'] as num?)?.toInt() ?? 18900,
          (m['pairedAt'] as num?)?.toInt() ?? 0,
        );
      }
    } catch (_) {}
    // 默认 RPC handlers（ping / device_info）
    _registerDefaultHandlers();
    // 启动 RPC server（如果没起）
    if (!DeviceRpcServer.instance.isRunning) {
      try { await DeviceRpcServer.instance.start(); } catch (_) {}
    }
  }

  void _registerDefaultHandlers() {
    final srv = DeviceRpcServer.instance;
    srv.register('ping', (params) async => jsonEncode({'pong': true, 'ts': DateTime.now().millisecondsSinceEpoch}));
    srv.register('device_info', (params) async => jsonEncode({
          'id': _deviceId, 'name': _deviceName,
          'platform': Platform.operatingSystem,
        }));
    // 文件分块接收：Rust 状态机去重 + 写盘，收齐返回 ok。
    srv.register('file_chunk', (params) async {
      try {
        final m = jsonDecode(params) as Map<String, dynamic>;
        final tid = '${m['tid'] ?? ''}';
        final index = (m['index'] as num?)?.toInt() ?? -1;
        final total = (m['total'] as num?)?.toInt() ?? 0;
        final name = '${m['name'] ?? 'received.bin'}';
        final data = '${m['data'] ?? ''}';
        if (tid.isEmpty || index < 0 || total <= 0) {
          return jsonEncode({'ok': false, 'error': '参数不完整'});
        }
        // 首块：初始化 Rust 传输状态 + 准备落盘文件
        if (index == 0) {
          dlTransferBegin(tid, total);
          final recvDir = await _receiveDir();
          _fileBuffers[tid] = File('${recvDir.path}/$name');
          await _fileBuffers[tid]!.writeAsBytes(<int>[]); // 清空
        }
        // Rust 状态机去重（重复块直接回 ok，不写盘）
        if (!dlTransferGot(tid, index)) {
          return jsonEncode({'ok': true, 'dup': true});
        }
        final f = _fileBuffers[tid];
        if (f == null) return jsonEncode({'ok': false, 'error': '未初始化的传输'});
        await f.writeAsBytes(base64Decode(data), mode: FileMode.append);
        final done = dlTransferDone(tid);
        return jsonEncode({'ok': true, 'done': done, 'progress': dlTransferProgress(tid)});
      } catch (e) {
        return jsonEncode({'ok': false, 'error': '$e'});
      }
    });
    // 会话接力接收：存成文件，等用户打开。
    srv.register('session_handoff', (params) async {
      try {
        final dir = await _receiveDir();
        final f = File('${dir.path}/handoff-${DateTime.now().millisecondsSinceEpoch}.json');
        await f.writeAsString(params);
        return jsonEncode({'ok': true, 'path': f.path});
      } catch (e) {
        return jsonEncode({'ok': false, 'error': '$e'});
      }
    });
  }

  final Map<String, File> _fileBuffers = {};

  Future<Directory> _receiveDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/device_receive');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 上层注册额外 handler（terminal / session_handoff 等）。
  void registerHandler(String method, Future<String> Function(String params) handler) =>
      DeviceRpcServer.instance.register(method, handler);

  Future<void> rename(String name) async {
    final n = name.trim();
    if (n.isEmpty) return;
    _deviceName = n;
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kName, n);
    notifyListeners();
  }

  String _random4() => (DateTime.now().microsecondsSinceEpoch % 10000).toString().padLeft(4, '0');

  // ---- 配对持久化 ----

  Future<void> addPaired(DiscoveredDevice d) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    dlPairAdd(d.id, d.name, d.ip, kRpcPort, now);
    await _persistPaired();
    notifyListeners();
  }

  Future<void> removePaired(String id) async {
    dlPairRemove(id);
    await _persistPaired();
    notifyListeners();
  }

  bool isPaired(String id) => dlPairHas(id);

  Future<void> _persistPaired() async {
    final sp = await SharedPreferences.getInstance();
    final list = paired.map((p) => {
          'id': p.id, 'name': p.name, 'ip': p.ip, 'port': p.port, 'pairedAt': p.pairedAt,
        }).toList();
    await sp.setString(_kPaired, jsonEncode(list));
  }

  // ---- UDP 发现 ----

  Future<void> start() async {
    if (_running) return;
    try {
      await _refreshLocalIp();
      _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, kLinkPort);
      _socket!.broadcastEnabled = true;
      _socket!.listen(_onDatagram, onError: (e) {
        _status = 'socket 错误: $e';
        notifyListeners();
      });
      _broadcastTimer = Timer.periodic(
        const Duration(milliseconds: _kBroadcastIntervalMs), (_) => _broadcastHello());
      _pruneTimer = Timer.periodic(
        const Duration(milliseconds: _kPruneIntervalMs), (_) {
          if (dlPrune(DateTime.now().millisecondsSinceEpoch)) notifyListeners();
        });
      _running = true;
      _status = rustReady ? '发现中（Rust 核心）' : '发现中（Dart 兜底）';
      _broadcastHello();
      notifyListeners();
    } catch (e) {
      _status = '启动失败: $e';
      _running = false;
      notifyListeners();
    }
  }

  void stop() {
    _broadcastTimer?.cancel();
    _pruneTimer?.cancel();
    _broadcastTimer = null;
    _pruneTimer = null;
    _socket?.close();
    _socket = null;
    _running = false;
    _status = '已停止';
    notifyListeners();
  }

  Future<void> _refreshLocalIp() async {
    try {
      final ifaces = await NetworkInterface.list(
          includeLoopback: false, type: InternetAddressType.IPv4);
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254')) {
            _localIpCached = addr.address;
            return;
          }
        }
      }
    } catch (_) {}
    _localIpCached = '0.0.0.0';
  }

  InternetAddress _broadcastAddress() {
    final parts = _localIpCached.split('.');
    if (parts.length == 4) return InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255');
    return InternetAddress('255.255.255.255');
  }

  void _broadcastHello() {
    final sock = _socket;
    if (sock == null) return;
    final hello = dlBuildHello(
      id: _deviceId, name: _deviceName, ip: _localIpCached,
      port: kLinkPort, ts: DateTime.now().millisecondsSinceEpoch,
    );
    if (hello == null) return;
    try { sock.send(utf8.encode(hello), _broadcastAddress(), kLinkPort); } catch (_) {}
  }

  void _onDatagram(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final datagram = _socket?.receive();
    if (datagram == null) return;
    try {
      if (dlIngestHello(utf8.decode(datagram.data, allowMalformed: true),
          _deviceId, DateTime.now().millisecondsSinceEpoch)) {
        notifyListeners();
      }
    } catch (_) {}
  }

  String? pairCodeWith(String peerId, String salt) => dlPairCode(_deviceId, peerId, salt);

  // ---- 远程调用（连到已配对设备）----

  /// 连接一台已配对设备并发 RPC。
  Future<Map<String, dynamic>> callPeer(PairedDevice peer, String method, String params) async {
    final client = DeviceRpcClient(peer.ip, peer.port > 0 ? peer.port : kRpcPort);
    try {
      await client.connect();
      return await client.call(method, params);
    } finally {
      client.close();
    }
  }

  /// ping 一台已配对设备。
  Future<bool> pingPeer(PairedDevice peer) async {
    try {
      final resp = await callPeer(peer, 'ping', '{}');
      return resp['ok'] == true;
    } catch (_) { return false; }
  }

  TerminalExecutor? _terminal;

  /// 由 main 在 terminal 就绪后调用：把本机终端暴露成 RPC 方法。
  void attachTerminal(TerminalExecutor terminal) {
    _terminal = terminal;
    DeviceRpcServer.instance.register('terminal', (params) async {
      if (_terminal == null) return jsonEncode({'ok': false, 'error': '本机终端未就绪'});
      try {
        final m = jsonDecode(params) as Map<String, dynamic>;
        final cmd = '${m['command'] ?? ''}';
        if (cmd.isEmpty) return jsonEncode({'ok': false, 'error': 'command 为空'});
        // TerminalExecutor.run 返回合并输出字符串（stdout+stderr）。
        final out = await _terminal!.run(cmd, timeoutMs: 60000);
        return jsonEncode({'ok': true, 'stdout': out, 'exitCode': 0});
      } catch (e) {
        return jsonEncode({'ok': false, 'error': '$e'});
      }
    });
  }

  /// 远程执行：在对端跑一条命令。
  Future<Map<String, dynamic>> remoteExec(PairedDevice peer, String command) async {
    final resp = await callPeer(peer, 'terminal', jsonEncode({'command': command}));
    if (resp['ok'] != true) return {'ok': false, 'error': '${resp['result']}'};
    try {
      final r = jsonDecode('${resp['result']}') as Map<String, dynamic>;
      return r;
    } catch (_) {
      return {'ok': false, 'error': '响应解析失败'};
    }
  }

  /// 会话接力：把一段会话 JSON 推给对端（对端 handler 由 main 注册）。
  Future<bool> handoffSession(PairedDevice peer, String sessionJson) async {
    try {
      final resp = await callPeer(peer, 'session_handoff', sessionJson);
      return resp['ok'] == true;
    } catch (_) { return false; }
  }
}