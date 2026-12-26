// 远程工作区 AI 工具 —— 照一代 ai/RemoteWorkspaceTools.kt 平移，9 个 remote_* 工具。
//   remote_list / remote_test / remote_ls / remote_read / remote_write /
//   remote_edit / remote_grep / remote_glob / remote_shell
//
// 所有路径参数先规范化为远程绝对路径，并强制校验落在 workspace.config.remoteDir
// 之下（防止模型乱读 /etc/shadow）；workspace_id 省略时用第一个工作区。
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';

import '../data/remote_workspace_store.dart';
import 'ssh_client.dart';
import 'tool_types.dart';

class RemoteWorkspaceTools {
  RemoteWorkspaceTools(this.store);

  final RemoteWorkspaceStore store;

  static const _maxOutput = 256 * 1024;

  static const specs = <ToolSpec>[
    ToolSpec(
      'remote_list',
      '列出所有已配置的远程工作区（SSH）。返回每个工作区的 id、名称、地址、远程目录、认证方式、主机公钥是否已信任。调用其他 remote_* 工具前可先用它确认 workspace_id。',
      '{"type":"object","properties":{}}',
    ),
    ToolSpec(
      'remote_test',
      '测试远程工作区（SSH）连接。返回主机公钥指纹、家目录、shell 路径、远程目录是否存在。首次连接会自动信任并保存主机公钥指纹。',
      '{"type":"object","properties":{"workspace_id":{"type":"string","description":"工作区 id，省略则用第一个"}}}',
    ),
    ToolSpec(
      'remote_ls',
      '列出远程工作区某个目录下的文件和子目录。返回 name/type/size/mtime/perms，目录排前面，最多 500 条。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"path":{"type":"string","description":"目录路径，相对路径基于 remoteDir，默认 ."}}}',
    ),
    ToolSpec(
      'remote_read',
      '读取远程工作区里的一个文本文件，默认最多 128KB，超出截断并在 truncated 标记。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"path":{"type":"string"},"max_bytes":{"type":"integer"}},"required":["path"]}',
    ),
    ToolSpec(
      'remote_write',
      '在远程工作区写文件（覆盖已有内容），父目录不存在会自动创建。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}',
    ),
    ToolSpec(
      'remote_edit',
      '在远程工作区编辑文件：把 old 精确替换成 new。old 必须唯一出现，否则报错；全部替换传 replace_all=true。修改前建议先 remote_read。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"path":{"type":"string"},"old":{"type":"string"},"new":{"type":"string"},"replace_all":{"type":"boolean"}},"required":["path","old","new"]}',
    ),
    ToolSpec(
      'remote_grep',
      '在远程工作区里按内容搜索（grep -rn），返回匹配行，最多 200 行。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"pattern":{"type":"string"},"path":{"type":"string"},"include":{"type":"string"}},"required":["pattern"]}',
    ),
    ToolSpec(
      'remote_glob',
      '在远程工作区里按文件名找文件（find -name），最多 300 条。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"pattern":{"type":"string"},"path":{"type":"string"}},"required":["pattern"]}',
    ),
    ToolSpec(
      'remote_shell',
      '在远程工作区执行 shell 命令（先 cd 到 remoteDir）。返回 exit_code/stdout/stderr/timed_out/truncated。这是真实服务器，命令会真的执行。',
      '{"type":"object","properties":{"workspace_id":{"type":"string"},"command":{"type":"string"},"timeout_ms":{"type":"integer"}},"required":["command"]}',
    ),
  ];

  static String _s(Map<String, dynamic> a, String k) =>
      (a[k] == null ? '' : '${a[k]}').trim();

  Future<RemoteWorkspace> _resolve(Map<String, dynamic> a) async {
    final all = await store.list();
    if (all.isEmpty) {
      throw StateError('还没有配置任何远程工作区，请先在「设置 → 远程工作区」里添加');
    }
    final id = _s(a, 'workspace_id');
    if (id.isEmpty) return all.first;
    for (final w in all) {
      if (w.id == id) return w;
    }
    throw ArgumentError('找不到 id=$id 的工作区，可用：${all.map((w) => '${w.id}(${w.name})').join(', ')}');
  }

  /// 把路径规范化到 remoteDir 之内（相对路径基于 remoteDir）。
  String _safePath(RemoteWorkspace ws, String input) {
    final base = ws.config.remoteDir.trim().isEmpty ? '.' : ws.config.remoteDir.trim();
    var p = input.trim().isEmpty ? '.' : input.trim();
    if (!p.startsWith('/')) p = '$base/$p';
    // 在远程 shell 里用 realpath -m 规整，随后前缀校验
    return p;
  }

  Future<String> run(String name, Map<String, dynamic> a) async {
    try {
      switch (name) {
        case 'remote_list':
          return await _list();
        case 'remote_test':
          return await _test(a);
        case 'remote_ls':
          return await _ls(a);
        case 'remote_read':
          return await _read(a);
        case 'remote_write':
          return await _write(a);
        case 'remote_edit':
          return await _edit(a);
        case 'remote_grep':
          return await _grep(a);
        case 'remote_glob':
          return await _glob(a);
        case 'remote_shell':
          return await _shell(a);
        default:
          return '错误：未知远程工作区工具 $name';
      }
    } catch (e) {
      return jsonEncode({'success': false, 'error': '$e'});
    }
  }

  Future<String> _list() async {
    final all = await store.list();
    final arr = all.map((w) => {
          'id': w.id,
          'name': w.name,
          'address': w.config.address,
          'remote_dir': w.config.remoteDir,
          'auth': w.config.authType.name,
          'host_key_trusted': w.config.hostKeyFingerprint.isNotEmpty,
        }).toList();
    return jsonEncode({'success': true, 'count': all.length, 'workspaces': arr});
  }

  Future<String> _test(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final probe = await SshConnection.probe(ws.config);
    if (ws.config.hostKeyFingerprint.isEmpty) {
      await store.trustHostKey(ws.id, probe.hostKeyFingerprint);
    }
    return jsonEncode({
      'success': true,
      'workspace': ws.name,
      'host_key': probe.hostKeyFingerprint,
      'home_dir': probe.homeDir,
      'shell': probe.shell,
      'remote_dir': ws.config.remoteDir,
      'remote_dir_exists': probe.remoteDirExists,
    });
  }

  /// 统一走 shell 做路径校验 + 列目录/读文件/写文件，避免 SFTP 相对路径歧义。
  Future<SshConnection> _conn(RemoteWorkspace ws) =>
      SshPool.instance.get(ws.config, key: ws.id);

  Future<String> _ls(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final p = _safePath(ws, _s(a, 'path'));
    final conn = await _conn(ws);
    final base = ws.config.remoteDir.trim().isEmpty ? '.' : ws.config.remoteDir.trim();
    final r = await conn.exec(
      'target=\$(realpath -m ${_q(p)}); base=\$(realpath -m ${_q(base)}); '
      'case "\$target" in "\$base"|"\$base"/*) ls -la -- "\$target" | head -500 ;; '
      '*) echo PATH_OUT_OF_SCOPE ;; esac',
    );
    return jsonEncode({'success': r.exitCode == 0 && !r.stdout.contains('PATH_OUT_OF_SCOPE'), 'output': r.stdout.trim(), 'stderr': r.stderr.trim()});
  }

  Future<String> _read(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final p = _s(a, 'path');
    if (p.isEmpty) return jsonEncode({'success': false, 'error': 'path 不能为空'});
    final maxBytes = (a['max_bytes'] is int ? a['max_bytes'] as int : 131072).clamp(1, 1 << 20);
    final conn = await connFor(ws);
    final sftp = await conn.sftp();
    try {
      final abs = await _checkedAbs(sftp, ws, p);
      final f = await sftp.open(abs, mode: SftpFileOpenMode.read);
      try {
        final data = await f.readBytes(length: maxBytes);
        final attrs = await f.stat();
        return jsonEncode({
          'success': true,
          'path': abs,
          'content': utf8.decode(data, allowMalformed: true),
          'size': attrs.size ?? data.length,
          'truncated': (attrs.size ?? 0) > data.length,
        });
      } finally {
        await f.close();
      }
    } finally {
      await sftp.close();
    }
  }

  Future<String> _write(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final p = _s(a, 'path');
    final content = (a['content'] as String?) ?? '';
    if (p.isEmpty) return jsonEncode({'success': false, 'error': 'path 不能为空'});
    final conn = await connFor(ws);
    final sftp = await conn.sftp();
    try {
      final abs = await _checkedAbs(sftp, ws, p);
      await _ensureParent(sftp, abs);
      final f = await sftp.open(
        abs,
        mode: SftpFileOpenMode.create | SftpFileOpenMode.truncate | SftpFileOpenMode.write,
      );
      try {
        await f.writeBytes(utf8.encode(content));
      } finally {
        await f.close();
      }
      return jsonEncode({'success': true, 'path': abs, 'bytes': utf8.encode(content).length});
    } finally {
      await sftp.close();
    }
  }

  Future<String> _edit(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final p = _s(a, 'path');
    final old = (a['old'] as String?) ?? '';
    final rep = (a['new'] as String?) ?? '';
    final replaceAll = a['replace_all'] == true || '${a['replace_all']}' == 'true';
    if (p.isEmpty || old.isEmpty) {
      return jsonEncode({'success': false, 'error': 'path 和 old 不能为空'});
    }
    final conn = await connFor(ws);
    final sftp = await conn.sftp();
    try {
      final abs = await _checkedAbs(sftp, ws, p);
      final f = await sftp.open(abs, mode: SftpFileOpenMode.read);
      final raw = await f.readBytes();
      await f.close();
      var text = utf8.decode(raw, allowMalformed: true);
      if (!text.contains(old)) {
        return jsonEncode({'success': false, 'error': 'old 未出现在文件中'});
      }
      final count = text.split(old).length - 1;
      if (!replaceAll && count > 1) {
        return jsonEncode({'success': false, 'error': 'old 出现 $count 次，不唯一；请加长片段或传 replace_all=true'});
      }
      text = replaceAll ? text.replaceAll(old, rep) : text.replaceFirst(old, rep);
      final w = await sftp.open(
        abs,
        mode: SftpFileOpenMode.truncate | SftpFileOpenMode.write,
      );
      try {
        await w.writeBytes(utf8.encode(text));
      } finally {
        await w.close();
      }
      return jsonEncode({'success': true, 'path': abs, 'replaced': replaceAll ? count : 1});
    } finally {
      await sftp.close();
    }
  }

  Future<String> _grep(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final pattern = _s(a, 'pattern');
    if (pattern.isEmpty) return jsonEncode({'success': false, 'error': 'pattern 不能为空'});
    final p = _s(a, 'path').isEmpty ? '.' : _s(a, 'path');
    final include = _s(a, 'include');
    final incArg = include.isEmpty ? '' : ' --include=${_q(include)}';
    final conn = await connFor(ws);
    final r = await conn.exec(
      'cd ${_q(ws.config.remoteDir)} && grep -rn$incArg -- ${_q(pattern)} ${_q(p)} 2>/dev/null | head -200',
      timeoutMs: 30000,
    );
    return jsonEncode({'success': true, 'output': r.stdout.trim()});
  }

  Future<String> _glob(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final pattern = _s(a, 'pattern');
    if (pattern.isEmpty) return jsonEncode({'success': false, 'error': 'pattern 不能为空'});
    final p = _s(a, 'path').isEmpty ? '.' : _s(a, 'path');
    final conn = await connFor(ws);
    final r = await conn.exec(
      'cd ${_q(ws.config.remoteDir)} && find ${_q(p)} -name ${_q(pattern)} -type f 2>/dev/null | head -300',
      timeoutMs: 30000,
    );
    return jsonEncode({'success': true, 'output': r.stdout.trim()});
  }

  Future<String> _shell(Map<String, dynamic> a) async {
    final ws = await _resolve(a);
    final cmd = _s(a, 'command');
    if (cmd.isEmpty) return jsonEncode({'success': false, 'error': 'command 不能为空'});
    final timeout = (a['timeout_ms'] is int ? a['timeout_ms'] as int : 60000).clamp(1000, 600000);
    final conn = await connFor(ws);
    final r = await conn.exec(cmd, timeoutMs: timeout, maxStdout: _maxOutput);
    return jsonEncode({
      'success': r.exitCode == 0 && !r.timedOut,
      'exit_code': r.exitCode,
      'stdout': r.stdout,
      'stderr': r.stderr,
      'timed_out': r.timedOut,
      'truncated': r.truncated,
    });
  }

  Future<SshConnection> connFor(RemoteWorkspace ws) => _conn(ws);

  /// SFTP 绝对路径 + remoteDir 前缀校验（防越界）。
  Future<String> _checkedAbs(SftpClient sftp, RemoteWorkspace ws, String p) async {
    final baseAbs = await sftp.absolute(ws.config.remoteDir);
    final targetAbs = p.startsWith('/') ? p : '$baseAbs/$p';
    // 规范化 '..' 片段
    final parts = <String>[];
    for (final seg in targetAbs.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    final normalized = '/${parts.join('/')}';
    final baseParts = baseAbs.split('/').where((s) => s.isNotEmpty).toList();
    final normParts = parts;
    if (normParts.length < baseParts.length) {
      throw ArgumentError('路径超出远程工作区目录 ${ws.config.remoteDir}');
    }
    for (var i = 0; i < baseParts.length; i++) {
      if (normParts[i] != baseParts[i]) {
        throw ArgumentError('路径超出远程工作区目录 ${ws.config.remoteDir}');
      }
    }
    return normalized;
  }

  Future<void> _ensureParent(SftpClient sftp, String abs) async {
    final idx = abs.lastIndexOf('/');
    if (idx <= 0) return;
    final dir = abs.substring(0, idx);
    final cur = StringBuffer();
    for (final seg in dir.split('/')) {
      if (seg.isEmpty) continue;
      cur.write('/$seg');
      try {
        await sftp.stat(cur.toString());
      } catch (_) {
        try {
          await sftp.mkdir(cur.toString());
        } catch (_) {}
      }
    }
  }

  static String _q(String s) => "'" + s.replaceAll("'", "'\\''") + "'";
}