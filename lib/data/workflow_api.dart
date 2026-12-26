// 公共工作流后端客户端（2026-12-26）。
// 对接 deploy/go-backend/workflow.go 的 8 个 /api/wf_*.php 接口。
// token 只从 BackendApi 读（用户登录态），GitHub token 始终留在服务器。
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'backend_api.dart' show ApiException, BackendApi, kBackendBase;

class WorkflowApi {
  WorkflowApi(this._api, {http.Client? client})
      : _http = client ?? http.Client();

  final BackendApi _api;
  final http.Client _http;

  Future<Map<String, dynamic>> _call(
    String path,
    Map<String, String> params,
  ) async {
    final token = _api.token;
    if (token.isEmpty) {
      throw ApiException(401, '未登录，公共工作流需要先登录');
    }
    final r = await _http.post(
      Uri.parse('$kBackendBase$path'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
        'Accept': '*/*',
      },
      body: {'token': token, ...params},
    );
    Map<String, dynamic>? body;
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map) body = Map<String, dynamic>.from(d);
    } catch (_) {
      throw ApiException(r.statusCode, '工作流服务返回异常（HTTP ${r.statusCode}）');
    }
    final code = body?['code'] is int ? body!['code'] as int : r.statusCode;
    final msg = (body?['msg'] as String?) ?? '';
    if (r.statusCode < 200 || r.statusCode >= 300 || code != 200) {
      throw ApiException(code, msg.isEmpty ? 'HTTP ${r.statusCode}' : msg);
    }
    final data = body?['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Map<String, String> _scope(String? repo, String? branch) => {
        if (repo != null && repo.isNotEmpty) 'repo': repo,
        if (branch != null && branch.isNotEmpty) 'branch': branch,
      };

  Future<Map<String, dynamic>> info() => _call('/api/wf_info.php', {});

  Future<Map<String, dynamic>> createRepo(String name) =>
      _call('/api/wf_repo.php', {'action': 'create', 'name': name});
  Future<Map<String, dynamic>> listRepos() =>
      _call('/api/wf_repo.php', {'action': 'list'});

  Future<Map<String, dynamic>> ensureBranch() =>
      _call('/api/wf_branch.php', {'action': 'ensure'});
  Future<Map<String, dynamic>> listBranches() =>
      _call('/api/wf_branch.php', {'action': 'list'});

  Future<Map<String, dynamic>> upload({
    required String path,
    String? content,
    String? contentB64,
    String? message,
    String? repo,
    String? branch,
  }) =>
      _call('/api/wf_upload.php', {
        'path': path,
        if (content != null) 'content': content,
        if (contentB64 != null) 'content_b64': contentB64,
        if (message != null && message.isNotEmpty) 'message': message,
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> listFiles({String? repo, String? branch}) =>
      _call('/api/wf_files.php', {'action': 'list', ..._scope(repo, branch)});

  Future<Map<String, dynamic>> readFile(
    String path, {
    String? repo,
    String? branch,
  }) =>
      _call('/api/wf_files.php', {
        'action': 'read',
        'path': path,
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> commits({String? repo, String? branch}) =>
      _call('/api/wf_commits.php', _scope(repo, branch));

  Future<Map<String, dynamic>> snapshotCreate({
    String? name,
    String? note,
    String? repo,
    String? branch,
  }) =>
      _call('/api/wf_snapshot.php', {
        'action': 'create',
        if (name != null && name.isNotEmpty) 'name': name,
        if (note != null && note.isNotEmpty) 'note': note,
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> snapshotList({String? repo, String? branch}) =>
      _call('/api/wf_snapshot.php', {
        'action': 'list',
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> snapshotRestore({
    String? sha,
    int? id,
    String? repo,
    String? branch,
  }) =>
      _call('/api/wf_snapshot.php', {
        'action': 'restore',
        if (sha != null && sha.isNotEmpty) 'sha': sha,
        if (id != null) 'id': '$id',
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> workflowList({String? repo, String? branch}) =>
      _call('/api/wf_workflow.php', {
        'action': 'list',
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> dispatch({
    String? workflowId,
    String? repo,
    String? branch,
  }) =>
      _call('/api/wf_workflow.php', {
        'action': 'dispatch',
        if (workflowId != null && workflowId.isNotEmpty)
          'workflow_id': workflowId,
        ..._scope(repo, branch),
      });

  Future<Map<String, dynamic>> runs({String? repo, String? branch}) =>
      _call('/api/wf_workflow.php', {
        'action': 'runs',
        ..._scope(repo, branch),
      });
}