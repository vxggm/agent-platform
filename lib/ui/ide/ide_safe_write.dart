// 教程 / 模板安全写入判定（2026-12-27）。
//
// 【为什么需要】
//   旧逻辑 writeTemplateFiles(..., overwrite: true) 会无条件覆盖工作区同名文件，
//   用户在课程模板上敲过的代码点一下教程就没了。
//
// 【三条判定】
//   1. 工作区没有文件 → 可写。
//   2. 文件与课程模板逐字节一致（ untouched ）→ 可写。
//   3. 文件被用户改过（内容 ≠ 模板）→ 整体转入临时预览，不落盘。
import 'dart:io';

/// 单个目标文件是否可按模板写入。
Future<bool> isUnchangedFromTemplate(String path, String templateContent) async {
  final f = File(path);
  if (!await f.exists()) return true;
  try {
    return await f.readAsString() == templateContent;
  } catch (_) {
    return false;
  }
}

class LessonWritePlan {
  const LessonWritePlan({required this.safeToWrite, required this.conflicts});

  /// 全部目标文件都可写（不存在或仍是模板原样）。
  final bool safeToWrite;

  /// 与模板不一致、被用户改过的相对路径列表。
  final List<String> conflicts;
}

/// 对一份课程 / 模板文件集合做整体判定。
Future<LessonWritePlan> planTemplateWrite(
  String root,
  Map<String, String> files,
) async {
  final conflicts = <String>[];
  for (final entry in files.entries) {
    final abs = '$root/${entry.key}';
    if (!await isUnchangedFromTemplate(abs, entry.value)) {
      conflicts.add(entry.key);
    }
  }
  return LessonWritePlan(safeToWrite: conflicts.isEmpty, conflicts: conflicts);
}
