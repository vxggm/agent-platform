// 插件市场页（MARKET）。圆角 Q 弹卡片流 + 分类胶囊。
//
// 【结构】
//   1. 顶部搜索框（圆角 18，聚焦时描边变主色）
//   2. 分类胶囊（全部 / 工具 / 技能 / 界面 / 其他）
//   3. 双列瀑布卡片流（插件图标 + 名称 + 作者 + 简介 + 安装量 + 安装按钮）
//   4. 空态 / 加载态
//
// 【Q 弹体现】卡片入场依次弹入、按压缩放、安装按钮转圈
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

/// 市场里的一个插件。
class MarketPlugin {
  const MarketPlugin({
    required this.id,
    required this.name,
    required this.author,
    required this.description,
    this.category = '工具',
    this.iconEmoji,
    this.icon,
    this.installs = 0,
    this.installed = false,
    this.version = '1.0.0',
    this.featured = false,
  });

  final String id;
  final String name;
  final String author;
  final String description;
  final String category;

  /// 没有品牌图标时用 emoji 兜底。
  final String? iconEmoji;
  final IconData? icon;
  final int installs;
  final bool installed;
  final String version;
  final bool featured;
}

class MarketPage extends StatefulWidget {
  const MarketPage({
    super.key,
    this.onBack,
    this.plugins = const [],
    this.onOpenPlugin,
    this.onInstall,
    this.loading = false,
    this.errorText,
    this.onRetry,
  });

  final VoidCallback? onBack;
  final List<MarketPlugin> plugins;
  final ValueChanged<MarketPlugin>? onOpenPlugin;
  final ValueChanged<MarketPlugin>? onInstall;
  final bool loading;
  final String? errorText;
  final VoidCallback? onRetry;

  @override
  State<MarketPage> createState() => _MarketPageState();
}

class _MarketPageState extends State<MarketPage> {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  int _category = 0;
  bool _searchFocused = false;

  static const _categories = <String>['全部', '工具', '技能', '界面', '其他'];

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(() {
      setState(() => _searchFocused = _searchFocus.hasFocus);
    });
    _searchCtrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<MarketPlugin> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    return widget.plugins.where((p) {
      // 分类筛选
      if (_category != 0 && p.category != _categories[_category]) return false;
      // 搜索筛选
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) ||
          p.description.toLowerCase().contains(q) ||
          p.author.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '插件市场',
      subtitle: '共 ${widget.plugins.length} 个插件',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.refresh,
          onTap: widget.onRetry,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
        ),
      ],
      child: Column(
        children: [
          _searchBar(),
          const SizedBox(height: QSpace.md),
          _categoryRow(),
          const SizedBox(height: QSpace.md),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  // ---------------- 搜索 ----------------
  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
      child: AnimatedContainer(
        duration: QDur.press,
        decoration: BoxDecoration(
          color: AColors.surface,
          borderRadius: BorderRadius.circular(QRadius.input),
          border: Border.all(
            color: _searchFocused ? AColors.accent : AColors.lineSoft,
            width: _searchFocused ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: QSpace.md),
            Icon(Icons.search, size: 18, color: AColors.muted),
            const SizedBox(width: QSpace.sm),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                focusNode: _searchFocus,
                style: TextStyle(fontSize: 14, color: AColors.ink),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '搜索插件、技能或作者',
                  hintStyle: TextStyle(fontSize: 14, color: AColors.faint),
                  contentPadding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
            ),
            if (_searchCtrl.text.isNotEmpty)
              GestureDetector(
                onTap: () => _searchCtrl.clear(),
                child: Padding(
                  padding: const EdgeInsets.only(right: QSpace.md),
                  child: Icon(Icons.close, size: 16, color: AColors.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------- 分类 ----------------
  Widget _categoryRow() {
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
        itemCount: _categories.length,
        separatorBuilder: (_, __) => const SizedBox(width: QSpace.sm),
        itemBuilder: (_, i) {
          final selected = i == _category;
          return GestureDetector(
            onTap: () => setState(() => _category = i),
            child: AnimatedContainer(
              duration: QDur.expand,
              curve: QCurves.expand,
              padding: const EdgeInsets.symmetric(
                horizontal: QSpace.lg,
                vertical: QSpace.sm,
              ),
              decoration: BoxDecoration(
                color: selected ? AColors.accent : AColors.surface,
                borderRadius: BorderRadius.circular(QRadius.pill),
                border: Border.all(
                  color: selected ? AColors.accent : AColors.lineSoft,
                  width: 1,
                ),
              ),
              child: Text(
                _categories[i],
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? Colors.white : AColors.muted,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------- 内容 ----------------
  Widget _body() {
    if (widget.loading) {
      return Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AColors.accent,
          ),
        ),
      );
    }
    if (widget.errorText != null) {
      return QEmpty(
        icon: Icons.cloud_off_outlined,
        text: widget.errorText!,
        action: QButton(
          label: '重试',
          style: QButtonStyle.tonal,
          onTap: widget.onRetry,
        ),
      );
    }

    final items = _filtered;
    if (items.isEmpty) {
      return QEmpty(
        icon: Icons.search_off_outlined,
        text: _searchCtrl.text.isNotEmpty ? '没有匹配的插件' : '这个分类还没有插件',
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(
        QSpace.page,
        QSpace.xs,
        QSpace.page,
        QSpace.xxl,
      ),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        // 手机上两列，平板/桌面自动多列
        maxCrossAxisExtent: 320,
        mainAxisSpacing: QSpace.md,
        crossAxisSpacing: QSpace.md,
        childAspectRatio: 1.45,
      ),
      itemCount: items.length,
      itemBuilder: (_, i) => QStaggeredIn(
        index: i,
        child: _pluginCard(items[i]),
      ),
    );
  }

  Widget _pluginCard(MarketPlugin p) {
    return QCard(
      padding: EdgeInsets.zero,
      radius: QRadius.card,
      onTap: () => widget.onOpenPlugin?.call(p),
      child: Padding(
        padding: const EdgeInsets.all(QSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AColors.accentSoft,
                    borderRadius: BorderRadius.circular(QRadius.icon),
                  ),
                  alignment: Alignment.center,
                  child: p.icon != null
                      ? Icon(p.icon, size: 20, color: AColors.accent)
                      : Text(
                          p.iconEmoji ?? p.name.characters.first,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: AColors.accent,
                          ),
                        ),
                ),
                const SizedBox(width: QSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              p.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: AColors.ink,
                              ),
                            ),
                          ),
                          if (p.featured)
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Icon(
                                Icons.star_rounded,
                                size: 14,
                                color: AColors.amber,
                              ),
                            ),
                        ],
                      ),
                      Text(
                        '@${p.author}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: AColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: QSpace.sm),
            Expanded(
              child: Text(
                p.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  color: AColors.muted,
                ),
              ),
            ),
            const SizedBox(height: QSpace.sm),
            Row(
              children: [
                Icon(
                  Icons.download_outlined,
                  size: 12,
                  color: AColors.faint,
                ),
                const SizedBox(width: 2),
                Text(
                  _fmtCount(p.installs),
                  style: TextStyle(fontSize: 10.5, color: AColors.faint),
                ),
                const SizedBox(width: QSpace.sm),
                Text(
                  'v${p.version}',
                  style: TextStyle(fontSize: 10.5, color: AColors.faint),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: p.installed
                      ? null
                      : () => widget.onInstall?.call(p),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: QSpace.md,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: p.installed
                          ? AColors.surfaceAlt
                          : AColors.accent,
                      borderRadius: BorderRadius.circular(QRadius.pill),
                    ),
                    child: Text(
                      p.installed ? '已安装' : '安装',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.installed ? AColors.muted : Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _fmtCount(int n) {
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}w';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }
}