// 会话数据迁移（导入/导出）—— 照一代 MigrationExporter / MigrationImporter。
//
// 一代真源：
//   app/src/main/java/com/agentpad/workspace/data/MigrationExporter.kt
//   app/src/main/java/com/agentpad/workspace/data/MigrationImporter.kt
//
// 迁移包结构（与一代逐字节兼容）：
//   workspace-migration-YYYYMMDD-HHmmss.zip
//   ├── manifest.json          {schemaVersion:1, kind:"workspace-migration", sessions:[...]}
//   └── files/sessions/<id>/   ← 与二代 sessions/<id>/ 分片结构完全一致，直接搬
//         meta.json / node_00000.json / ... / <id>.branches.json
//
// 【为什么 files/sessions 能直接搬】二代的 SessionStore 从 12-04 起就按一代
//   SessionPersistence.kt 的分片格式落盘（见 session_store.dart 顶部注释），
//   所以导出就是「原样打包」，导入就是「原样解包」，零字段转换。
//
// 【存储介质】archive 包纯 Dart，六端通吃（不引 dart:io 之外的原生代码）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import 'session_store.dart';

class MigrationStore {
  MigrationStore._();

  /// 包格式版本（与一代 SCHEMA_VERSION 对齐）。
  static const int schemaVersion = 1;
  static const String kind = 'workspace-migration';

  /// 会话根目录（与 SessionStore._dir() 同一路径约定）。
  static Future<Directory> _sessionsDir() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/sessions');
  }

  static void _addString(Archive archive, String name, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  /// 导出全部会话到 zip。返回路径、字节数、会话数。
  static Future<({String path, int bytes, int sessions})> exportTo(
    String targetDir,
  ) async {
    final dir = Directory(targetDir);
    if (!await dir.exists()) await dir.create(recursive: true);

    final metas = await SessionStore.list();
    final src = await _sessionsDir();
    final archive = Archive();

    final manifest = <String, dynamic>{
      'schemaVersion': schemaVersion,
      'kind': kind,
      'appLabel': 'Workspace2',
      'fromPackage': 'com.agentpad.workspace2',
      'exportedAtText': DateTime.now().toIso8601String(),
      'sessions': [
        for (final m in metas)
          <String, dynamic>{
            'id': m.id,
            'title': m.title,
            'mode': 'chat',
            'messageCount': m.messageCount,
            'hasWorkspace': false,
          },
      ],
    };
    _addString(archive, 'manifest.json', jsonEncode(manifest));

    if (await src.exists()) {
      await for (final e in src.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = e.path.substring(src.path.length + 1);
        if (rel.isEmpty || rel.startsWith('index.json')) continue;
        final bytes = await e.readAsBytes();
        archive.addFile(
          ArchiveFile('files/sessions/$rel', bytes.length, bytes),
        );
      }
    }

    final stamp = _stamp(DateTime.now());
    final outPath = '${dir.path}/workspace-migration-$stamp.zip';
    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) throw const FormatException('zip 编码失败');
    await File(outPath).writeAsBytes(encoded, flush: true);
    return (path: outPath, bytes: encoded.length, sessions: metas.length);
  }

  /// 从 zip 导入会话。校验 manifest 后把 files/sessions/* 原样写回，并重建索引。
  static Future<({bool ok, String message, int sessions})> importFrom(
    String zipPath,
  ) async {
    try {
      final bytes = await File(zipPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);

      final mf = archive.findFile('manifest.json');
      if (mf == null) {
        return (ok: false, message: '迁移包缺少 manifest.json', sessions: 0);
      }
      final m = jsonDecode(utf8.decode(mf.content as List<int>));
      if (m is! Map) {
        return (ok: false, message: 'manifest.json 格式错误', sessions: 0);
      }
      final schema = m['schemaVersion'];
      if (schema is! int || schema < 1 || schema > schemaVersion) {
        return (
          ok: false,
          message: '包格式版本 $schema 不受支持（当前支持 ≤ $schemaVersion）',
          sessions: 0,
        );
      }
      if ((m['kind'] as String?) != kind) {
        return (ok: false, message: '这不是会话迁移包', sessions: 0);
      }

      final dst = await _sessionsDir();
      if (!await dst.exists()) await dst.create(recursive: true);

      var count = 0;
      const prefix = 'files/sessions/';
      for (final f in archive.files) {
        if (!f.isFile || !f.name.startsWith(prefix)) continue;
        final rel = f.name.substring(prefix.length);
        if (rel.isEmpty || rel.contains('..')) continue;
        final out = File('${dst.path}/$rel');
        await out.parent.create(recursive: true);
        await out.writeAsBytes(f.content as List<int>, flush: true);
        if (rel.endsWith('meta.json')) count++;
      }

      await _rebuildIndex(dst);
      return (
        ok: true,
        message: '导入完成，恢复 $count 个会话',
        sessions: count,
      );
    } catch (e) {
      return (ok: false, message: '导入失败：$e', sessions: 0);
    }
  }

  /// 从磁盘上现存的 meta.json 重建 index.json（一代 importer 同语义）。
  static Future<void> _rebuildIndex(Directory dst) async {
    final metas = <SessionMeta>[];
    await for (final e in dst.list(followLinks: false)) {
      if (e is! Directory) continue;
      final metaFile = File('${e.path}/meta.json');
      if (!await metaFile.exists()) continue;
      try {
        final raw = jsonDecode(await metaFile.readAsString());
        if (raw is! Map) continue;
        final id = (raw['id'] as String?) ?? e.path.split('/').last;
        final updateMs = raw['updateAt'];
        metas.add(
          SessionMeta(
            id: id,
            title: (raw['title'] as String?) ?? '新对话',
            updatedAt: updateMs is int
                ? DateTime.fromMillisecondsSinceEpoch(updateMs)
                : DateTime.now(),
            preview: '',
          ),
        );
      } catch (_) {}
    }
    await SessionStore.saveIndex(metas);
  }

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}-'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }
}
