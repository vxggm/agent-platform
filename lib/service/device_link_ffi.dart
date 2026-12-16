// device_link Rust 核心的 Dart FFI 薄封装。
//
// 【分工】Rust 做协议/状态机/配对码/RPC 报文/文件分块，这里只做：
//   · 加载 libdevice_link.so（Android）
//   · C 字符串 ↔ Dart String 转换
//
// .so 由 CI 的 rust_device_link job 编 3 ABI 入 APK（见 workflow）。
library;

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pffi;

typedef _CStr = ffi.Pointer<ffi.Int8>;

class _DlBindings {
  _DlBindings._(this._lib)
      : buildHello = _lib.lookupFunction<
            _CStr Function(_CStr, _CStr, _CStr, ffi.Int32, ffi.Int64),
            _CStr Function(_CStr, _CStr, _CStr, int, int)>('dl_build_hello'),
        ingestHello = _lib.lookupFunction<
            ffi.Int32 Function(_CStr, _CStr, ffi.Int64),
            int Function(_CStr, _CStr, int)>('dl_ingest_hello'),
        prune = _lib.lookupFunction<ffi.Int32 Function(ffi.Int64), int Function(int)>('dl_prune'),
        listDevices = _lib.lookupFunction<_CStr Function(), _CStr Function()>('dl_list_devices'),
        pairCode = _lib.lookupFunction<
            _CStr Function(_CStr, _CStr, _CStr),
            _CStr Function(_CStr, _CStr, _CStr)>('dl_pair_code'),
        pairAdd = _lib.lookupFunction<
            ffi.Int32 Function(_CStr, _CStr, _CStr, ffi.Int32, ffi.Int64),
            int Function(_CStr, _CStr, _CStr, int, int)>('dl_pair_add'),
        pairRemove = _lib.lookupFunction<ffi.Int32 Function(_CStr), int Function(_CStr)>('dl_pair_remove'),
        pairHas = _lib.lookupFunction<ffi.Int32 Function(_CStr), int Function(_CStr)>('dl_pair_has'),
        pairList = _lib.lookupFunction<_CStr Function(), _CStr Function()>('dl_pair_list'),
        rpcRequest = _lib.lookupFunction<
            _CStr Function(_CStr, _CStr, _CStr),
            _CStr Function(_CStr, _CStr, _CStr)>('dl_rpc_request'),
        rpcResponse = _lib.lookupFunction<
            _CStr Function(_CStr, ffi.Int32, _CStr),
            _CStr Function(_CStr, int, _CStr)>('dl_rpc_response'),
        rpcId = _lib.lookupFunction<_CStr Function(_CStr), _CStr Function(_CStr)>('dl_rpc_id'),
        transferBegin = _lib.lookupFunction<ffi.Int32 Function(_CStr, ffi.Int32), int Function(_CStr, int)>('dl_transfer_begin'),
        transferGot = _lib.lookupFunction<ffi.Int32 Function(_CStr, ffi.Int32), int Function(_CStr, int)>('dl_transfer_got'),
        transferDone = _lib.lookupFunction<ffi.Int32 Function(_CStr), int Function(_CStr)>('dl_transfer_done'),
        transferProgress = _lib.lookupFunction<_CStr Function(_CStr), _CStr Function(_CStr)>('dl_transfer_progress'),
        framePush = _lib.lookupFunction<
            ffi.Int32 Function(_CStr, ffi.Pointer<ffi.Uint8>, ffi.Int32),
            int Function(_CStr, ffi.Pointer<ffi.Uint8>, int)>('dl_frame_push'),
        frameTake = _lib.lookupFunction<_CStr Function(_CStr), _CStr Function(_CStr)>('dl_frame_take'),
        frameClose = _lib.lookupFunction<ffi.Void Function(_CStr), void Function(_CStr)>('dl_frame_close'),
        frameWrap = _lib.lookupFunction<
            ffi.Int32 Function(_CStr, ffi.Pointer<ffi.Uint8>, ffi.Int32),
            int Function(_CStr, ffi.Pointer<ffi.Uint8>, int)>('dl_frame_wrap'),
        free = _lib.lookupFunction<ffi.Void Function(_CStr), void Function(_CStr)>('dl_free'),
        version = _lib.lookupFunction<ffi.Int32 Function(), int Function()>('dl_version');

  final ffi.DynamicLibrary _lib;
  final _CStr Function(_CStr, _CStr, _CStr, int, int) buildHello;
  final int Function(_CStr, _CStr, int) ingestHello;
  final int Function(int) prune;
  final _CStr Function() listDevices;
  final _CStr Function(_CStr, _CStr, _CStr) pairCode;
  final int Function(_CStr, _CStr, _CStr, int, int) pairAdd;
  final int Function(_CStr) pairRemove;
  final int Function(_CStr) pairHas;
  final _CStr Function() pairList;
  final _CStr Function(_CStr, _CStr, _CStr) rpcRequest;
  final _CStr Function(_CStr, int, _CStr) rpcResponse;
  final _CStr Function(_CStr) rpcId;
  final int Function(_CStr, int) transferBegin;
  final int Function(_CStr, int) transferGot;
  final int Function(_CStr) transferDone;
  final _CStr Function(_CStr) transferProgress;
  final int Function(_CStr, ffi.Pointer<ffi.Uint8>, int) framePush;
  final _CStr Function(_CStr) frameTake;
  final void Function(_CStr) frameClose;
  final int Function(_CStr, ffi.Pointer<ffi.Uint8>, int) frameWrap;
  final void Function(_CStr) free;
  final int Function() version;

  static _DlBindings? _instance;
  static _DlBindings? tryLoad() {
    if (_instance != null) return _instance;
    if (!Platform.isAndroid) return null;
    try {
      _instance = _DlBindings._(ffi.DynamicLibrary.open('libdevice_link.so'));
      return _instance;
    } catch (_) {
      return null;
    }
  }
}

/// 一条设备。
class DiscoveredDevice {
  const DiscoveredDevice({
    required this.id, required this.name, required this.ip,
    required this.port, required this.lastSeen,
  });
  final String id;
  final String name;
  final String ip;
  final int port;
  final int lastSeen;

  factory DiscoveredDevice.fromJson(Map<String, dynamic> m) => DiscoveredDevice(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        ip: '${m['ip'] ?? ''}',
        port: (m['port'] as num?)?.toInt() ?? 18899,
        lastSeen: (m['ts'] as num?)?.toInt() ?? 0,
      );
  Map<String, dynamic> toJson() => {
        'v': 1, 'id': id, 'name': name, 'ip': ip, 'port': port, 'ts': lastSeen,
      };
}

/// 一条已配对设备。
class PairedDevice {
  const PairedDevice({
    required this.id, required this.name, required this.ip,
    required this.port, required this.pairedAt,
  });
  final String id;
  final String name;
  final String ip;
  final int port;
  final int pairedAt;

  factory PairedDevice.fromJson(Map<String, dynamic> m) => PairedDevice(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        ip: '${m['ip'] ?? ''}',
        port: (m['port'] as num?)?.toInt() ?? 18900,
        pairedAt: (m['pairedAt'] as num?)?.toInt() ?? 0,
      );
}

bool get deviceLinkRustAvailable => _DlBindings.tryLoad() != null;

/// 通用：调一个返回 C 字符串的函数并释放。
String? _callString(_CStr Function() fn) {
  final b = _DlBindings.tryLoad();
  if (b == null) return null;
  final r = fn();
  if (r == ffi.nullptr) return null;
  try {
    return r.cast<pffi.Utf8>().toDartString();
  } finally {
    b.free(r);
  }
}

/// 通用：把若干字符串转成 C 字符串调用，用完释放。
T _withStrings<T>(List<String> args, T Function(List<_CStr>) body) {
  final ptrs = <_CStr>[];
  try {
    for (final s in args) {
      ptrs.add(s.toNativeUtf8().cast<ffi.Int8>());
    }
    return body(ptrs);
  } finally {
    for (final p in ptrs) {
      pffi.malloc.free(p);
    }
  }
}

String? dlBuildHello({required String id, required String name, required String ip, required int port, required int ts}) {
  final b = _DlBindings.tryLoad();
  if (b == null) return null;
  return _withStrings([id, name, ip], (p) {
    final r = b.buildHello(p[0], p[1], p[2], port, ts);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { b.free(r); }
  });
}

bool dlIngestHello(String json, String localId, int nowMs) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([json, localId], (p) => b.ingestHello(p[0], p[1], nowMs) == 1);
}

bool dlPrune(int nowMs) {
  final b = _DlBindings.tryLoad();
  return b?.prune(nowMs) == 1;
}

List<DiscoveredDevice> dlListDevices() {
  final json = _callString(() => _DlBindings.tryLoad()!.listDevices());
  if (json == null) return const [];
  try {
    return (jsonDecode(json) as List)
        .whereType<Map>()
        .map((e) => DiscoveredDevice.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  } catch (_) { return const []; }
}

String? dlPairCode(String a, String b, String salt) {
  final binds = _DlBindings.tryLoad();
  if (binds == null) return null;
  return _withStrings([a, b, salt], (p) {
    final r = binds.pairCode(p[0], p[1], p[2]);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { binds.free(r); }
  });
}

// ---- 配对表 ----

bool dlPairAdd(String id, String name, String ip, int port, int pairedAt) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([id, name, ip], (p) => b.pairAdd(p[0], p[1], p[2], port, pairedAt) == 1);
}

bool dlPairRemove(String id) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([id], (p) => b.pairRemove(p[0]) == 1);
}

bool dlPairHas(String id) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([id], (p) => b.pairHas(p[0]) == 1);
}

List<PairedDevice> dlPairList() {
  final json = _callString(() => _DlBindings.tryLoad()!.pairList());
  if (json == null) return const [];
  try {
    return (jsonDecode(json) as List)
        .whereType<Map>()
        .map((e) => PairedDevice.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  } catch (_) { return const []; }
}

// ---- RPC 报文 ----

String? dlRpcRequest(String id, String method, String params) {
  final b = _DlBindings.tryLoad();
  if (b == null) return null;
  return _withStrings([id, method, params], (p) {
    final r = b.rpcRequest(p[0], p[1], p[2]);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { b.free(r); }
  });
}

String? dlRpcResponse(String id, bool ok, String result) {
  final b = _DlBindings.tryLoad();
  if (b == null) return null;
  return _withStrings([id, result], (p) {
    final r = b.rpcResponse(p[0], ok ? 1 : 0, p[1]);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { b.free(r); }
  });
}

String? dlRpcId(String json) {
  final b = _DlBindings.tryLoad();
  if (b == null) return null;
  return _withStrings([json], (p) {
    final r = b.rpcId(p[0]);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { b.free(r); }
  });
}

// ---- 文件分块 ----

bool dlTransferBegin(String tid, int total) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([tid], (p) => b.transferBegin(p[0], total) == 1);
}

bool dlTransferGot(String tid, int chunk) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([tid], (p) => b.transferGot(p[0], chunk) == 1);
}

bool dlTransferDone(String tid) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return _withStrings([tid], (p) => b.transferDone(p[0]) == 1);
}

Map<String, int> dlTransferProgress(String tid) {
  final b = _DlBindings.tryLoad();
  if (b == null) return {'got': 0, 'total': 0};
  final json = _withStrings([tid], (p) {
    final r = b.transferProgress(p[0]);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { b.free(r); }
  });
  if (json == null) return {'got': 0, 'total': 0};
  try {
    final m = jsonDecode(json) as Map<String, dynamic>;
    return {'got': m['got'] ?? 0, 'total': m['total'] ?? 0};
  } catch (_) { return {'got': 0, 'total': 0}; }
}

// ---- TCP 帧（Rust 拆/封，Dart 兜底）----

/// 喂入某连接的字节，返回当前可取的完整帧数。
int dlFramePush(String key, List<int> bytes) {
  final b = _DlBindings.tryLoad();
  if (b == null || bytes.isEmpty) return _dartFramePush(key, bytes);
  return _withStrings([key], (kp) {
    final ptr = pffi.malloc<ffi.Uint8>(bytes.length);
    try {
      for (var i = 0; i < bytes.length; i++) ptr[i] = bytes[i];
      return b.framePush(kp[0], ptr, bytes.length);
    } finally {
      pffi.malloc.free(ptr);
    }
  });
}

/// 取某连接的一条完整帧 JSON（null=没有）。
String? dlFrameTake(String key) {
  final b = _DlBindings.tryLoad();
  if (b == null) return _dartFrameTake(key);
  return _withStrings([key], (kp) {
    final r = b.frameTake(kp[0]);
    if (r == ffi.nullptr) return null;
    try { return r.cast<pffi.Utf8>().toDartString(); } finally { b.free(r); }
  });
}

/// 连接关闭时清理解码器状态。
void dlFrameClose(String key) {
  final b = _DlBindings.tryLoad();
  if (b == null) { _dartBuf.remove(key); _dartFrames.remove(key); return; }
  _withStrings([key], (kp) { b.frameClose(kp[0]); return 0; });
}

/// 封帧：payload → [4字节大端长度 + payload] 字节。
Uint8List dlFrameWrap(String payload) {
  final b = _DlBindings.tryLoad();
  if (b == null) return _dartFrameWrap(payload);
  return _withStrings([payload], (p) {
    final payloadBytes = utf8.encode(payload);
    final out = pffi.malloc<ffi.Uint8>(4 + payloadBytes.length);
    try {
      final n = b.frameWrap(p[0], out, 4 + payloadBytes.length);
      if (n <= 0) return Uint8List(0);
      return Uint8List.fromList(out.asTypedList(n));
    } finally {
      pffi.malloc.free(out);
    }
  });
}

// Dart 兜底（Rust .so 未打进包时，开发期仍能跑）——按 key 隔离，避免连接串台
final Map<String, List<int>> _dartBuf = {};
final Map<String, List<String>> _dartFrames = {};

int _dartFramePush(String key, List<int> bytes) {
  final buf = _dartBuf.putIfAbsent(key, () => <int>[]);
  final frames = _dartFrames.putIfAbsent(key, () => <String>[]);
  buf.addAll(bytes);
  while (buf.length >= 4) {
    final len = (buf[0] << 24) | (buf[1] << 16) | (buf[2] << 8) | buf[3];
    if (len > 8 * 1024 * 1024) { buf.clear(); break; }
    if (buf.length < 4 + len) break;
    frames.add(utf8.decode(buf.sublist(4, 4 + len), allowMalformed: true));
    buf.removeRange(0, 4 + len);
  }
  return frames.length;
}

String? _dartFrameTake(String key) {
  final frames = _dartFrames[key];
  return (frames == null || frames.isEmpty) ? null : frames.removeAt(0);
}

Uint8List _dartFrameWrap(String payload) {
  final bytes = utf8.encode(payload);
  final out = BytesBuilder(copy: false)
    ..add([(bytes.length >> 24) & 0xFF, (bytes.length >> 16) & 0xFF,
           (bytes.length >> 8) & 0xFF, bytes.length & 0xFF])
    ..add(bytes);
  return out.takeBytes();
}