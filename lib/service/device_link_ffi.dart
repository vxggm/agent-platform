// device_link Rust 核心的 Dart FFI 薄封装。
//
// 【分工】Rust 做协议/状态机/配对码，这里只做：
//   · 加载 libdevice_link.so（Android）
//   · C 字符串 ↔ Dart String 转换
//   · 非 Android 平台返回 null，由上层用 Dart 兜底实现（桌面/测试）
//
// .so 由 CI 的 rust_device_link job 编 3 ABI 入 APK（见 workflow）。
library;

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' as pffi;

class _DlBindings {
  _DlBindings._(this._lib)
      : buildHello = _lib.lookupFunction<
            ffi.Pointer<ffi.Int8> Function(
                ffi.Pointer<ffi.Int8>,
                ffi.Pointer<ffi.Int8>,
                ffi.Pointer<ffi.Int8>,
                ffi.Int32,
                ffi.Int64)>,
            ffi.Pointer<ffi.Int8> Function(
                ffi.Pointer<ffi.Int8>,
                ffi.Pointer<ffi.Int8>,
                ffi.Pointer<ffi.Int8>,
                int,
                int)>('dl_build_hello'),
        ingestHello = _lib.lookupFunction<
            ffi.Int32 Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, ffi.Int64),
            int Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, int)>('dl_ingest_hello'),
        prune = _lib.lookupFunction<
            ffi.Int32 Function(ffi.Int64),
            int Function(int)>('dl_prune'),
        listDevices = _lib.lookupFunction<
            ffi.Pointer<ffi.Int8> Function(),
            ffi.Pointer<ffi.Int8> Function()>('dl_list_devices'),
        pairCode = _lib.lookupFunction<
            ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>),
            ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>)>('dl_pair_code'),
        free = _lib.lookupFunction<
            ffi.Void Function(ffi.Pointer<ffi.Int8>),
            void Function(ffi.Pointer<ffi.Int8>)>('dl_free'),
        version = _lib.lookupFunction<ffi.Int32 Function(), int Function()>('dl_version');

  final ffi.DynamicLibrary _lib;
  final ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, int, int) buildHello;
  final int Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, int) ingestHello;
  final int Function(int) prune;
  final ffi.Pointer<ffi.Int8> Function() listDevices;
  final ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>, ffi.Pointer<ffi.Int8>) pairCode;
  final void Function(ffi.Pointer<ffi.Int8>) free;
  final int Function() version;

  static _DlBindings? _instance;
  static _DlBindings? tryLoad() {
    if (_instance != null) return _instance;
    if (!Platform.isAndroid) return null;
    try {
      final lib = ffi.DynamicLibrary.open('libdevice_link.so');
      _instance = _DlBindings._(lib);
      return _instance;
    } catch (_) {
      return null; // .so 还没打进包（开发期）→ 上层走 Dart 兜底
    }
  }
}

/// 一条设备（与 Rust 报文 fields 对齐）。
class DiscoveredDevice {
  const DiscoveredDevice({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.lastSeen,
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

/// Rust 核心是否可用（Android 且 .so 已打进包）。
bool get deviceLinkRustAvailable => _DlBindings.tryLoad() != null;

/// 造一条发现广播报文（JSON）。Rust 不可用返回 null，上层用 Dart 兜底。
String? dlBuildHello({
  required String id,
  required String name,
  required String ip,
  required int port,
  required int ts,
}) {
  final b = _DlBindings.tryLoad();
  if (b == null) return null;
  final pId = id.toNativeUtf8();
  final pName = name.toNativeUtf8();
  final pIp = ip.toNativeUtf8();
  try {
    final r = b.buildHello(pId.cast(), pName.cast(), pIp.cast(), port, ts);
    if (r == ffi.nullptr) return null;
    try {
      return r.cast<pffi.Utf8>().toDartString();
    } finally {
      b.free(r);
    }
  } finally {
    pffi.malloc.free(pId);
    pffi.malloc.free(pName);
    pffi.malloc.free(pIp);
  }
}

/// 喂入一条收到的广播。返回 true=设备列表有变化。
bool dlIngestHello(String json, String localId, int nowMs) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  final pJson = json.toNativeUtf8();
  final pId = localId.toNativeUtf8();
  try {
    return b.ingestHello(pJson.cast(), pId.cast(), nowMs) == 1;
  } finally {
    pffi.malloc.free(pJson);
    pffi.malloc.free(pId);
  }
}

/// 剔除过期设备。返回 true=有剔除。
bool dlPrune(int nowMs) {
  final b = _DlBindings.tryLoad();
  if (b == null) return false;
  return b.prune(nowMs) == 1;
}

/// 当前设备列表。
List<DiscoveredDevice> dlListDevices() {
  final b = _DlBindings.tryLoad();
  if (b == null) return const [];
  final r = b.listDevices();
  if (r == ffi.nullptr) return const [];
  try {
    final json = r.cast<pffi.Utf8>().toDartString();
    final list = jsonDecode(json) as List;
    return list
        .whereType<Map>()
        .map((e) => DiscoveredDevice.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  } catch (_) {
    return const [];
  } finally {
    b.free(r);
  }
}

/// 配对确认码（双方必须算出同一个）。
String? dlPairCode(String a, String b, String salt) {
  final binds = _DlBindings.tryLoad();
  if (binds == null) return null;
  final pA = a.toNativeUtf8();
  final pB = b.toNativeUtf8();
  final pSalt = salt.toNativeUtf8();
  try {
    final r = binds.pairCode(pA.cast(), pB.cast(), pSalt.cast());
    if (r == ffi.nullptr) return null;
    try {
      return r.cast<pffi.Utf8>().toDartString();
    } finally {
      binds.free(r);
    }
  } finally {
    pffi.malloc.free(pA);
    pffi.malloc.free(pB);
    pffi.malloc.free(pSalt);
  }
}