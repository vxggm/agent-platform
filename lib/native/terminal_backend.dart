// 终端后端抽象层。全平台一套接口，平台差异在 native/ 下各自实现。
//
// 【为什么必须抽象】
//   同一个「跑命令」在四个平台上完全不是一回事：
//     Android  → proot（libproot-xed.so）跑真 ELF
//     iOS      → arm64-runtime 解释器（零 JIT，App Store 合规）
//     Desktop  → ProcessBuilder 直接起宿主进程
//     Web      → 没有本地进程，只能远程 SSH / 服务端 agent
//   UI 层一行都不该知道这些差异，所以接口只暴露「输入字节 / 收到字节 / 尺寸」。
//
// 【对齐 Android 侧】
//   TerminalBackend / TerminalRequest / TerminalOutput 三个类型
//   对应 ai/SandboxBackend.kt + terminal/TerminalService.kt 的对外契约。
import 'dart:async';
import 'dart:typed_data';

/// 终端会话状态。
enum TermSessionState {
  /// 还没起来。
  idle,

  /// 正在启动（下载 rootfs / 解压 / 起 proot）。
  starting,

  /// 正常交互中。
  running,

  /// 进程已退出。
  exited,

  /// 文件损坏、rootfs 缺失等，需要修复。
  error,
}

/// 一次执行的结果（非交互式，用于 AI 工具调用）。
class TerminalOutput {
  const TerminalOutput(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final String stdout;
  final String stderr;

  bool get ok => exitCode == 0;
}

/// 终端后端接口。所有平台实现这一套。
abstract class TerminalBackend {
  /// 后端标识，用于 UI 显示与排错（proot / arm64-runtime / native / remote）。
  String get id;

  /// 当前状态。
  TermSessionState get state;

  /// 状态变化流。
  Stream<TermSessionState> get stateStream;

  /// PTY 输出流（已解码 UTF-8，保留原始控制序列）。
  Stream<String> get outputStream;

  /// 启动会话。[cols] / [rows] 是初始窗口尺寸。
  Future<void> start({int cols = 80, int rows = 24});

  /// 写入按键 / 命令。
  Future<void> write(String data);

  /// 调整窗口尺寸（实现方负责给 PTY 发 SIGWINCH）。
  Future<void> resize(int cols, int rows);

  /// 发送中断（Ctrl+C）。
  Future<void> interrupt();

  /// 结束会话。
  Future<void> close();

  /// 一次性执行命令（给 AI 工具调用用，不用 PTY）。
  Future<TerminalOutput> exec(
    String command, {
    Duration timeout = const Duration(seconds: 60),
  });
}

/// 平台分派。由各平台的条件导入提供一个 `createTerminalBackend()`。
///
/// 用法（在 UI 层）：
///   final backend = await PlatformTerminal.create();
///   await backend.start(cols: 80, rows: 24);
///   backend.outputStream.listen(parser.feed);
class PlatformTerminal {
  const PlatformTerminal._();

  /// 由 platform_terminal_stub.dart 及各平台实现覆盖。
  static TerminalBackend Function()? _factory;

  /// 由各平台的 main 在启动时注入实现。
  /// 这样 lib/ 目录本身不 import 任何 dart:io / dart:ffi，Web 端也能编译。
  static void register(TerminalBackend Function() factory) {
    _factory = factory;
  }

  /// 创建后端。未注入时返回 null（Web 端就是这种情况）。
  static TerminalBackend? create() {
    final f = _factory;
    if (f == null) return null;
    return f();
  }

  static bool get isAvailable => _factory != null;
}

/// 终端行缓冲区：把 ANSI 原始字节流解码成 String。
///
/// ⚠ 为什么不能直接 utf8.decode：
///   PTY 的一批数据可能从**多字节字符中间**切开（一个中文 3 字节，
///   刚好切在 1、2 之间）。直接 decode 会抛异常或产生 U+FFFD。
///   正确做法是保留不完整尾部，等下一批补齐。
///
///   这就是 Kotlin 侧 decodePtyBytes 做的事（"UTF-8 with surrogate escapes"）。
class PtyUtf8Decoder {
  final List<int> _pending = <int>[];

  /// 喂入一批原始字节，返回已能完整解码的文本。
  String feed(Uint8List bytes) {
    _pending.addAll(bytes);
    if (_pending.isEmpty) return '';

    // 找出最后一个完整 UTF-8 字符的结束位置
    var cut = _pending.length;
    var back = 0;
    while (back < 4 && back < _pending.length) {
      final b = _pending[_pending.length - 1 - back];
      if ((b & 0xC0) == 0x80) {
        // 续字节，继续往前找
        back++;
        continue;
      }
      // 找到首字节，算出这个字符应有的长度
      int need;
      if ((b & 0x80) == 0) {
        need = 1;
      } else if ((b & 0xE0) == 0xE0) {
        need = 3;
      } else if ((b & 0xF0) == 0xF0) {
        need = 4;
      } else if ((b & 0xC0) == 0xC0) {
        need = 2;
      } else {
        need = 1;
      }
      final have = back + 1;
      if (have < need) {
        // 这个字符还没收全，切在它之前
        cut = _pending.length - have;
      }
      break;
    }

    if (cut <= 0) return '';

    final complete = _pending.sublist(0, cut);
    final rest = _pending.sublist(cut);
    _pending
      ..clear()
      ..addAll(rest);

    // 允许替换非法字节，避免一个坏字节卡死整条流
    return String.fromCharCodes(_decodeUtf8Lenient(complete));
  }

  /// 宽松 UTF-8 解码：非法序列替换成 U+FFFD，绝不抛异常。
  static List<int> _decodeUtf8Lenient(List<int> bytes) {
    final out = <int>[];
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      int len;
      int cp;
      if ((b & 0x80) == 0) {
        out.add(b);
        i++;
        continue;
      } else if ((b & 0xE0) == 0xC0) {
        len = 2;
        cp = b & 0x1F;
      } else if ((b & 0xF0) == 0xE0) {
        len = 3;
        cp = b & 0x0F;
      } else if ((b & 0xF8) == 0xF0) {
        len = 4;
        cp = b & 0x07;
      } else {
        out.add(0xFFFD);
        i++;
        continue;
      }
      if (i + len > bytes.length) {
        out.add(0xFFFD);
        break;
      }
      var valid = true;
      for (var k = 1; k < len; k++) {
        final c = bytes[i + k];
        if ((c & 0xC0) != 0x80) {
          valid = false;
          break;
        }
        cp = (cp << 6) | (c & 0x3F);
      }
      if (!valid) {
        out.add(0xFFFD);
        i++;
        continue;
      }
      out.add(cp);
      i += len;
    }
    return out;
  }
}