// 浏览器自动化内核目录 —— 下载环境用。
//
// 【选型】Chrome for Testing 的 chrome-headless-shell（Google 官方维护、活跃更新）：
//   · 纯 headless，无 UI，比完整 Chrome 轻
//   · 原生 CDP（--remote-debugging-port），桌面浏览器自动化直接驱动
//   · 六平台齐全，直链来自官方 last-known-good-versions JSON
//   · Stable 158.0.8127.107（2026-12-08 查询）
//
// 【平台策略】
//   · Android：不下载，用系统 WebView 内核（MainActivity 的 workspace2/browser 通道）
//   · 桌面（Windows/Linux/macOS）：下载本平台 headless-shell，CDP 驱动
//
// 【直链来源】
//   https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json
library;

import 'dart:io' show File, Platform;
import 'package:flutter/foundation.dart' show kIsWeb;

class BrowserKernel {
  const BrowserKernel({
    required this.id,
    required this.title,
    required this.url,
    required this.sizeText,
    required this.archiveName,
    required this.binaryName,
  });

  final String id;
  final String title;
  final String url;
  final String sizeText;
  final String archiveName; // zip 文件名
  final String binaryName; // 解压后的可执行文件相对路径
}

class BrowserCatalog {
  BrowserCatalog._();

  static const String version = '158.0.8127.107';
  static const String _base =
      'https://storage.googleapis.com/chrome-for-testing-public/$version';

  /// 本平台该下载的浏览器内核（Android/Web 返回 null）。
  static BrowserKernel? kernelForThisDevice() {
    if (kIsWeb) return null;
    if (Platform.isAndroid) return null; // 安卓用系统 WebView
    if (Platform.isWindows) return win64;
    if (Platform.isLinux) return linux64;
    if (Platform.isMacOS) return macArm64; // Apple Silicon 优先；x64 用户可手动选
    return null;
  }

  static const BrowserKernel win64 = BrowserKernel(
    id: 'browser-win64',
    title: 'Chrome Headless Shell（Windows x64）',
    url: '$_base/win64/chrome-headless-shell-win64.zip',
    sizeText: '129 MB',
    archiveName: 'chrome-headless-shell-win64.zip',
    binaryName: 'chrome-headless-shell-win64/chrome-headless-shell.exe',
  );

  static const BrowserKernel linux64 = BrowserKernel(
    id: 'browser-linux64',
    title: 'Chrome Headless Shell（Linux x64）',
    url: '$_base/linux64/chrome-headless-shell-linux64.zip',
    sizeText: '132 MB',
    archiveName: 'chrome-headless-shell-linux64.zip',
    binaryName: 'chrome-headless-shell-linux64/chrome-headless-shell',
  );

  static const BrowserKernel linuxArm64 = BrowserKernel(
    id: 'browser-linux-arm64',
    title: 'Chrome Headless Shell（Linux arm64）',
    url: '$_base/linux-arm64/chrome-headless-shell-linux-arm64.zip',
    sizeText: '~130 MB',
    archiveName: 'chrome-headless-shell-linux-arm64.zip',
    binaryName: 'chrome-headless-shell-linux-arm64/chrome-headless-shell',
  );

  static const BrowserKernel macArm64 = BrowserKernel(
    id: 'browser-mac-arm64',
    title: 'Chrome Headless Shell（macOS Apple Silicon）',
    url: '$_base/mac-arm64/chrome-headless-shell-mac-arm64.zip',
    sizeText: '105 MB',
    archiveName: 'chrome-headless-shell-mac-arm64.zip',
    binaryName: 'chrome-headless-shell-mac-arm64/chrome-headless-shell',
  );

  static const BrowserKernel macX64 = BrowserKernel(
    id: 'browser-mac-x64',
    title: 'Chrome Headless Shell（macOS Intel）',
    url: '$_base/mac-x64/chrome-headless-shell-mac-x64.zip',
    sizeText: '~110 MB',
    archiveName: 'chrome-headless-shell-mac-x64.zip',
    binaryName: 'chrome-headless-shell-mac-x64/chrome-headless-shell',
  );

  static const BrowserKernel win32 = BrowserKernel(
    id: 'browser-win32',
    title: 'Chrome Headless Shell（Windows x86）',
    url: '$_base/win32/chrome-headless-shell-win32.zip',
    sizeText: '~125 MB',
    archiveName: 'chrome-headless-shell-win32.zip',
    binaryName: 'chrome-headless-shell-win32/chrome-headless-shell.exe',
  );

  /// 全局浏览器内核目录：<supportDir>/browser
  static String globalBrowserDir(String supportDir) => '$supportDir/browser';

  /// 已安装判定：binary 存在。
  static bool isInstalled(String browserDir, BrowserKernel kernel) =>
      File('$browserDir/${kernel.binaryName}').existsSync();
}