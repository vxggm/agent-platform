// 官方模型价格：从我们自己的后端动态读（后端实时抓 miaoda 价格页，权威数据源）。
// 客户端不内置任何价格数据、不碰共享 key。
import 'dart:convert';

import 'package:http/http.dart' as http;

/// 官方后端根（Apache 反代 /official/ → 127.0.0.1:8105）。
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

/// 官方统一配置（单价，后端下发，绝不含 key）。
class OfficialConfig {
  const OfficialConfig({this.inputPrice = 0.25, this.outputPrice = 0.5});
  final double inputPrice;
  final double outputPrice;

  static OfficialConfig fromJson(Map<String, dynamic> m) {
    final p = m['pricing'] is Map ? Map<String, dynamic>.from(m['pricing'] as Map) : <String, dynamic>{};
    return OfficialConfig(
      inputPrice: p['textInputPerMTokenCny'] is num ? (p['textInputPerMTokenCny'] as num).toDouble() : 0.25,
      outputPrice: p['textOutputPerMTokenCny'] is num ? (p['textOutputPerMTokenCny'] as num).toDouble() : 0.5,
    );
  }
}

/// 价格读取（后端权威源）。
class OfficialApi {
  OfficialApi({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;
  void close() => _http.close();

  Map<String, dynamic> _parse(http.Response r) {
    final decoded = jsonDecode(utf8.decode(r.bodyBytes));
    if (decoded is! Map) throw Exception('后端返回格式异常');
    final m = Map<String, dynamic>.from(decoded);
    if (r.statusCode != 200 || (m['code'] is int && m['code'] != 200)) {
      throw Exception('${m['msg'] ?? '后端错误'}');
    }
    return m['data'] is Map ? Map<String, dynamic>.from(m['data'] as Map) : {};
  }

  Future<List<OfficialModel>> models() async {
    final r = await _http.get(Uri.parse('$kOfficialApiBase/models'))
        .timeout(const Duration(seconds: 20));
    final data = _parse(r);
    final list = data['models'];
    if (list is! List) return const [];
    return list.whereType<Map>()
        .map((e) => OfficialModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<OfficialConfig> config() async {
    final r = await _http.get(Uri.parse('$kOfficialApiBase/config'))
        .timeout(const Duration(seconds: 20));
    return OfficialConfig.fromJson(_parse(r));
  }
}