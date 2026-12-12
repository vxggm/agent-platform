// 官方模型设置页 —— 113 个纯文本模型 + 价格 + 统一配置。
//
// 【为什么要独立一页】
//   官方模型换代到 miaoda 后模型太多（113 个文本模型），
//   塞进 API 配置页会挤爆。主人定：单开一页，打开就能看到模型/价格。
//   数据来自官方 Go 后端 /official/api（改 models.json 即生效，不用重发包）。
//
// 【内容】
//   1. 顶部：统一机制说明（一套 key + 一份余额）+ 计费单价
//   2. 搜索框 + 厂商筛选 chips（全部/DeepSeek/OpenAI/Claude/Gemini/...）
//   3. 模型列表：展示名 + id + 我方价 + 官方价（划线）+ 折扣标签
import 'package:flutter/material.dart';

import '../../data/official_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class OfficialModelsPage extends StatefulWidget {
  const OfficialModelsPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<OfficialModelsPage> createState() => _OfficialModelsPageState();
}

class _OfficialModelsPageState extends State<OfficialModelsPage> {
  final _api = OfficialApi();
  final _searchCtrl = TextEditingController();

  List<OfficialModel> _all = const [];
  OfficialConfig? _config;
  String? _vendor; // null = 全部
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _api.close();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _api.models(),
        _api.config(),
      ]);
      if (!mounted) return;
      setState(() {
        _all = results[0] as List<OfficialModel>;
        _config = results[1] as OfficialConfig;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 厂商列表（从模型 owned_by 去重）。
  List<String> get _vendors {
    final set = <String>{};
    for (final m in _all) {
      if (m.ownedBy.isNotEmpty) set.add(m.ownedBy);
    }
    final list = set.toList()..sort();
    return list;
  }

  /// 过滤后的模型。
  List<OfficialModel> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _all.where((m) {
      final vendorOk = _vendor == null ||
          m.ownedBy == _vendor ||
          m.ownedBy.toLowerCase().contains(_vendor!.toLowerCase());
      final searchOk = q.isEmpty ||
          m.id.toLowerCase().contains(q) ||
          m.name.toLowerCase().contains(q) ||
          m.ownedBy.toLowerCase().contains(q);
      return vendorOk && searchOk;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '官方模型',
      subtitle: '文本模型 · 统一密钥 · 按量计费',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // ---------------- 统一机制说明 ----------------
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome, size: 18, color: AColors.accent),
                    const SizedBox(width: 8),
                    Text('AI 开放平台（Miaoda）',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AColors.ink)),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '一套密钥 + 一份余额，调用全部文本模型。'
                  '价格按 token 用量实时扣减，无新用户赠送额度。',
                  style: TextStyle(fontSize: 12, color: AColors.muted, height: 1.5),
                ),
                const SizedBox(height: 10),
                _config == null
                    ? const SizedBox(height: 12)
                    : Row(
                        children: [
                          Expanded(
                            child: _priceChip(
                                '输入', '¥${_config!.inputPrice}/百万'),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _priceChip(
                                '输出', '¥${_config!.outputPrice}/百万'),
                          ),
                        ],
                      ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          QSectionTitle('模型价格',
              trailing: _loading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : GestureDetector(
                      onTap: _load,
                      child: Icon(Icons.refresh, size: 16, color: AColors.accent),
                    )),

          if (_error != null)
            QCard(
              child: Text('加载失败：$_error',
                  style: TextStyle(fontSize: 12, color: AColors.danger)),
            )
          else if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            // 搜索框
            Container(
              decoration: BoxDecoration(
                color: AColors.surfaceAlt,
                borderRadius: BorderRadius.circular(12),
              ),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 13, color: AColors.ink),
                decoration: InputDecoration(
                  hintText: '搜索模型名 / ID / 厂商',
                  prefixIcon:
                      Icon(Icons.search, size: 18, color: AColors.muted),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
              ),
            ),

            const SizedBox(height: 10),
            // 厂商筛选 chips
            SizedBox(
              height: 34,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  _vendorChip(null, '全部 ${_all.length}'),
                  const SizedBox(width: 8),
                  for (final v in _vendors) ...[
                    _vendorChip(
                        v,
                        v.length > 12
                            ? '${v.substring(0, 12)}…'
                            : v),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 10),
            Text('共 ${_filtered.length} 个模型',
                style: TextStyle(fontSize: 11, color: AColors.muted)),
            const SizedBox(height: 6),
            // 模型列表
            QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (int i = 0; i < _filtered.length; i++) ...[
                    _modelRow(_filtered[i]),
                    if (i != _filtered.length - 1)
                      Padding(
                        padding: const EdgeInsets.only(left: 14),
                        child: Container(height: 1, color: AColors.lineSoft),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _priceChip(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: AColors.muted)),
          const SizedBox(height: 3),
          Text(value,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AColors.accent)),
        ],
      ),
    );
  }

  Widget _vendorChip(String? vendor, String label) {
    final selected = _vendor == vendor;
    return GestureDetector(
      onTap: () => setState(() => _vendor = vendor),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? AColors.accentSoft : AColors.surfaceAlt,
          borderRadius: BorderRadius.circular(999),
          border: selected
              ? Border.all(color: AColors.accent.withValues(alpha: 0.5))
              : null,
        ),
        child: Center(
          child: Text(label,
              style: TextStyle(
                  fontSize: 11.5,
                  color: selected ? AColors.accent : AColors.inkSoft,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
        ),
      ),
    );
  }

  Widget _modelRow(OfficialModel m) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(m.name.isEmpty ? m.id : m.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink)),
                    Text(m.id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 10, color: AColors.muted)),
                  ],
                ),
              ),
              if (m.discount.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: AColors.successSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(m.discount,
                      style:
                          TextStyle(fontSize: 10, color: AColors.success)),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                child: Text('我方 ${m.ourPrice}',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AColors.accent)),
              ),
              if (m.officialPrice.isNotEmpty)
                Text(m.officialPrice,
                    style: TextStyle(
                        fontSize: 10,
                        color: AColors.faint,
                        decoration: TextDecoration.lineThrough)),
            ],
          ),
        ],
      ),
    );
  }
}