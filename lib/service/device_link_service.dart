// 设备互联服务：UDP 局域网发现 + 配对管理（单例，ChangeNotifier）。
//
// 【分工】
//   · Rust 核心（device_link_ffi）：报文编解码、注册表去重/TTL、配对码
//   · 本文件：UDP socket I/O、广播定时器、设备 ID 持久化、UI 状态
//
// 【为什么 UDP 定向广播而不是 mDNS/NSD】
//   255.255.255.255 在 Android 要 MulticastLock（WifiManager），需要原生权限。
//   本机子网定向广播（192.168.x.255）纯 dart:io RawDatagramSocket 就能发，
//   同 WiFi 下两台手机都能收到，够用且零原生代码。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_link_ffi.dart';

const int kLinkPort = 18899;
const int _kBroadcastIntervalMs = 3000;
const int _kPruneIntervalMs = 4000;

/// 设备互联服务。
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

  bool get running => _running;
  String get status => _status;
  String get deviceId => _deviceId;
  String get deviceName => _deviceName;
  bool get rustReady => deviceLinkRustAvailable;

  /// 当前发现到的设备（Rust 注册表快照）。
  List<DiscoveredDevice> get devices => dlListDevices();

  /// 初始化：读/生成本机设备 ID 和名字。
  Future<void> init() async {
    final sp = await SharedPreferences.getInstance();
    _deviceId = sp.getString(_kId) ?? '';
    if (_deviceId.isEmpty) {
      _deviceId = 'dl-${DateTime.now().microsecondsSinceEpoch}-${_random4()}';
      await sp.setString(_kId, _deviceId);
    }
    _deviceName = sp.getString(_kName) ?? '';
    if (_deviceName.isEmpty) {
      // 默认名用设备型号兜底，用户可在 UI 改。
      _deviceName = 'Cocoon 设备-${_deviceId.substring(3, 7)}';
      await sp.setString(_kName, _deviceName);
    }
  }

  Future<void> rename(String name) async {
    final n = name.trim();
    if (n.isEmpty) return;
    _deviceName = n;
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kName, n);
    notifyListeners();
  }

  String _random4() {
    final ms = DateTime.now().microsecondsSinceEpoch % 10000;
    return ms.toString().padLeft(4, '0');
  }

  /// 启动发现：绑 UDP 端口 + 定时广播 hello + 定时剔除过期设备。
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
        const Duration(milliseconds: _kBroadcastIntervalMs),
        (_) => _broadcastHello(),
      );
      _pruneTimer = Timer.periodic(
        const Duration(milliseconds: _kPruneIntervalMs),
        (_) {
          if (dlPrune(DateTime.now().millisecondsSinceEpoch)) notifyListeners();
        },
      );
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

  /// 启动时异步刷新本机局域网 IP（NetworkInterface.list 是 Future，不能同步调）。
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

  String _localIp() => _localIpCached;

  /// 算子网定向广播地址（192.168.1.7 → 192.168.1.255）。
  InternetAddress _broadcastAddress() {
    final ip = _localIp();
    final parts = ip.split('.');
    if (parts.length == 4) {
      return InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255');
    }
    return InternetAddress('255.255.255.255');
  }

  void _broadcastHello() {
    final sock = _socket;
    if (sock == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final hello = dlBuildHello(
      id: _deviceId,
      name: _deviceName,
      ip: _localIp(),
      port: kLinkPort,
      ts: now,
    );
    if (hello == null) return; // .so 没打进包，发现不可用
    final bytes = utf8.encode(hello);
    try {
      sock.send(bytes, _broadcastAddress(), kLinkPort);
    } catch (_) {}
  }

  void _onDatagram(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final sock = _socket;
    if (sock == null) return;
    final datagram = sock.receive();
    if (datagram == null) return;
    try {
      final json = utf8.decode(datagram.data, allowMalformed: true);
      final now = DateTime.now().millisecondsSinceEpoch;
      if (dlIngestHello(json, _deviceId, now)) {
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 生成与某设备的配对确认码（双方用同一个 salt 得到同一个码）。
  String? pairCodeWith(String peerId, String salt) =>
      dlPairCode(_deviceId, peerId, salt);
}