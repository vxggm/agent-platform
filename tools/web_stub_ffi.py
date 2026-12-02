#!/usr/bin/env python3
"""Web 构建前置处理：把 FFI/Agent 层换成 stub。

【为什么需要这一步】
  Web 平台**没有** dart:ffi（也没有 dart:io 的 Process）。
  只要编译单元里出现 `import 'dart:ffi'`，Web 构建就报：
    Error: Dart library 'dart:ffi' is not available on this platform.
    Error: Type 'ffi.Int32' not found.
  （2026-12-02 run 46866937306 实测）

【为什么是「换 stub」而不是「改源码加条件导入」】
  主人定的 Web 铁律（2026-12-02，见 12-01 交接文档 §3.2）：
    「web 无法调用 agent 的命令，不是我们 apk 的初衷，不再支持」
    Web 端 = 纯对话客户端，Agent 工具层在 Web 上全部关闭。
  既然 Web 上根本不该有 Agent 层，就没必要为了「能在 Web 编译」
  去给每个 FFI 文件加一层条件导入分支 —— 那等于在源码里
  长期养着一套 Web 死代码（违反「删干净」铁律）。
  CI 里一次性替换成 stub，源码保持只有一条真实路径。

【stub 的语义】
  不是「假装能用」，而是如实告诉调用方不可用：
    · NativeDeployer.deploy() 返回 null（桌面/Web 不用 APK 里的 proot）
    · SharedTerminal.tryLoad() 返回 null（终端不可用）
    · ToolRegistry.specs() 在 Web 返回空（模型看不到任何工具）
  与 ToolRegistry 里 kIsWeb 的判断完全一致。
"""
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AGENT = os.path.join(ROOT, "lib", "agent")

# 需要被 stub 顶掉的 FFI 文件（含 import 'dart:ffi'）
FFI_FILES = {
    "native_deployer.dart": '''// Web stub（CI 生成，勿手改）—— Web 无 dart:ffi。
// 语义：不部署任何 native 资产，返回 null，与桌面/Web 的真实行为一致。

class NativeDeployResult {
  NativeDeployResult({required this.prootPath, this.ptySoPath});
  final String prootPath;
  final String? ptySoPath;
}

class NativeDeployer {
  static Future<NativeDeployResult?> deploy() async => null;
}
''',
    "shared_pty_ffi.dart": '''// Web stub（CI 生成，勿手改）—— Web 无 dart:ffi / 无 pty。
// 语义：加载必然失败，tryLoad() 返回 null，终端工具如实降级。

import 'tool_registry.dart' show TerminalExecutor;

class SharedTerminal implements TerminalExecutor {
  @override
  bool get isAvailable => false;

  @override
  Future<String> run(String command, {int timeoutMs = 30000}) async =>
      '错误：当前平台不支持终端（Web 版不含 Agent 功能）';

  static SharedTerminal? tryLoad(String soPath) => null;
}

String shxPtySoName() => '';
''',
    "proot_terminal.dart": '''// Web stub（CI 生成，勿手改）—— Web 无 dart:io 的 Process / 无 proot。
// 语义：终端永远不可用，与 Web 铁律一致（Web 版不含 Agent 功能）。

import 'shared_pty_ffi.dart';
import 'tool_registry.dart' show TerminalExecutor;

class ProotTerminal implements TerminalExecutor {
  ProotTerminal({
    required this.prootPath,
    required this.rootfsPath,
    this.ptySoPath,
  });

  final String prootPath;
  final String rootfsPath;
  final String? ptySoPath;

  SharedTerminal? get shared => null;

  @override
  bool get isAvailable => false;

  @override
  Future<String> run(String command, {int timeoutMs = 30000}) async =>
      '错误：Web 版不支持终端（Web 版不含 Agent 功能）';
}
''',
    "desktop_screen_control.dart": '''// Web stub（CI 生成，勿手改）—— Web 无 dart:ffi。
// 语义：桌面屏幕控制不存在，tryLoad() 返回 null。

import 'screen_control_tool.dart' show ScreenControlExecutor;

class DesktopScreenControl implements ScreenControlExecutor {
  static DesktopScreenControl? tryLoad() => null;

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<String> execute(Map<String, dynamic> action) async =>
      '错误：Web 版不支持屏幕控制（Web 版不含 Agent 功能）';
}
''',
}


def main() -> int:
    if not os.path.isdir(AGENT):
        print(f"ERROR: {AGENT} 不存在")
        return 1

    # 备份到 /tmp，方便本地排查
    backup = "/tmp/_agent_backup_web"
    if os.path.isdir(backup):
        shutil.rmtree(backup)
    shutil.copytree(AGENT, backup)

    # 【判断条件不能只看 dart:ffi】
    #   proot_terminal.dart 用的是 dart:io 的 Process（Web 也没有），
    #   只查 'dart:ffi' 会把它跳过，Web 构建继续在 Process 上报错。
    #   所以只要文件里出现这两个库之一，就整体换 stub。
    BLOCKED = ("dart:ffi", "dart:io")

    changed = 0
    for name, stub in FFI_FILES.items():
        p = os.path.join(AGENT, name)
        if not os.path.isfile(p):
            print(f"跳过（不存在）: {name}")
            continue
        with open(p, encoding="utf-8") as f:
            src = f.read()
        hit = [b for b in BLOCKED if f"import '{b}'" in src]
        if not hit:
            print(f"跳过（无 FFI/IO 依赖）: {name}")
            continue
        with open(p, "w", encoding="utf-8") as f:
            f.write(stub)
        changed += 1
        print(f"stub: {name}  (命中 {', '.join(hit)})")

    print(f"完成，替换 {changed} 个文件；原文件备份在 {backup}")
    return 0


if __name__ == "__main__":
    sys.exit(main())