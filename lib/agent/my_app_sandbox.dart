// 「我的应用」隔离目录 FFI —— 调 Android 专属 libmy_app_sandbox.so（Rust 核心）。
// 桌面包不打进该 .so；Rust .so 不可用时用 dart:io 兜底。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Directory, Platform;
import 'package:ffi/ffi.dart' as pffi;

class MyAppSandbox {
  MyAppSandbox._();
  static final MyAppSandbox instance = MyAppSandbox._();

  ffi.DynamicLibrary? _lib;
  bool _tried = false;

  bool get available => _load() != null;

  ffi.DynamicLibrary? _load() {
    if (_tried) return _lib;
    _tried = true;
    if (Platform.isAndroid) {
      try {
        _lib = ffi.DynamicLibrary.open('libmy_app_sandbox.so');
      } catch (_) {
        _lib = null;
      }
    }
    return _lib;
  }

  /// 准备隔离目录树，返回根目录绝对路径（Rust 优先，Dart 兜底）。
  String? prepareDirs(String hostFilesDir, String appId) {
    final lib = _load();
    if (lib != null) {
      final prepare = lib.lookupFunction<
          ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>),
          ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>)
      >('myapp_prepare_dirs');
      final a = _toC(hostFilesDir);
      final b = _toC(appId);
      try {
        final ptr = prepare(a.cast(), b.cast());
        if (ptr != ffi.nullptr) {
          final result = _fromCString(ptr);
          _freeString(ptr);
          return result;
        }
        return null;
      } finally {
        pffi.malloc.free(a);
        pffi.malloc.free(b);
      }
    }
    return _dartFallback(hostFilesDir, appId);
  }

  /// 删除某个应用的隔离目录树，成功返回 true。
  bool removeDirs(String hostFilesDir, String appId) {
    final lib = _load();
    if (lib != null) {
      final remove = lib.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>),
          int Function(ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>)
      >('myapp_remove_dirs');
      final a = _toC(hostFilesDir);
      final b = _toC(appId);
      try {
        return remove(a.cast(), b.cast()) == 1;
      } finally {
        pffi.malloc.free(a);
        pffi.malloc.free(b);
      }
    }
    final root = '$hostFilesDir/my_apps/${_safeId(appId)}';
    try {
      Directory(root).deleteSync(recursive: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  String? _dartFallback(String hostFilesDir, String appId) {
    final root = '$hostFilesDir/my_apps/${_safeId(appId)}';
    for (final sub in ['files', 'cache', 'shared_prefs', 'databases']) {
      try {
        Directory('$root/$sub').createSync(recursive: true);
      } catch (_) {
        return null;
      }
    }
    return root;
  }

  String _safeId(String raw) {
    final out = StringBuffer();
    for (final c in raw.codeUnits) {
      if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) ||
          (c >= 97 && c <= 122) || c == 95 || c == 45) {
        out.writeCharCode(c);
      } else {
        out.write('_');
      }
      if (out.length >= 64) break;
    }
    return out.isEmpty ? 'default' : out.toString();
  }

  void _freeString(ffi.Pointer<ffi.Char> ptr) {
    final lib = _load();
    if (lib == null) return;
    lib.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.Char>),
        void Function(ffi.Pointer<ffi.Char>)
    >('myapp_free_string')(ptr);
  }

  String _fromCString(ffi.Pointer<ffi.Char> ptr) {
    final bytes = <int>[];
    var i = 0;
    while (ptr.elementAt(i).value != 0 && i < 4096) {
      bytes.add(ptr.elementAt(i).value & 0xff);
      i++;
    }
    return utf8.decode(bytes);
  }

  ffi.Pointer<ffi.Uint8> _toC(String s) {
    final units = utf8.encode(s);
    final ptr = pffi.malloc.allocate<ffi.Uint8>(units.length + 1);
    for (var i = 0; i < units.length; i++) {
      ptr.elementAt(i).value = units[i];
    }
    ptr.elementAt(units.length).value = 0;
    return ptr;
  }
}