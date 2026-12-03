// FeijipanParser —— 小飞机网盘分享链接 → 真实下载直链 解析器（Dart 移植）。
//
// 【2026-12-04 关键修正：必须带 Accept-Encoding】
//   实测（同一个 shareId wNfLrhhP）：
//     不带 Accept-Encoding  → {"code":200,"total":0,"list":[]}   ← 空！
//     带 gzip, deflate      → {"code":200,"total":1,"list":[{...4 files}]}
//   服务端靠这个头判断「是不是真浏览器」，不带就静默返回空列表
//   （不是报错，是 code=200 + 空数组，最难查的那种）。
//   一代 Kotlin HEADER0 里本来就有这一行，Dart 移植时被删掉了 —— 这里补回。
//
//   【dart:io 的解压问题怎么解决】
//   手动设 Accept-Encoding 后 dart:io 不再自动解压，所以响应可能是
//   gzip(1f 8b) / zlib(0x78 xx) 二进制 —— _raw() 里已按魔数手动兜底。
// ============================================================
//
// 【一代真源】com.agentpad.workspace.ai.FeijipanParser.kt
//   严格对照 NFD (netdisk-fast-download) FjTool.java 的实现：
//   - API 域名：api.feijipan.com（旧 feejii.com 会被风控静默返回空列表！）
//   - 加密：AES-128-ECB，密钥 "dingHao-disk-app"，PKCS5/7，hex 大写
//   - 流程：1) VIP 预热（裸 POST，无 header，UUID 三步必须同一个）
//          2) recommend/list（Chrome/131 header + Content-Length:0）
//          3) file/redirect（Edge/135 header，禁止自动跟随 302，
//             Location 头即直链）
//   - downloadId = enc("fileId|userId")，userId 可为 null（"null" 字符串
//     由服务端容错）
//   - timestamp 与 auth 必须用同一个毫秒时间戳
//
// 【依赖】package:encrypt（AES）。pubspec 已加 encrypt: ^5.0.3。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:encrypt/encrypt.dart' as enc_lib;

class FeijipanParser {
  FeijipanParser();

  static const String _aesKey = 'dingHao-disk-app';
  static const String _api = 'https://api.feijipan.com/ws';

  /// header0：JSON API 用（recommend/list 等）。
  ///   【Accept-Encoding 是必须的，别删】实测不带它 → 服务端返回
  ///   code:200 + total:0 + list:[]（假装分享里没文件），带上就正常。
  ///   代价是 dart:io 不再自动解压，_raw() 里按 gzip/zlib 魔数手动解。
  static const Map<String, String> _header0 = {
    'Accept-Encoding': 'gzip, deflate',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Cache-Control': 'no-cache',
    'Connection': 'keep-alive',
    'Content-Length': '0',
    'DNT': '1',
    'Pragma': 'no-cache',
    'Referer': 'https://www.feijipan.com/',
    'Sec-Fetch-Dest': 'empty',
    'Sec-Fetch-Mode': 'cors',
    'Sec-Fetch-Site': 'cross-site',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'sec-ch-ua': '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"',
    'sec-ch-ua-mobile': '?0',
    'sec-ch-ua-platform': '"Windows"',
  };

  /// 文档头：file/redirect 下载请求用（注意 Referer 是 feijix！）。
  static const Map<String, String> _headerDoc = {
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Cache-Control': 'no-cache',
    'Connection': 'keep-alive',
    'DNT': '1',
    'Pragma': 'no-cache',
    'Referer': 'https://www.feijix.com/',
    'Sec-Fetch-Dest': 'document',
    'Sec-Fetch-Mode': 'navigate',
    'Sec-Fetch-Site': 'cross-site',
    'Sec-Fetch-User': '?1',
    'Upgrade-Insecure-Requests': '1',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36 Edg/135.0.0.0',
    'sec-ch-ua': '"Microsoft Edge";v="135", "Not-A.Brand";v="8", "Chromium";v="135"',
    'sec-ch-ua-mobile': '?0',
    'sec-ch-ua-platform': '"Windows"',
  };

  /// 分享内一个文件。
  /// [size] 网盘上报的字节数；解析失败为 -1。
  Future<List<FjFile>> listFiles(String shareUrl) async {
    final shareKey = shareUrl.trim().replaceAll(RegExp(r'/+$'), '').split('/').last;
    final uuid = _fjUuid();
    final now = DateTime.now().millisecondsSinceEpoch;
    final ts = _enc('$now');

    // ① VIP 预热：裸请求（无 header），uuid 固定
    try {
      await _raw('$_api/buy/vip/list?devType=6&devModel=Chrome'
          '&uuid=$uuid&extra=2&timestamp=$ts', null);
    } catch (_) {
      // 预热失败不阻塞主流程（照一代 runCatching）
    }

    // ② recommend/list
    final body = await _raw(
      '$_api/recommend/list?devType=6&devModel=Chrome&uuid=$uuid'
      '&extra=2&timestamp=$ts&shareId=$shareKey&type=0&offset=1&limit=60',
      _header0,
    );
    final Map<String, dynamic> json;
    try {
      json = (jsonDecode(body) as Map).cast<String, dynamic>();
    } catch (_) {
      throw FeijipanException('recommend/list 返回非 JSON（可能被风控）');
    }
    if (json['code'] != 200) {
      throw FeijipanException('recommend/list 异常: ${json['msg']}');
    }

    final out = <FjFile>[];
    final list = (json['list'] as List?) ?? const [];
    for (final item in list) {
      if (item is! Map) continue;
      final m = item.cast<String, dynamic>();
      final userId =
          (m['userId'] == null) ? 'null' : '${m['userId']}';
      final topFid = '${m['fileIds'] ?? ''}';
      if (topFid.isNotEmpty) {
        out.add(FjFile(
          fileId: topFid,
          userId: userId,
          name: '${m['fileName'] ?? ''}',
          size: (m['fileSize'] is int) ? m['fileSize'] as int : -1,
        ));
      }
      final files = (m['fileList'] as List?) ?? const [];
      for (final f in files) {
        if (f is! Map) continue;
        final fm = f.cast<String, dynamic>();
        if ((fm['fileType'] ?? 1) == 2) continue; // 目录跳过
        final fid = '${fm['fileId'] ?? fm['fileIds'] ?? ''}';
        if (fid.isEmpty) continue;
        out.add(FjFile(
          fileId: fid,
          userId: userId,
          name: '${fm['fileName'] ?? ''}',
          size: (fm['fileSize'] is int) ? fm['fileSize'] as int : -1,
        ));
      }
    }
    return out;
  }

  /// 解析直链：file/redirect → 手动读 302 的 Location。
  /// 返回 JSON 字符串 {url, name, fileId}（照一代返回格式）。
  Future<String> resolveFile(
    String shareKey,
    String fileId, {
    String userId = 'null',
    String name = '',
  }) async {
    final uuid = _fjUuid();
    final now = DateTime.now().millisecondsSinceEpoch.toString();
    final ts2 = _enc(now);
    final downloadId = _enc('$fileId|$userId');
    // timestamp 与 auth 必须使用同一个毫秒时间戳（一代注释）
    final auth = _enc('$fileId|$now');

    final url = '$_api/file/redirect?downloadId=$downloadId&enable=1'
        '&devType=6&uuid=$uuid&timestamp=$ts2&auth=$auth&shareId=$shareKey';

    final client = HttpClient();
    client.autoUncompress = true;
    try {
      final req = await client.openUrl('GET', Uri.parse(url));
      // 【禁止自动跟随 302】照一代 FjTool：直链在 Location 头里。
      //   ⚠ Dart 的 followRedirects 默认是 true（原注释写错了），
      //   不关的话 302 被自动跟到文件服务器，Location 拿不到，
      //   还会把 xz 二进制当错误文本 utf8 解码 → offset 0 炸（真机实测）。
      req.followRedirects = false;
      req.maxRedirects = 0;
      _headerDoc.forEach(req.headers.set);
      final resp = await req.close();
      // Location 头即直链（302 已被 followRedirects=false 拦住）
      final location = resp.headers.value(HttpHeaders.locationHeader);
      if (location == null || location.isEmpty) {
        final err = await resp
            .transform(utf8.decoder)
            .fold<String>('', (a, b) => a + b)
            .then((s) => s.length > 200 ? s.substring(0, 200) : s);
        throw FeijipanException(
            '未取得直链（HTTP ${resp.statusCode}）${err.isEmpty ? '' : '：$err'}。'
            '分享可能失效或需要提取码。');
      }
      await resp.drain<void>();
      return jsonEncode({
        'url': location,
        'name': name,
        'fileId': fileId,
      });
    } finally {
      client.close();
    }
  }

  /// 一步到位：分享链接 → 匹配 [nameContains] 的第一个文件直链 JSON。
  ///   主人 2026-12-03 把 4 个架构包整合进一个分享（WEftisVb），
  ///   必须按文件名挑（如 'arm64-v8a'），不能 files.first（会拿到别人的包）。
  Future<String> resolve(String shareUrl, {String nameContains = ''}) async {
    final shareKey = shareUrl.trim().replaceAll(RegExp(r'/+$'), '').split('/').last;
    final files = await listFiles(shareUrl);
    final matched = nameContains.isEmpty
        ? files
        : files.where((f) => f.name.contains(nameContains)).toList();
    if (matched.isEmpty) {
      throw FeijipanException('分享内没有匹配 "$nameContains" 的文件'
          '（共 ${files.length} 个：${files.take(5).map((f) => f.name).join(', ')}）');
    }
    final f = matched.first;
    return resolveFile(shareKey, f.fileId,
        userId: f.userId, name: f.name);
  }

  // ---------------- 加密与工具 ----------------

  /// FjTool 的 fjUuid：64 字符集（含 - _），21 位。
  static String _fjUuid() {
    const alphabet =
        '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_';
    final rnd = Random.secure();
    return List.generate(21, (_) => alphabet[rnd.nextInt(alphabet.length)]).join();
  }

  /// AES-128-ECB / PKCS5/7 padding，hex 大写。
  static String _enc(String plain) {
    final key = enc_lib.Key.fromUtf8(_aesKey);
    final encrypter = enc_lib.Encrypter(
        enc_lib.AES(key, mode: enc_lib.AESMode.ecb, padding: 'PKCS7'));
    final bytes = encrypter.encrypt(plain).bytes;
    return bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  static Future<String> _raw(String url, Map<String, String>? headers) async {
    final client = HttpClient()..autoUncompress = true;
    try {
      // 照一代：这些接口都是 POST + 空体 + Content-Length: 0
      final req = await client.openUrl('POST', Uri.parse(url));
      if (headers != null) headers.forEach(req.headers.set);
      req.headers.contentLength = 0;
      final resp = await req.close();
      final bytes = await resp.fold<List<int>>(
          <int>[], (acc, chunk) => acc..addAll(chunk));
      // 【压缩兜底】autoUncompress 只认它自己协商的编码；手动/异常场景下
      //   服务器可能回 gzip(1f 8b) 或 zlib/deflate(0x78 xx)，直接 utf8 解必炸。
      if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
        return utf8.decode(gzip.decode(bytes), allowMalformed: true);
      }
      if (bytes.length >= 2 && bytes[0] == 0x78) {
        // zlib 包裹的 deflate（0x78 0x01/0x9C/0xDA 等常见级别）
        try {
          return utf8.decode(zlib.decode(bytes), allowMalformed: true);
        } catch (_) {
          // 裸 deflate：ZLibDecoder.convert 才是实例 API（decode 是顶层函数）
          return utf8.decode(ZLibDecoder(raw: true).convert(bytes),
              allowMalformed: true);
        }
      }
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      client.close();
    }
  }
}

/// 网盘里的一个文件。
class FjFile {
  const FjFile({
    required this.fileId,
    required this.userId,
    required this.name,
    required this.size,
  });

  final String fileId;
  final String userId;
  final String name;
  final int size;
}

/// 解析失败（分享失效/需提取码/被风控）。
class FeijipanException implements Exception {
  FeijipanException(this.message);
  final String message;
  @override
  String toString() => 'FeijipanException: $message';
}