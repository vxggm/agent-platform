// 代码内容搜索（grep_code）—— 对齐主人日常用的 grep_code 工具语义。
//
// 【为什么要它】
//   AI 之前找一段代码只能开终端跑 grep -rn，又慢又容易被引号/正则转义坑，
//   还撞 workbuddy 网关「工具记录不完整」校验。做成原生工具后：
//     · 正则 + glob 过滤 + 上下文行，一次给全
//     · 结果上限防卡死（大工作区 grep 全量会 OOM）
//
// 【参数】
//   pattern      正则表达式（必填）
//   path         起始目录（相对工作区 / 绝对，默认工作区根）
//   filePattern  文件名 glob（如 "*.dart"，默认 "*"）
//   contextLines 前后上下文行数（默认 2）
//   maxResults   最多匹配条数（默认 100）
//   caseInsensitive 忽略大小写（默认 false）
library;

import 'dart:io' show File, Directory, FileSystemEntity;
import 'dart:convert' show LineSplitter;

/// 一条 grep 命中结果（含上下文）。
class GrepHit {
  GrepHit({
    required this.file,
    required this.lineNumber,
    required this.line,
    required this.contextBefore,
    required this.contextAfter,
  });

  final String file;
  final int lineNumber;
  final String line;
  final List<String> contextBefore;
  final List<String> contextAfter;

  @override
  String toString() {
    final buf = StringBuffer();
    for (final c in contextBefore) {
      buf.writeln('    | $c');
    }
    buf.writeln('$file:$lineNumber: $line');
    for (final c in contextAfter) {
      buf.writeln('    | $c');
    }
    return buf.toString();
  }
}

/// grep 结果（含扫描文件数，给渲染层显示）。
class GrepResult {
  const GrepResult(this.hits, this.filesScanned);
  final List<GrepHit> hits;
  final int filesScanned;
}

/// 在工作区内做内容搜索。
///
/// [resolvePath] 由 ToolRegistry 传入（把相对路径解析到工作区根）。
Future<GrepResult> grepCode({
  required String pattern,
  required String path,
  required String filePattern,
  required int contextLines,
  required int maxResults,
  required bool caseInsensitive,
  required String Function(String) resolvePath,
}) async {
  if (pattern.trim().isEmpty) return const GrepResult([], 0);
  final reg = RegExp(
    pattern,
    caseSensitive: !caseInsensitive,
    multiLine: false,
  );

  final root = Directory(resolvePath(path.isEmpty ? '.' : path));
  if (!await root.exists()) return const GrepResult([], 0);

  // glob → 正则（只支持 * 与 ?，够用）
  final globReg = RegExp(
    '^' +
        filePattern
            .replaceAll('.', r'\.')
            .replaceAll('*', '.*')
            .replaceAll('?', '.') +
        r'$',
    caseSensitive: false,
  );

  final hits = <GrepHit>[];
  var filesScanned = 0;
  const maxFiles = 3000; // 防卡死：超大工作区只扫前 3000 个文件
  const maxFileBytes = 2 * 1024 * 1024; // 单文件 >2MB 跳过（二进制/日志）

  Future<void> walk(Directory dir) async {
    if (hits.length >= maxResults || filesScanned >= maxFiles) return;
    List<FileSystemEntity> ents;
    try {
      ents = await dir.list(followLinks: false).toList();
    } catch (_) {
      return;
    }
    // 文件优先、目录其次；跳过常见垃圾目录
    ents.sort((a, b) =>
        (a is Directory ? 1 : 0).compareTo(b is Directory ? 1 : 0));
    for (final e in ents) {
      if (hits.length >= maxResults || filesScanned >= maxFiles) return;
      final name = e.path.split(RegExp(r'[\\/]')).last;
      if (e is Directory) {
        if (name == '.git' ||
            name == 'node_modules' ||
            name == 'build' ||
            name == '.dart_tool' ||
            name == '.gradle' ||
            name == 'reference') {
          continue; // 参考源码/依赖不扫，否则结果爆炸
        }
        await walk(e);
      } else if (e is File) {
        if (!globReg.hasMatch(name)) continue;
        filesScanned++;
        try {
          if ((await e.length()) > maxFileBytes) continue;
          final raw = await e.readAsString();
          final lines = const LineSplitter().convert(raw);
          for (var i = 0; i < lines.length; i++) {
            if (!reg.hasMatch(lines[i])) continue;
            final before = <String>[];
            final after = <String>[];
            for (var k = 1; k <= contextLines; k++) {
              final bi = i - k;
              if (bi >= 0) before.insert(0, lines[bi].trimRight());
              final ai = i + k;
              if (ai < lines.length) after.add(lines[ai].trimRight());
            }
            hits.add(GrepHit(
              file: e.path,
              lineNumber: i + 1,
              line: lines[i].trimRight(),
              contextBefore: before,
              contextAfter: after,
            ));
            if (hits.length >= maxResults) return;
          }
        } catch (_) {
          // 二进制/编码异常文件跳过
        }
      }
    }
  }

  await walk(root);
  return GrepResult(hits, filesScanned);
}

/// 把命中列表渲染成给模型的文本。
String renderGrepHits(List<GrepHit> hits,
    {required String pattern, required int filesScanned}) {
  if (hits.isEmpty) {
    return '没有匹配「$pattern」的结果（扫描 $filesScanned 个文件）。';
  }
  final buf = StringBuffer('找到 ${hits.length} 处匹配「$pattern」（扫描 $filesScanned 个文件）：\n\n');
  for (final h in hits) {
    buf.writeln(h.toString());
    buf.writeln();
  }
  return buf.toString();
}
