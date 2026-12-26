// AI 侧公共工作流工具（2026-12-26）。
// 对接 lib/data/workflow_api.dart → deploy/go-backend/workflow.go。
//
// 【设计】
//   三个工具按职责分组，避免在「MCP工具」开关页堆十几个条目：
//     · workflow_manage —— 建公共仓库 / 列仓库 / 确保自己分支 / 列分支
//     · workflow_files  —— 上传源码（文本或本地文件）/ 列文件树 / 读文件
//     · workflow_control —— 提交记录 / 快照创建·列表·一键恢复 / 工作流触发与 runs
//
// 【铁律】
//   · 工具内绝不含 GitHub token；鉴权走 BackendApi 的用户登录 token。
//   · 不传 repo 时后端自动锁定公共仓库 + 当前用户专属分支 user-<id>。
//   · 上传支持 local_path（从设备读取文件并 base64 编码，≤20MB），
//     相对路径按当前会话工作区解析。
import 'dart:convert';
import 'dart:io';

import '../data/workflow_api.dart';
import 'tool_types.dart';

class WorkflowToolSpecs {
  static const manage = ToolSpec(
    'workflow_manage',
    'Manage public GitHub workflow repositories and branches for the logged-in '
        'user. Each user gets an isolated branch user-<id> in the shared public '
        'repo. action=info|repo_create|repo_list|branch_ensure|branch_list. '
        'Requires app login (uses the user login token, never a GitHub token).',
    '{"type":"object","properties":{"action":{"type":"string","enum":'
        '["info","repo_create","repo_list","branch_ensure","branch_list"]},'
        '"name":{"type":"string","description":"repo name for repo_create, '
        'lowercase letters/digits/hyphens"}},"required":["action"]}',
  );

  static const files = ToolSpec(
    'workflow_files',
    'Upload source files or browse files on your own workflow branch. '
        'action=upload|list|read. For upload provide path plus content (text), '
        'content_b64 (base64), or local_path (a file on this device, auto '
        'base64 encoded, max 20MB). Relative local_path resolves inside the '
        'session workspace. Optional repo/branch target your own public repo; '
        'omit to use the shared repo + user-<id> branch.',
    '{"type":"object","properties":{"action":{"type":"string","enum":'
        '["upload","list","read"]},"path":{"type":"string","description":'
        '"target path in the branch, or file to read"},"content":{"type":"string"},'
        '"content_b64":{"type":"string"},"local_path":{"type":"string"},'
        '"message":{"type":"string","description":"commit message"},'
        '"repo":{"type":"string"},"branch":{"type":"string"}},'
        '"required":["action"]}',
  );

  static const control = ToolSpec(
    'workflow_control',
    'Control commits, snapshots and GitHub Actions on your own workflow branch. '
        'action=commits|snapshot_create|snapshot_list|snapshot_restore|'
        'workflow_list|dispatch|runs. snapshot_restore takes id or sha and '
        'auto-backs-up the current HEAD before restoring.',
    '{"type":"object","properties":{"action":{"type":"string","enum":'
        '["commits","snapshot_create","snapshot_list","snapshot_restore",'
        '"workflow_list","dispatch","runs"]},"name":{"type":"string"},'
        '"note":{"type":"string"},"id":{"type":"integer"},"sha":{"type":"string"},'
        '"workflow_id":{"type":"string"},"repo":{"type":"string"},'
        '"branch":{"type":"string"}},"required":["action"]}',
  );

  static const all = <ToolSpec>[manage, files, control];
}

class WorkflowToolHandler {
  WorkflowToolHandler({required this.api, required this.workspaceDir});

  final WorkflowApi api;
  final String workspaceDir;

  static const int _maxUploadBytes = 20 * 1024 * 1024;

  String _s(Map<String, dynamic> a, String key) =>
      (a[key] == null ? '' : '${a[key]}').trim();

  String? _opt(Map<String, dynamic> a, String key) {
    final v = _s(a, key);
    return v.isEmpty ? null : v;
  }

  String _resolveLocal(String p) {
    if (p.startsWith('/')) return p;
    return workspaceDir.isEmpty ? p : '$workspaceDir/$p';
  }

  Future<String> run(String name, Map<String, dynamic> a) async {
    try {
      switch (name) {
        case 'workflow_manage':
          return await _manage(a);
        case 'workflow_files':
          return await _files(a);
        case 'workflow_control':
          return await _control(a);
        default:
          return '错误：未知工作流工具 $name';
      }
    } catch (e) {
      return '工作流工具失败：$e';
    }
  }

  Future<String> _manage(Map<String, dynamic> a) async {
    final action = _s(a, 'action');
    switch (action) {
      case 'info':
        return jsonEncode(await api.info());
      case 'repo_create':
        final name = _s(a, 'name');
        if (name.isEmpty) return '错误：repo_create 需要 name 参数';
        return jsonEncode(await api.createRepo(name));
      case 'repo_list':
        return jsonEncode(await api.listRepos());
      case 'branch_ensure':
        return jsonEncode(await api.ensureBranch());
      case 'branch_list':
        return jsonEncode(await api.listBranches());
      default:
        return '错误：workflow_manage 的 action 只能是 '
            'info/repo_create/repo_list/branch_ensure/branch_list，收到「$action」';
    }
  }

  Future<String> _files(Map<String, dynamic> a) async {
    final action = _s(a, 'action');
    final repo = _opt(a, 'repo');
    final branch = _opt(a, 'branch');
    switch (action) {
      case 'list':
        return jsonEncode(await api.listFiles(repo: repo, branch: branch));
      case 'read':
        final path = _s(a, 'path');
        if (path.isEmpty) return '错误：read 需要 path 参数';
        return jsonEncode(
            await api.readFile(path, repo: repo, branch: branch));
      case 'upload':
        return await _upload(a, repo, branch);
      default:
        return '错误：workflow_files 的 action 只能是 upload/list/read，收到「$action」';
    }
  }

  Future<String> _upload(
    Map<String, dynamic> a,
    String? repo,
    String? branch,
  ) async {
    final path = _s(a, 'path');
    if (path.isEmpty) return '错误：upload 需要 path（分支里的目标路径）';
    String? content = _opt(a, 'content');
    String? contentB64 = _opt(a, 'content_b64');
    final localPath = _opt(a, 'local_path');

    if (localPath != null) {
      final f = File(_resolveLocal(localPath));
      if (!await f.exists()) return '错误：本地文件不存在：$localPath';
      final bytes = await f.readAsBytes();
      if (bytes.length > _maxUploadBytes) {
        return '错误：文件超过 20MB 上限（${bytes.length} 字节）';
      }
      contentB64 = base64Encode(bytes);
      content = null;
    } else if (content == null && contentB64 == null) {
      return '错误：upload 需要 content / content_b64 / local_path 三选一';
    }
    final res = await api.upload(
      path: path,
      content: content,
      contentB64: contentB64,
      message: _opt(a, 'message'),
      repo: repo,
      branch: branch,
    );
    return jsonEncode(res);
  }

  Future<String> _control(Map<String, dynamic> a) async {
    final action = _s(a, 'action');
    final repo = _opt(a, 'repo');
    final branch = _opt(a, 'branch');
    switch (action) {
      case 'commits':
        return jsonEncode(await api.commits(repo: repo, branch: branch));
      case 'snapshot_create':
        return jsonEncode(await api.snapshotCreate(
          name: _opt(a, 'name'),
          note: _opt(a, 'note'),
          repo: repo,
          branch: branch,
        ));
      case 'snapshot_list':
        return jsonEncode(
            await api.snapshotList(repo: repo, branch: branch));
      case 'snapshot_restore':
        final id = a['id'] is int
            ? a['id'] as int
            : int.tryParse(_s(a, 'id'));
        final sha = _opt(a, 'sha');
        if (id == null && sha == null) {
          return '错误：snapshot_restore 需要 id 或 sha';
        }
        return jsonEncode(await api.snapshotRestore(
          id: id,
          sha: sha,
          repo: repo,
          branch: branch,
        ));
      case 'workflow_list':
        return jsonEncode(
            await api.workflowList(repo: repo, branch: branch));
      case 'dispatch':
        return jsonEncode(await api.dispatch(
          workflowId: _opt(a, 'workflow_id'),
          repo: repo,
          branch: branch,
        ));
      case 'runs':
        return jsonEncode(await api.runs(repo: repo, branch: branch));
      default:
        return '错误：workflow_control 的 action 只能是 '
            'commits/snapshot_create/snapshot_list/snapshot_restore/'
            'workflow_list/dispatch/runs，收到「$action」';
    }
  }
}