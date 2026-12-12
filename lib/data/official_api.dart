// 官方模型后端客户端（deploy/official-backend，走 https://app.agentpad.ddns.ge/official/api）。
//
// 【为什么单独一个文件】
//   价格 / 配置这类「官方模型」专属接口跟账号后端（BackendApi）职责不同，
//   放一起会把 backend_api.dart 越撑越大。这里只用 http 读公开数据，
//   不需要登录 token，也不需要碰用户凭据。
import 'dart:convert';

import 'package:http/http.dart' as http;

/// 官方模型后端根地址（Apache 反代 /official/ → 127.0.0.1:8105）。
const String kOfficialApiBase = 'https://app.agentpad.ddns.ge/official/api';

/// 一个官方文本模型（含价格）。
class OfficialModel {
  const OfficialModel({
    required this.id,
    required this.name,
    required this.ownedBy,
    required this.officialPrice,
    required this.ourPrice,
    required this.discount,
  });

  final String id;
  final String name;
  final String ownedBy;
  final String officialPrice;
  final String ourPrice;
  final String discount;

  static OfficialModel fromJson(Map<String, dynamic> m) => OfficialModel(
        id: (m['id'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        ownedBy: (m['owned_by'] as String?) ?? '',
        officialPrice: (m['official_price_rmb'] as String?) ?? '',
        ourPrice: (m['our_price_rmb'] as String?) ?? '',
        discount: (m['discount_label'] as String?) ?? '',
      );
}

/// 官方统一配置。
class OfficialConfig {
  const OfficialConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.rechargeUrl,
    this.inputPrice = 0.25,
    this.outputPrice = 0.5,
  });

  final String baseUrl;
  final String apiKey;
  final String rechargeUrl;
  final double inputPrice;
  final double outputPrice;

  static OfficialConfig fromJson(Map<String, dynamic> m) {
    final pricing = m['pricing'] is Map
        ? Map<String, dynamic>.from(m['pricing'] as Map)
        : <String, dynamic>{};
    return OfficialConfig(
      baseUrl: (m['baseUrl'] as String?) ?? '',
      apiKey: (m['apiKey'] as String?) ?? '',
      rechargeUrl: (m['rechargeUrl'] as String?) ?? '',
      inputPrice: (pricing['textInputPerMTokenCny'] is num)
          ? (pricing['textInputPerMTokenCny'] as num).toDouble()
          : 0.25,
      outputPrice: (pricing['textOutputPerMTokenCny'] is num)
          ? (pricing['textOutputPerMTokenCny'] as num).toDouble()
          : 0.5,
    );
  }
}

/// 官方后端读取服务。无状态，用完即弃。
class OfficialApi {
  OfficialApi({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  void close() => _http.close();

  /// 后端统一响应 {code:200,msg,data}，失败抛异常。
  Map<String, dynamic> _parse(http.Response r) {
    final decoded = jsonDecode(utf8.decode(r.bodyBytes));
    if (decoded is! Map) throw Exception('官方后端返回格式异常');
    final m = Map<String, dynamic>.from(decoded);
    final code = m['code'] is int ? m['code'] as int : r.statusCode;
    if (r.statusCode < 200 || r.statusCode >= 300 || code != 200) {
      throw Exception('${m['msg'] ?? '官方后端错误 ($code)'}');
    }
    return m['data'] is Map ? Map<String, dynamic>.from(m['data'] as Map) : {};
  }

  /// 拉文本模型价格列表。
  Future<List<OfficialModel>> models() async {
    final r = await _http
        .get(Uri.parse('$kOfficialApiBase/models'))
        .timeout(const Duration(seconds: 20));
    final data = _parse(r);
    final list = data['models'];
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((e) => OfficialModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 拉统一配置。
  Future<OfficialConfig> config() async {
    final r = await _http
        .get(Uri.parse('$kOfficialApiBase/config'))
        .timeout(const Duration(seconds: 20));
    return OfficialConfig.fromJson(_parse(r));
  }
}