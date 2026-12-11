// 账号 / 论坛 后端客户端。
//
// 【重要：本文件是照一代原版 Kotlin 代码抄的，不是照文档抄的】
//   主人明确说过：「文档很有可能过时，不要完全按文档的来看原版代码里面怎么接后台端」。
//   对照的一代源码：
//     app/src/main/java/com/agentpad/workspace/data/UserStore.kt   (243 行)
//     app/src/main/java/com/agentpad/workspace/data/ForumStore.kt  (185 行)
//
// 【原版与文档不一致的地方（以原版为准，这几条都已在代码里核对过）】
//   1. 注册 / 登录 **不传 client_app**
//      UserStore.kt:189 login 的 body 只有 username + password
//      UserStore.kt:229 registerWithCode 的 body 只有 username/email/code/password
//      文档 §2.2/§2.3 要求传，但线上实际不需要 —— 服务端不认这个字段。
//
//   2. 心跳是**双通道**：Authorization: Bearer 头 **+** body 里的 token
//      UserStore.kt:203-206 注释原文：
//        「Bearer header + body token 双通道（部分主机丢弃 Authorization 头）」
//      只发 header 在某些网关下会 401。
//
//   3. 论坛发帖的 action 是 "post"，不是文档写的 "new_post"
//      ForumStore.kt:147/151 → put("action", "post")
//
//   4. 论坛「我的身份」用 query 传 token，不是 header
//      ForumStore.kt:79 → GET /api/forum_list.php?scope=me&token=$token
//
//   5. 论坛列表/详情返回体是 { code, data: { boards: [...] } }
//      文档没写 data 里的键名，原版 ForumStore.kt:47-75 用的是
//      optJSONArray("boards") / ("posts") / ("post") / ("replies")。
//
// 【已废弃的东西（别再捡回来）】
//   一代 UserStore.kt:58-98 有一套 InfinityFree 免费主机的 JS 挑战处理
//   （/aes.js + toNumbers 三段 hex 做 AES-CBC 解出 __test cookie 再重试）。
//   主人已说明：「那套是以前用不起服务器的时候，用免费主机做后端的，
//   现在已经是 VPS 了」——所以这里**完全不实现**挑战处理。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 后端根地址（与一代 UserStore.BASE_URL 一致）。
const String kBackendBase = 'https://agentpad.ddns.ge';

/// 后端业务错误。
class ApiException implements Exception {
  ApiException(this.code, this.message);
  final int code;
  final String message;
  @override
  String toString() => message;
}

/// 当前登录用户。
class AccountUser {
  const AccountUser({
    required this.username,
    this.email = '',
    this.createdAt = '',
    this.avatar = '',
    this.clientApp = '',
    this.clientInfo,
  });

  final String username;
  final String email;
  final String createdAt;

  /// 头像 URL（二代新增，支持 gif/webp 动图，Flutter Image.network 原生逐帧）。
  final String avatar;
  final String clientApp;
  final Map<String, dynamic>? clientInfo;

  /// 头像绝对 URL（后端给的是 /api/uploads/... 相对路径）。
  String get avatarUrl {
    if (avatar.isEmpty) return '';
    if (avatar.startsWith('http')) return avatar;
    return '$kBackendBase$avatar';
  }

  static AccountUser fromJson(Map<String, dynamic> m) => AccountUser(
        username: (m['username'] as String?) ?? '',
        email: (m['email'] as String?) ?? '',
        createdAt: (m['created_at'] as String?) ?? '',
        avatar: (m['avatar'] as String?) ?? '',
        clientApp: (m['client_app'] as String?) ?? '',
        clientInfo: m['client_info'] is Map
            ? Map<String, dynamic>.from(m['client_info'] as Map)
            : null,
      );

  Map<String, dynamic> toJson() => {
        'username': username,
        'email': email,
        'created_at': createdAt,
        'avatar': avatar,
        'client_app': clientApp,
        if (clientInfo != null) 'client_info': clientInfo,
      };
}

/// 账号接口（对应一代 UserStore）。
class BackendApi {
  BackendApi({http.Client? client}) : _http = client ?? http.Client();

  final http.Client _http;

  static const _kToken = 'backend_token_v1';
  static const _kUser = 'backend_user_v1';

  String _token = '';
  AccountUser? _user;

  String get token => _token;
  AccountUser? get user => _user;
  bool get loggedIn => _token.isNotEmpty;

  // ---------------- 本地持久化 ----------------

  Future<void> restore() async {
    final sp = await SharedPreferences.getInstance();
    _token = sp.getString(_kToken) ?? '';
    final raw = sp.getString(_kUser);
    if (raw != null && raw.isNotEmpty) {
      try {
        final m = jsonDecode(raw);
        if (m is Map) _user = AccountUser.fromJson(Map<String, dynamic>.from(m));
      } catch (_) {}
    }
  }

  Future<void> _save(String token, AccountUser u) async {
    _token = token;
    _user = u;
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kToken, token);
    await sp.setString(_kUser, jsonEncode(u.toJson()));
  }

  /// 清本地登录态（一代 UserStore.logout 就是 prefs.clear()）。
  Future<void> logout() async {
    _token = '';
    _user = null;
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_kToken);
    await sp.remove(_kUser);
  }

  // ---------------- 网络层 ----------------

  Map<String, String> _headers({bool auth = false, bool json = false}) {
    final h = <String, String>{
      'Accept': '*/*',
      'Accept-Language': 'zh-CN,zh;q=0.9',
    };
    if (json) h['Content-Type'] = 'application/json; charset=utf-8';
    // 一代是 Bearer header；注意心跳还会额外在 body 里带一份
    if (auth && _token.isNotEmpty) h['Authorization'] = 'Bearer $_token';
    return h;
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$kBackendBase$path').replace(queryParameters: query);

  /// 统一解析：**同时**看 HTTP 状态码与 body 里的 code。
  ///
  /// 一代 parse() 只是 JSONObject(text)，然后各处自己判
  /// `code in 200..299 && resp.code == 200`。这里收拢成一处。
  Map<String, dynamic> _parse(http.Response r) {
    Map<String, dynamic>? body;
    try {
      final decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is Map) body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw ApiException(
        r.statusCode,
        '服务器返回异常，请稍后再试（HTTP ${r.statusCode}）',
      );
    }

    final bizCode = body?['code'] is int ? body!['code'] as int : r.statusCode;
    final msg = (body?['msg'] as String?) ??
        (body?['error'] as String?) ??
        '';

    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw ApiException(r.statusCode, msg.isEmpty ? 'HTTP ${r.statusCode}' : msg);
    }
    if (bizCode != 200) {
      throw ApiException(bizCode, msg.isEmpty ? '错误 $bizCode' : msg);
    }
    final data = body?['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload, {
    bool auth = false,
  }) async {
    final r = await _http.post(
      _uri(path),
      headers: _headers(auth: auth, json: true),
      body: jsonEncode(payload),
    );
    return _parse(r);
  }

  Future<Map<String, dynamic>> _get(
    String path, {
    Map<String, String>? query,
    bool auth = false,
  }) async {
    final r = await _http.get(_uri(path, query), headers: _headers(auth: auth));
    return _parse(r);
  }

  /// multipart 表单（可带一个附件）。照一代 ForumStore.sendMultipart:64。
  ///
  /// 【要点】
  ///   · token 作为 form 字段传（服务端从 form 里读），同时保留 Bearer 头
  ///   · 附件字段名固定 "attach"
  ///   · 50MB 客户端预检（超限直接抛，不发请求）
  Future<void> postMultipart(
    String path,
    Map<String, String> fields, {
    String? attachPath,
    String? attachName,
  }) async {
    final uri = _uri(path);
    final req = http.MultipartRequest('POST', uri)
      ..fields.addAll(fields)
      ..headers.addAll(_headers(auth: true));

    if (attachPath != null) {
      final f = File(attachPath);
      if (!f.existsSync()) throw ApiException(400, '附件文件不存在');
      if (f.lengthSync() > 50 * 1048576) {
        throw ApiException(400, '附件超过 50MB 上限');
      }
      final stream = http.ByteStream(f.openRead());
      final size = f.lengthSync();
      req.files.add(http.MultipartFile(
        'attach',
        stream,
        size,
        filename: (attachName ?? f.uri.pathSegments.last)
            .replaceAll(RegExp(r'[/\\]'), '_'),
      ));
    }

    final streamed =
        await _http.send(req).timeout(const Duration(minutes: 5));
    final r = await http.Response.fromStream(streamed);
    _parse(r);
  }

  // ---------------- 业务 ----------------

  /// 发注册验证码。一代 sendCode:220。
  Future<void> sendCode(String email) async {
    await _post('/api/send_code.php', {'email': email.trim()});
  }

  /// 注册（注册即登录）。一代 registerWithCode:229 —— **不传 client_app**。
  Future<AccountUser> register({
    required String username,
    required String email,
    required String code,
    required String password,
  }) async {
    final data = await _post('/api/register.php', {
      'username': username.trim(),
      'email': email.trim(),
      'code': code.trim(),
      'password': password,
    });
    return _accept(data, username.trim());
  }

  /// 登录。一代 login:188 —— body 只有 username + password。
  Future<AccountUser> login({
    required String username,
    required String password,
  }) async {
    final data = await _post('/api/login.php', {
      'username': username.trim(),
      'password': password,
    });
    return _accept(data, username.trim());
  }

  Future<AccountUser> _accept(
    Map<String, dynamic> data,
    String fallbackName,
  ) async {
    final t = (data['token'] as String?) ?? '';
    if (t.isEmpty) throw ApiException(500, '服务端没有返回 token');
    final u = AccountUser(
      username: (data['username'] as String?) ?? fallbackName,
    );
    await _save(t, u);
    return u;
  }

  /// 当前用户信息。一代没有单独的 me()，
  /// 但文档 /api/me.php 是实测可用的，保留作为「校验 token 是否还有效」。
  Future<AccountUser> me() async {
    try {
      final data = await _get('/api/me.php', auth: true);
      final u = AccountUser.fromJson(data);
      await _save(_token, u);
      return u;
    } on ApiException catch (e) {
      if (e.code == 401 || e.code == 403) await logout();
      rethrow;
    }
  }

  /// 【二代新增】上传头像（支持 gif/webp 动图，服务端原样保存）。
  /// 返回头像相对 URL（如 /api/uploads/avatars/3.gif）。
  Future<String> uploadAvatar(String filePath) async {
    final f = File(filePath);
    if (!await f.exists()) throw ApiException(400, '头像文件不存在');
    if (await f.length() > 5 * 1048576) {
      throw ApiException(400, '头像不能超过 5MB');
    }
    final req = http.MultipartRequest('POST', _uri('/api/avatar_upload.php'))
      ..headers.addAll(_headers(auth: true));
    req.files.add(await http.MultipartFile.fromPath('avatar', f.path));
    final streamed = await _http.send(req).timeout(const Duration(minutes: 2));
    final data = _parse(await http.Response.fromStream(streamed));
    return (data['avatar'] as String?) ?? '';
  }

  /// 【二代新增】上报二代能力参数（一代没有这些接口）。
  /// 服务端记在 users.client_info，论坛/后台可显示二代徽标。
  Future<void> reportClientInfo({
    String client = 'workspace2',
    String version = '1.0.0+101',
    String platform = 'android',
    List<String> capabilities = const [
      'avatar', 'animated_avatar', 'memory', 'multi_terminal', 'mcp', 'markdown_rust',
    ],
  }) async {
    await _post('/api/client_info.php', {
      'client': client,
      'version': version,
      'platform': platform,
      'capabilities': capabilities,
      'token': _token,
    }, auth: true);
  }

  /// 心跳：**Bearer 头 + body token 双通道**（一代 heartbeat:203）。
  /// 返回 24h 活跃数；token 失效会自动登出。
  Future<int> heartbeat() async {
    try {
      final data = await _post(
        '/api/heartbeat.php',
        {'token': _token},
        auth: true,
      );
      final v = data['active_count'];
      if (v is int) return v;
      return int.tryParse('$v') ?? 0;
    } on ApiException catch (e) {
      if (e.code == 401 || e.code == 403) await logout();
      rethrow;
    }
  }
}

// ============================================================
// 论坛
// ============================================================

class ForumBoard {
  const ForumBoard({
    required this.id,
    required this.name,
    this.description = '',
  });

  final int id;
  final String name;
  final String description;

  static ForumBoard fromJson(Map<String, dynamic> m) => ForumBoard(
        id: _asInt(m['id']),
        name: (m['name'] as String?) ?? (m['title'] as String?) ?? '未命名',
        description: (m['description'] as String?) ?? (m['desc'] as String?) ?? '',
      );
}

class ForumPost {
  const ForumPost({
    required this.id,
    required this.title,
    this.author = '',
    this.content = '',
    this.boardId = 0,
    this.boardName = '',
    this.createdAt = '',
    this.replyCount = 0,
    this.viewCount = 0,
    this.pinned = false,
    this.essence = false,
    this.attachName = '',
    this.attachSizeText = '',
    this.authorAvatar = '',
    this.replies = const [],
  });

  final int id;
  final String title;
  final String author;

  /// 作者头像 URL（论坛列表/详情都带，支持动图）。
  final String authorAvatar;

  String get authorAvatarUrl {
    if (authorAvatar.isEmpty) return '';
    if (authorAvatar.startsWith('http')) return authorAvatar;
    return '$kBackendBase$authorAvatar';
  }
  final String content;
  final int boardId;
  final String boardName;
  final String createdAt;
  final int replyCount;

  /// 浏览数（一代 ForumPage.kt 读的就是 view_count）。
  final int viewCount;

  /// 置顶（一代 is_pinned）。
  final bool pinned;

  /// 加精（一代 is_essence）。
  final bool essence;

  /// 附件名与大小文案（一代 attach_name / attach_size_text）。
  final String attachName;
  final String attachSizeText;

  final List<ForumReply> replies;

  static ForumPost fromJson(Map<String, dynamic> m) {
    final rawReplies = m['replies'];
    final replies = <ForumReply>[];
    if (rawReplies is List) {
      for (final e in rawReplies) {
        if (e is Map) {
          replies.add(ForumReply.fromJson(Map<String, dynamic>.from(e)));
        }
      }
    }
    return ForumPost(
      id: _asInt(m['id']),
      title: (m['title'] as String?) ?? '',
      author: (m['author'] as String?) ?? (m['username'] as String?) ?? '',
      content: (m['content'] as String?) ?? '',
      boardId: _asInt(m['board_id']),
      boardName: (m['board_name'] as String?) ?? '',
      createdAt: (m['created_at'] as String?) ?? '',
      replyCount: _asInt(m['reply_count']),
      viewCount: _asInt(m['view_count']),
      pinned: _asInt(m['is_pinned']) == 1,
      essence: _asInt(m['is_essence']) == 1,
      attachName: (m['attach_name'] as String?) ?? '',
      attachSizeText: (m['attach_size_text'] as String?) ?? '',
      authorAvatar: (m['author_avatar'] as String?) ?? '',
      replies: replies,
    );
  }
}

class ForumReply {
  const ForumReply({
    required this.id,
    this.author = '',
    this.content = '',
    this.createdAt = '',
    this.attachName = '',
    this.attachSizeText = '',
    this.authorAvatar = '',
  });

  final int id;
  final String author;
  final String content;
  final String createdAt;

  /// 回帖附件（一代 reply 也有 attach_name / attach_size_text）。
  final String attachName;
  final String attachSizeText;

  /// 回帖作者头像（支持动图）。
  final String authorAvatar;

  String get authorAvatarUrl {
    if (authorAvatar.isEmpty) return '';
    if (authorAvatar.startsWith('http')) return authorAvatar;
    return '$kBackendBase$authorAvatar';
  }

  static ForumReply fromJson(Map<String, dynamic> m) => ForumReply(
        id: _asInt(m['id']),
        author: (m['author'] as String?) ?? (m['username'] as String?) ?? '',
        content: (m['content'] as String?) ?? '',
        createdAt: (m['created_at'] as String?) ?? '',
        attachName: (m['attach_name'] as String?) ?? '',
        attachSizeText: (m['attach_size_text'] as String?) ?? '',
        authorAvatar: (m['author_avatar'] as String?) ?? '',
      );
}

/// 论坛接口（对应一代 ForumStore）。
class ForumApi {
  ForumApi(this._api);

  final BackendApi _api;

  /// 板块列表。一代 ForumStore.boards:47 → scope=boards。
  Future<List<ForumBoard>> boards() async {
    final data = await _api._get(
      '/api/forum_list.php',
      query: {'scope': 'boards'},
    );
    return _list(data, 'boards', ForumBoard.fromJson);
  }

  /// 帖子列表。一代 posts:55 → scope=posts（可选 board_id）。
  Future<List<ForumPost>> posts({int? boardId}) async {
    final q = <String, String>{'scope': 'posts'};
    if (boardId != null && boardId > 0) q['board_id'] = '$boardId';
    final data = await _api._get('/api/forum_list.php', query: q);
    return _list(data, 'posts', ForumPost.fromJson);
  }

  /// 帖子详情 + 回复。一代 postDetail:65 → scope=post&id=N。
  ///
  /// 返回体：data 里有 post 对象，replies 可能是同级的数组。
  Future<ForumPost> postDetail(int id) async {
    final data = await _api._get(
      '/api/forum_list.php',
      query: {'scope': 'post', 'id': '$id'},
    );
    final raw = data['post'];
    final map = raw is Map ? Map<String, dynamic>.from(raw) : data;

    // replies 可能在 data.replies，也可能在 post 里
    if (!map.containsKey('replies') && data['replies'] is List) {
      map['replies'] = data['replies'];
    }
    return ForumPost.fromJson(map);
  }

  /// 我的论坛身份。一代 myRole:79 → **query 传 token**，不是 header。
  Future<int> myRole() async {
    final data = await _api._get(
      '/api/forum_list.php',
      query: {'scope': 'me', 'token': _api.token},
    );
    // ⚠ 一代 ForumStore.kt:83 读的是 data.forum_role，不是 role。
    //   读错字段会永远返回 0（普通用户），版主/管理员功能全部失效。
    return _asInt(data['forum_role']);
  }

  /// 发帖。一代 createPost:144 → action = "post"（不是 new_post）。
  /// [attachPath] 非空时走 multipart（一代 sendMultipart 路线）。
  Future<void> createPost({
    required int boardId,
    required String title,
    required String content,
    String? attachPath,
    String? attachName,
  }) async {
    if (attachPath != null) {
      // multipart 路线：token 也作为 form 字段（一代 sendMultipart 的做法）
      await _api.postMultipart(
        '/api/forum_action.php',
        {
          'action': 'post',
          'board_id': '$boardId',
          'title': title,
          'content': content,
          'token': _api.token,
        },
        attachPath: attachPath,
        attachName: attachName,
      );
      return;
    }
    await _api._post(
      '/api/forum_action.php',
      {
        'action': 'post',
        'board_id': boardId,
        'title': title,
        'content': content,
        'token': _api.token,
      },
      auth: true,
    );
  }

  /// 回帖。一代 reply:161。同样支持附件。
  Future<void> reply({
    required int postId,
    required String content,
    String? attachPath,
    String? attachName,
  }) async {
    if (attachPath != null) {
      await _api.postMultipart(
        '/api/forum_action.php',
        {
          'action': 'reply',
          'post_id': '$postId',
          'content': content,
          'token': _api.token,
        },
        attachPath: attachPath,
        attachName: attachName,
      );
      return;
    }
    await _api._post(
      '/api/forum_action.php',
      {
        'action': 'reply',
        'post_id': postId,
        'content': content,
        'token': _api.token,
      },
      auth: true,
    );
  }

  /// 通用动作（删帖/置顶/加精）。一代 action:178。
  /// idName 一般是 "post_id"；value 用于置顶/加精的 0/1。
  Future<void> action(
    String action, {
    String idName = 'post_id',
    required int id,
    int? value,
  }) async {
    final payload = <String, dynamic>{
      'action': action,
      idName: id,
      'token': _api.token,
    };
    if (value != null) payload['value'] = value;
    await _api._post('/api/forum_action.php', payload, auth: true);
  }

  // ---------------- 管理员便捷封装 ----------------
  //
  // 【action 名逐字来自一代 ForumPage.kt:166-191】
  //   delete_post  {post_id}
  //   pin          {post_id, value:0|1}
  //   essence      {post_id, value:0|1}
  //   delete_reply {reply_id}
  //
  // 【为什么主人用管理员号登上去也没用】
  //   之前 UI 完全没发这些请求 —— 详情页连「置顶/加精/删除」按钮都不存在。
  //   后端认 token 查 forum_role，但前端从不调用，所以永远无效。

  Future<void> deletePost(int postId) =>
      action('delete_post', idName: 'post_id', id: postId);

  Future<void> pinPost(int postId, bool pin) =>
      action('pin', idName: 'post_id', id: postId, value: pin ? 1 : 0);

  Future<void> essencePost(int postId, bool essence) => action(
        'essence',
        idName: 'post_id',
        id: postId,
        value: essence ? 1 : 0,
      );

  Future<void> deleteReply(int replyId) =>
      action('delete_reply', idName: 'reply_id', id: replyId);

  // ---------------- 附件下载 ----------------
  //
  // 【接口规格照一代 ForumPage.kt:662 downloadAttach】
  //   GET /api/forum_download.php?id=N&kind=post|reply
  //   一代是丢系统浏览器打开。Flutter 端用 url_launcher 走外部
  //   浏览器/下载器，行为一致 —— 系统下载器自己处理文件名和存储位置。

  /// 帖子附件的下载 URL。
  String postDownloadUrl(int postId) =>
      '$kBackendBase/api/forum_download.php?id=$postId&kind=post';

  /// 回帖附件的下载 URL。
  String replyDownloadUrl(int replyId) =>
      '$kBackendBase/api/forum_download.php?id=$replyId&kind=reply';

  // ---------------- 工具 ----------------

  /// 从 data 里取数组并映射。兼容几种可能的键名与直接返回数组的情况。
  static List<T> _list<T>(
    Map<String, dynamic> data,
    String key,
    T Function(Map<String, dynamic>) map,
  ) {
    final raw = data[key] ?? data['list'] ?? data['items'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => map(Map<String, dynamic>.from(e)))
        .toList();
  }
}

/// 钱包与卡密（对应一代 WalletStore.kt）。
///
/// 【接口逐字来自一代源码】
///   GET  /kami/api/wallet   Bearer token → data{balance,total}
///   POST /kami/api/redeem   {card, token} → data{denom,balance}
///
/// 【为什么兑换要 body 传 token】
///   一代注释写得很清楚：服务端 handleRedeem 从 body 读 token，
///   **不读 Authorization 头**。所以兑换那次必须把 token 放进 body，
///   否则服务端拿不到人，一定失败。
class WalletApi {
  WalletApi(this._api);

  final BackendApi _api;

  /// 查询余额。一代失败抛 IllegalStateException，这里统一抛 ApiException。
  Future<WalletInfo> wallet() async {
    final data = await _api._get('/kami/api/wallet', auth: true);
    return WalletInfo(
      balance: _asDouble(data['balance']),
      total: _asDouble(data['total']),
    );
  }

  /// 兑换卡密。返回兑换后余额。
  Future<WalletInfo> redeem(String card) async {
    final data = await _api._post(
      '/kami/api/redeem',
      {'card': card.trim(), 'token': _api.token},
      // 一代这次请求连 Bearer 都不带（bearer 传 null），token 只走 body
      auth: false,
    );
    return WalletInfo(
      balance: _asDouble(data['balance']),
      total: 0,
    );
  }
}

/// 钱包数据（一代 data class Wallet(balance, total)）。
class WalletInfo {
  const WalletInfo({required this.balance, required this.total});

  final double balance;

  /// 累计充值。redeem 返回里没有这个字段，一代也填 0.0。
  final double total;
}

/// 后端经常把小数写成字符串，统一转换。
double _asDouble(Object? v) {
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse('${v ?? ''}') ?? 0.0;
}

/// 后端经常把数字写成字符串，统一转换。
int _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse('${v ?? ''}') ?? 0;
}

// ============================================================
// 插件市场（v2 API，照一代 插件市场API文档.md）
// ============================================================
//
// 【接口清单】基础地址 $kBackendBase，业务错误一律 HTTP 200 + body.code。
//   GET  /api/plugins          列表（v1，≤100）
//   GET  /api/plugins/search   搜索 + 分页（v2）
//   GET  /api/plugins/detail   详情
//   GET  /api/plugins/mine     我的插件（token）
//   POST /api/plugins/upload   上传（token，multipart，≤20MB，免审核）
//   POST /api/plugins/update   更新（token）
//   POST /api/plugins/delete   下架（token）
//   GET  /api/plugins/download?id=N   下载流（下载量+1）
//
// 【为什么复用 BackendApi 的私有方法】同文件 = 同一 Dart library，
//   _http/_uri/_headers/_parse/token 都可直接访问，token 只有一份。
// 【为什么下载只给 URL 不自己读流】一代也是丢系统浏览器/下载器，
//   用 url_launcher 打开即可，系统自己处理文件名与存储位置。

/// 市场里的一个插件（对应后端 apps 表 kind='plugin'）。
class MarketPluginInfo {
  const MarketPluginInfo({
    required this.id,
    required this.name,
    this.description = '',
    this.author = '',
    this.downloads = 0,
    this.sizeBytes = 0,
    this.version = '',
    this.images = const [],
    this.createdAt = '',
    this.downloadUrl = '',
    this.status = 1,
  });

  final int id;
  final String name;
  final String description;
  final String author;
  final int downloads;
  final int sizeBytes;
  final String version;
  final List<String> images;
  final String createdAt;
  final String downloadUrl;
  final int status;

  static MarketPluginInfo fromJson(Map<String, dynamic> m) {
    final rawImages = m['images'];
    final images = <String>[];
    if (rawImages is List) {
      for (final e in rawImages) images.add('$e');
    } else if (rawImages is String && rawImages.isNotEmpty) {
      // mine 接口 images 可能是逗号分隔字符串
      images.addAll(rawImages.split(',').where((s) => s.isNotEmpty));
    }
    final size = m['size_bytes'] ?? m['apk_size'] ?? 0;
    return MarketPluginInfo(
      id: _asInt(m['id']),
      // 后端同时给 app_name / name，优先 name
      name: (m['name'] as String?) ?? (m['app_name'] as String?) ?? '未命名',
      description: (m['description'] as String?) ?? '',
      author: (m['author'] as String?) ?? '',
      downloads: _asInt(m['downloads']),
      sizeBytes: size is int ? size : int.tryParse('$size') ?? 0,
      version: (m['version'] as String?) ?? '',
      images: images,
      createdAt: (m['created_at'] as String?) ?? '',
      downloadUrl: (m['download_url'] as String?) ?? '',
      status: _asInt(m['status']),
    );
  }
}

/// 市场搜索结果（列表 + 分页信息）。
class MarketSearchResult {
  const MarketSearchResult({
    required this.list,
    required this.total,
    required this.hasMore,
  });
  final List<MarketPluginInfo> list;
  final int total;
  final bool hasMore;
}

class MarketApi {
  MarketApi(this._api);

  final BackendApi _api;

  List<MarketPluginInfo> _listOf(Map<String, dynamic> data) {
    final raw = data['list'] ?? data['plugins'] ?? data['items'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => MarketPluginInfo.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 列表（v1，最多 100 条）。
  Future<List<MarketPluginInfo>> plugins() async {
    final data = await _api._get('/api/plugins');
    return _listOf(data);
  }

  /// 搜索 + 分页（v2）。
  Future<MarketSearchResult> search({
    String q = '',
    String author = '',
    String sort = 'newest',
    int page = 1,
    int pageSize = 20,
  }) async {
    final query = <String, String>{
      'sort': sort,
      'page': '$page',
      'page_size': '$pageSize',
    };
    if (q.isNotEmpty) query['q'] = q;
    if (author.isNotEmpty) query['author'] = author;
    final data = await _api._get('/api/plugins/search', query: query);
    return MarketSearchResult(
      list: _listOf(data),
      total: _asInt(data['total']),
      hasMore: data['has_more'] == true ||
          data['has_more'] is int && (data['has_more'] as int) == 1,
    );
  }

  /// 详情。
  Future<MarketPluginInfo> detail(int id) async {
    final data = await _api._get(
      '/api/plugins/detail',
      query: {'id': '$id'},
    );
    final raw = data['plugin'] ?? data['detail'] ?? data;
    if (raw is! Map) throw ApiException(404, '插件不存在');
    return MarketPluginInfo.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 我的插件（含已下架）。
  Future<List<MarketPluginInfo>> mine() async {
    final data = await _api._get('/api/plugins/mine', auth: true);
    return _listOf(data);
  }

  /// 下载直链（交给系统浏览器/下载器）。
  String downloadUrl(int id) =>
      '$kBackendBase/api/plugins/download?id=$id';

  /// 上传插件（multipart，字段名 plugin_name/description/plugin，token 双通道）。
  Future<void> upload({
    required String name,
    required String description,
    required String filePath,
  }) async {
    final f = File(filePath);
    if (!await f.exists()) throw ApiException(400, '插件包不存在');
    if (await f.length() > 20971520) {
      throw ApiException(400, '插件包不能超过 20MB');
    }
    final req = http.MultipartRequest(
      'POST',
      _api._uri('/api/plugins/upload'),
    )
      ..fields.addAll({
        'plugin_name': name.trim(),
        'description': description.trim(),
        'token': _api.token,
      })
      ..headers.addAll(_api._headers(auth: true));
    req.files.add(
      await http.MultipartFile.fromPath('plugin', f.path),
    );
    final streamed = await _api._http.send(req).timeout(
          const Duration(minutes: 5),
        );
    _api._parse(await http.Response.fromStream(streamed));
  }

  /// 更新文字信息（不换包，保留下载量）。
  Future<void> updateInfo(int id, {String? name, String? description}) async {
    final payload = <String, dynamic>{
      'id': id,
      'token': _api.token,
    };
    if (name != null) payload['plugin_name'] = name;
    if (description != null) payload['description'] = description;
    await _api._post('/api/plugins/update', payload, auth: true);
  }

  /// 下架（软删除，status=9）。
  Future<void> remove(int id) async {
    await _api._post(
      '/api/plugins/delete',
      {'id': id, 'token': _api.token},
      auth: true,
    );
  }
}