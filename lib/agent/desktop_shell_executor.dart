// 桌面端终端执行器 —— 把 DesktopTerminalBackend 适配成 Agent 的
// TerminalExecutor 接口（AI 的 terminal 工具调用它）。
//
// 【为什么要这层适配】
//   ProotTerminal 是 Android 的（proot -r rootfs）；桌面宿主本身就是
//   完整 OS，直接 Process.start 本机 shell。Agent 的 ToolRegistry 只认
//   TerminalExecutor 抽象，桌面注入这个实现即可。
//
// 【平台判定】非 Android 且非 Web → 桌面（Linux/macOS/Windows）。
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'package:flutter/foundation.dart';

import 'persistent_shell.dart' show PersistentDesktop;
import 'tool_registry.dart' show TerminalExecutor;

class DesktopShellExecutor implements TerminalExecutor {
  DesktopShellExecutor({this.workingDirectory});

  /// 工作目录（= 当前工作区根），null = 继承进程。
  final String? workingDirectory;

  /// 【诊断】桌面端用系统 shell，正常情况下永远可用。
  ///   不可用时多半是环境变量或工作目录问题，直接用文字说明。
  @override
  String get diagnostics {
    final b = StringBuffer();
    b.writeln('执行器: DesktopShellExecutor（桌面本机 shell）');
    try {
      b.writeln('shell: ${_shell()}');
    } catch (e) {
      b.writeln('shell: 获取失败 $e');
    }
    b.writeln('workingDirectory: ${workingDirectory ?? "（继承进程）"}');
    b.writeln('isAvailable: $isAvailable');
    return b.toString();
  }

  String _shell() {
    if (Platform.isWindows) return 'cmd.exe';
    final env = Platform.environment['SHELL'];
    if (env != null && env.isNotEmpty) return env;
    return '/bin/sh';
  }

  @override
  bool get isAvailable {
    if (kIsWeb) return false;
    // 桌面三平台直接可用；iOS/其它返回 false
    return Platform.isLinux || Platform.isMacOS || Platform.isWindows;
  }

  @override
  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    if (!isAvailable) return '错误：当前平台不支持桌面终端';
    // 【共享终端】AI 命令走桌面常驻 shell（和 UI 同一条），
    // 用户在终端 UI 看得到、^C 可中断，哨兵精确收集输出。
    try {
      final pd = PersistentDesktop.instance;
      if (!pd.isAlive) {
        final ok = await pd.ensureStarted(cwd: workingDirectory);
        if (!ok) return '错误：桌面 shell 启动失败';
      }
      return await pd.run(command, timeoutMs: timeoutMs, onOutput: onOutput);
    } catch (_) {
      // 常驻 shell 出问题 → 回退一次性 Process
    }
    try {
      final shell = _shell();
      final args = Platform.isWindows
          ? <String>['/c', command]
          : <String>['-c', command];
      final r = await Process.run(shell, args,
              workingDirectory: workingDirectory,
              stdoutEncoding: utf8,
              stderrEncoding: utf8)
          .timeout(Duration(milliseconds: timeoutMs));
      final out = (r.stdout as String).trim();
      final err = (r.stderr as String).trim();
      final code = r.exitCode;
      if (code == 0) {
        return out.isEmpty ? '（无输出，退出码 0）' : out;
      }
      return out.isEmpty
          ? '退出码 $code\n[stderr] $err'
          : '$out\n[stderr] $err（退出码 $code）';
    } on TimeoutException {
      return '（超时 ${timeoutMs}ms 被终止）';
    } catch (e) {
      return '错误：$e';
    }
  }
}