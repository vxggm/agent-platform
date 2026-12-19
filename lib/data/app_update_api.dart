// App 版本检测 / 更新公告 API（2026-12-19 二代 2.0）。
//
// 后端：deploy/go-backend/update.go
//   GET /api/app_update.php?code=<versionCode>&platform=android
//   GET /api/app_notice.php
//
// 下载走 App 内（dart:io HttpClient），下完直接调 workspace2/open_file 的
// installApk 安装器 —— 不跳浏览器。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'backend_api.dart' show kBackendBase;

/// 一次更新检测的结果。
class AppUpdateInfo {
  const AppUpdateInfo({
    required this.hasUpdate,
    required this.latestVersion,
    required this.latestCode,
    required this.url,
    required this.sha256,
    required this.size,
    required this.notes,
    required this.force,
  });

  final bool hasUpdate;
  final String latestVersion;
  final int latestCode;
  final String url;
  final String sha256;
  final int size;
  final String notes;
  final bool force;

  static const empty = AppUpdateInfo(
    hasUpdate: false,
    latestVersion: '',
    latestCode: 0,
    url: '',
    sha256: '',
    size: 0,
    notes: '',
    force: false,
  );
}

/// 公告条目。
class AppNotice {
  const AppNotice({required this.id, required this.title, required this.content, required this.createdAt});
  final int id;
  final String title;
  final String content;
  final String createdAt;
}

class AppUpdateApi {
  AppUpdateApi({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  /// 版本检测。失败抛异常（调用方决定静默还是提示）。
  Future<AppUpdateInfo> checkUpdate({required int currentCode, String platform = 'android'}) async {
    final uri = Uri.parse('$kBackendBase/api/app_update.php')
        .replace(queryParameters: {'code': '$currentCode', 'platform': platform});
    final r = await _http.get(uri, headers: {'Accept': '*/*'}).timeout(const Duration(seconds: 15));
    final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    if (body['code'] != 200) {
      throw Exception('${body['msg'] ?? '检测失败'}');
    }
    final d = (body['data'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    return AppUpdateInfo(
      hasUpdate: d['has_update'] == true,
      latestVersion: '${d['latest_version'] ?? ''}',
      latestCode: (d['latest_code'] is int) ? d['latest_code'] as int : int.tryParse('${d['latest_code']}') ?? 0,
      url: '${d['url'] ?? ''}',
      sha256: '${d['sha256'] ?? ''}',
      size: (d['size'] is int) ? d['size'] as int : int.tryParse('${d['size']}') ?? 0,
      notes: '${d['notes'] ?? ''}',
      force: d['force'] == true,
    );
  }

  /// 公告列表。
  Future<List<AppNotice>> fetchNotices() async {
    final uri = Uri.parse('$kBackendBase/api/app_notice.php');
    final r = await _http.get(uri, headers: {'Accept': '*/*'}).timeout(const Duration(seconds: 15));
    final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    if (body['code'] != 200) return const [];
    final d = (body['data'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    final list = (d['notices'] as List?) ?? const [];
    return list.whereType<Map>().map((m) {
      final mm = m.cast<String, dynamic>();
      return AppNotice(
        id: (mm['id'] is int) ? mm['id'] as int : int.tryParse('${mm['id']}') ?? 0,
        title: '${mm['title'] ?? ''}',
        content: '${mm['content'] ?? ''}',
        createdAt: '${mm['created_at'] ?? ''}',
      );
    }).toList();
  }

  /// App 内下载 APK（不跳浏览器），返回落盘文件。
  /// onProgress: 0~100；总长未知时传 null。
  static Future<File> downloadApk(
    String url,
    File dest, {
    void Function(int? pct, int received, int total)? onProgress,
  }) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'CocoonAI/2.0');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw Exception('下载失败 HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength;
      final sink = dest.openWrite();
      var received = 0;
      var last = -1;
      await for (final chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          final pct = (received * 100 ~/ total).clamp(0, 100);
          if (pct != last) {
            last = pct;
            onProgress?.call(pct, received, total);
          }
        } else {
          onProgress?.call(null, received, 0);
        }
      }
      await sink.close();
      return dest;
    } finally {
      client.close();
    }
  }
}