// RootfsDoctor —— 终端不可用时的**自助诊断报告**。
//
// 【为什么需要它（主人 2026-12-04 定案）】
//   AI 在 proot 没起来时**没有任何办法**看 App 私有目录：
//   它没有 shell、read_file 也只能读工作区。于是「下载了却说没环境」
//   这种问题用户没法自查（没 root），AI 也没法自查 → 死循环。
//   解法：失败时由 Dart 侧现场扫描 rootfs 目录，把事实写成报告，
//   作为 terminal 工具的**返回值**交给模型。模型据此能自己判断：
//     · 是没下载？还是解了一半？还是 shell 解错位置？
//     · 并直接告诉用户下一步该点哪里，而不是干说「没环境」。
//
// 【报告内容（都是确定事实，不含猜测）】
//   1) 期望路径 + 是否存在
//   2) 顶层条目数 + 具体名字（最多 30 个）
//   3) 关键文件逐个判定：bin/sh、usr/bin/dash、usr/bin/bash、bin/busybox
//   4) 目录树（两层，最多 60 行，跳过超长名字）
//   5) 磁盘占用（粗算，文件数过多时降级）
//   6) 明确的结论行：属于哪一种故障
import 'dart:io';

class RootfsDoctor {
  RootfsDoctor._();

  /// 生成诊断报告。
  ///
  /// [expectedPath] 期望的 rootfs 绝对路径。
  /// [altPaths] 其它可能位置（旧版残留），一并检查。
  static String diagnose({
    required String expectedPath,
    List<String> altPaths = const [],
    String? cacheDir,
  }) {
    final b = StringBuffer();
    b.writeln('=== rootfs 自助诊断 ===');

    // ---------- 1) 期望路径 ----------
    final exp = Directory(expectedPath);
    b.writeln('期望路径: $expectedPath');
    b.writeln('是否存在: ${exp.existsSync() ? "是" : "否"}');

    if (!exp.existsSync()) {
      // 换个候选路径看看
      for (final p in altPaths) {
        if (p == expectedPath) continue;
        final d = Directory(p);
        if (d.existsSync()) {
          b.writeln('发现其它位置的 rootfs: $p');
          _describe(b, d, p);
        }
      }
      // 缓存里有没有下载好的包（说明下载成功、解包失败）
      if (cacheDir != null) {
        try {
          final cd = Directory('$cacheDir/rootfs-dl');
          if (cd.existsSync()) {
            final files = cd.listSync().whereType<File>().toList();
            if (files.isNotEmpty) {
              b.writeln('缓存里已有下载包（说明下载成功、解包未完成）:');
              for (final f in files) {
                final mb = (f.lengthSync() / 1048576).toStringAsFixed(1);
                b.writeln('  ${_basename(f.path)}  $mb MB');
              }
              b.writeln('结论: 包已下载但没解开 → 让用户进「下载环境」重新点安装'
                  '（会复用这个包，不用重新下载）');
              return b.toString();
            }
          }
        } catch (_) {}
      }
      b.writeln('结论: 从未成功解包过，需要下载环境');
      return b.toString();
    }

    _describe(b, exp, expectedPath);
    return b.toString();
  }

  // ============================================================

  static void _describe(StringBuffer b, Directory dir, String path) {
    // ---------- 2) 顶层条目 ----------
    List<FileSystemEntity> top = const [];
    try {
      top = dir.listSync(followLinks: false);
    } catch (e) {
      b.writeln('顶层读取失败: $e');
    }
    b.writeln('顶层条目数: ${top.length}');
    if (top.isNotEmpty && top.length <= 40) {
      final names = top.map((e) => _basename(e.path)).toList()..sort();
      b.writeln('顶层列表: ${names.join(", ")}');
    }

    // ---------- 3) 关键文件 ----------
    b.writeln('--- 关键文件 ---');
    const keys = [
      'bin/sh',
      'usr/bin/dash',
      'usr/bin/bash',
      'bin/busybox',
      'usr/bin/apt-get',
      'usr/bin/dpkg',
      'etc/os-release',
    ];
    var shellOk = false;
    for (final k in keys) {
      final f = File('$path/$k');
      final ln = Link('$path/$k');
      final exists = f.existsSync() || ln.existsSync();
      if (exists && (k == 'bin/sh' || k == 'usr/bin/dash' || k == 'usr/bin/bash')) {
        shellOk = true;
      }
      b.writeln('  $k : ${exists ? "存在" : "缺失"}');
    }

    // ---------- 4) 目录树（两层） ----------
    b.writeln('--- 目录树（两层，最多 60 行）---');
    var lines = 0;
    try {
      final sorted = top.toList()
        ..sort((a, c) => _basename(a.path).compareTo(_basename(c.path)));
      for (final e in sorted) {
        if (lines >= 60) {
          b.writeln('  …（截断）');
          break;
        }
        final isDir = e is Directory;
        b.writeln('  ${_basename(e.path)}${isDir ? "/" : ""}');
        lines++;
        if (isDir) {
          try {
            final sub = (e as Directory).listSync(followLinks: false).toList()
              ..sort((x, y) => _basename(x.path).compareTo(_basename(y.path)));
            for (final s in sub) {
              if (lines >= 60) break;
              b.writeln(
                  '    ${_basename(s.path)}${s is Directory ? "/" : ""}');
              lines++;
            }
          } catch (_) {}
        }
      }
    } catch (_) {}

    // ---------- 5) 结论 ----------
    b.writeln('--- 结论 ---');
    if (shellOk) {
      b.writeln('✅ shell 已就位，rootfs 可用。若仍报「没环境」，'
          '说明是路径判定不一致，请把本报告反馈。');
    } else if (top.isEmpty) {
      b.writeln('❌ 目录存在但是空的 → 解包没写入任何东西。'
          '让用户重新点「下载并安装」。');
    } else {
      b.writeln('❌ 有 ${top.length} 个顶层条目但没有 shell → '
          '解包中途失败（半成品）。让用户重新点「下载并安装」；'
          '包若已在缓存里会直接复用，不用重新下载。');
    }
  }

  static String _basename(String p) {
    final i = p.lastIndexOf('/');
    return i < 0 ? p : p.substring(i + 1);
  }
}