// 应用市场页（MARKET）—— 接一代 v2 插件市场 API，定位就是一代的「应用市场」。
//
// 【定位（主人 12-07 拍板，别再跑偏）】
//   应用市场 = **一代正统**：后端 `agentpad.ddns.ge/api/plugins`（kind='plugin'
//   复用 apps 表），卖的是 JS 技能包 / APK 包，一键下载解包安装。
//   **二代的 MCP 插件不走这里** —— 那是独立的一套（lib/agent/mcp_market.dart +
//   服务端 mcp-market/，端点 /mcp-market/api/…），入口在
//   「设置 → 插件」（McpSettingsPage 顶部那张市场卡）。
//   两者形态根本不同：这里卖 zip 包，MCP 市场卖「一段服务配置 + env 表单」。
//
// 【2026-12-07 重做】旧 market_page 是空壳（main 传 plugins: const []，啥也点不了）。
// 现在接真实接口：
//   · 列表/搜索 → MarketApi.plugins() / search()（GET /api/plugins[/search]）
//   · 安装     → 下载 → 解包 → 注册（PluginInstaller，一代语义）
//   · 发布     → 选 zip 包 + 名字/简介 → POST /api/plugins/upload（需登录）
//   · 我的插件 → GET /api/plugins/mine（含已下架，可下架）
//
// 【UI】保留原来的圆角 Q 弹双列瀑布卡片 + 搜索框 + 排序胶囊，数据换成真实后端。
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../agent/plugin_installer.dart';
import '../../data/backend_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

/// 排序切换动画时长（照 QDur.expand 的手感）。
const _sortAnimMs = 260;

/// 保留旧模型（旧调用可能引用）。真实数据用 [MarketPluginInfo]。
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
    this.api,
    this.loggedIn = false,
    this.onLogin,
    this.showAiPublish = false,
    this.onAiPublish,
    // 旧参数保留兼容
    this.plugins = const [],
    this.onOpenPlugin,
    this.onInstall,
    this.loading = false,
    this.errorText,
    this.onRetry,
  });

  final VoidCallback? onBack;
  final MarketApi? api;

  /// 是否已登录（未登录时发布按钮引导去登录）。
  final bool loggedIn;
  final VoidCallback? onLogin;

  /// 【2026-12-12】是否显示「AI 发布软件」入口（市场中心壳里才显示）。
  /// AI 发布 = 引导用户在对话里让 AI 构建 APK 并发布，需应用内 token。
  final bool showAiPublish;

  /// 点「AI 发布软件」后跳到对话页（由 main 注入）。
  final VoidCallback? onAiPublish;

  final List<MarketPluginInfo> plugins;
  final ValueChanged<MarketPluginInfo>? onOpenPlugin;
  final ValueChanged<MarketPluginInfo>? onInstall;
  final bool loading;
  final String? errorText;
  final VoidCallback? onRetry;

  @override
  State<MarketPage> createState() => _MarketPageState();
}

class _MarketPageState extends State<MarketPage> {
  final _searchCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _descCtrl = TextEditingController();

  /// 排序档位：0 最新 / 1 热度 / 2 名称。
  int _sort = 0;
  static const _sortValues = ['newest', 'hot', 'name'];
  static const _sortLabels = ['最新', '热门', '名称'];

  List<MarketPluginInfo> _items = const [];
  bool _loading = false;
  String? _error;
  bool _mineOnly = false;

  @override
  void initState() {
    super.initState();
    _items = widget.plugins;
    _error = widget.errorText;
    _loading = widget.loading;
    if (widget.api != null) _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _nameCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = widget.api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final q = _searchCtrl.text.trim();
      final List<MarketPluginInfo> list;
      if (_mineOnly) {
        list = await api.mine();
      } else if (q.isNotEmpty) {
        final r = await api.search(
          q: q,
          sort: _sortValues[_sort],
          pageSize: 100,
        );
        list = r.list;
      } else {
        final r = await api.search(
          sort: _sortValues[_sort],
          pageSize: 100,
        );
        list = r.list;
      }
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiException ? e.message : '加载失败：$e';
        _loading = false;
      });
    }
  }

  /// 【2026-12-13 修正】应用市场装的是 APK 软件，不是 zip 插件。
  /// 正确流程：下载 APK → 调系统安装器（workspace2/open_file 的 installApk），
  /// 不再用 PluginInstaller 那套解包成 JS 插件（那是插件市场逻辑，用错了）。
  Future<void> _download(MarketPluginInfo p) async {
    final api = widget.api;
    if (api == null && p.downloadUrl.isEmpty) return;
    if (widget.onInstall != null) {
      widget.onInstall!(p);
      return;
    }
    final url = p.downloadUrl.isNotEmpty
        ? (p.downloadUrl.startsWith('http')
            ? p.downloadUrl
            : 'https://agentpad.ddns.ge${p.downloadUrl}')
        : api!.downloadUrl(p.id);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在下载应用…')),
      );
    }
    try {
      // 下载 APK 到本地临时文件
      final resp = await http.get(Uri.parse(url)).timeout(const Duration(minutes: 3));
      if (resp.statusCode != 200) throw Exception('下载失败 HTTP ${resp.statusCode}');
      final dir = await getTemporaryDirectory();
      final safeName = p.name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5]'), '_');
      final apkFile = File('${dir.path}/$safeName-${p.id}.apk');
      await apkFile.writeAsBytes(resp.bodyBytes);

      // 调系统安装器（照刚修好的 install_apk 通道）
      const channel = MethodChannel('workspace2/open_file');
      final msg = await channel.invokeMethod<String>('installApk', {'path': apkFile.path});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg ?? '已调起安装器'), duration: const Duration(seconds: 4)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('安装失败：$e'), duration: const Duration(seconds: 6)),
      );
    }
  }

  /// 【2026-12-12】AI 发布软件：应用市场里只能发布「本应用内 AI 构建的 APK」
  /// （后端校验 APK 内 agentpad_build.json 凭证 + 应用内登录 token）。
  /// 所以这里引导用户去对话页让 AI 构建并发布，而不是手动选 zip。
  void _openAiPublish() {
    if (!widget.loggedIn) {
      widget.onLogin?.call();
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => QDialog(
        title: 'AI 发布软件',
        message: '应用市场只接收本应用内由 AI 构建的软件。\n\n'
            '请到对话页对 AI 说：\n'
            '「帮我构建一个 <软件名> 的 APK 并发布到应用市场」\n\n'
            'AI 会自动编译、写入构建凭证，并用你的登录账号上传（免审核）。',
        confirmText: '去对话页发布',
        onConfirm: () {
          Navigator.of(ctx).pop();
          widget.onAiPublish?.call();
        },
        onCancel: () => Navigator.of(ctx).pop(),
      ),
    );
  }

  /// 发布插件：表单 + 选 zip 包 + upload。
  void _openPublish() {
    if (!widget.loggedIn) {
      widget.onLogin?.call();
      return;
    }
    _nameCtrl.clear();
    _descCtrl.clear();
    String? zipPath;
    showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => QDialog(
          title: '发布插件',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _nameCtrl,
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: '插件名',
                  hintText: '1-60 字',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: QSpace.sm),
              TextField(
                controller: _descCtrl,
                maxLength: 2000,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '简介',
                  hintText: '1-2000 字',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: QSpace.sm),
              OutlinedButton.icon(
                icon: const Icon(Icons.folder_zip_outlined, size: 18),
                label: Text(
                  zipPath == null
                      ? '选择插件包（zip，≤20MB）'
                      : '已选：${zipPath!.split(Platform.pathSeparator).last}',
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: () async {
                  // file_selector 1.0.3：openFile() 无参即可选任意文件。
                  // 不传 types（那是 file_selector 旧版/其它库的写法）。
                  final f = await openFile();
                  if (f != null) setDlg(() => zipPath = f.path);
                },
              ),
              const SizedBox(height: QSpace.xs),
              Text(
                '包内根目录必须含 manifest.json；免审核，上传即上架。',
                style: TextStyle(fontSize: 11, color: AColors.muted),
              ),
            ],
          ),
          confirmText: '发布',
          onConfirm: () async {
            final name = _nameCtrl.text.trim();
            final desc = _descCtrl.text.trim();
            if (name.isEmpty || desc.isEmpty || zipPath == null) {
              if (ctx.mounted) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('名称、简介、插件包都要填')),
                );
              }
              return;
            }
            Navigator.of(ctx).pop(true);
            await _doUpload(name, desc, zipPath!);
          },
        ),
      ),
    );
  }

  /// 给 XTypeGroup 链式调用的临时扩展替代品（避免引入 collection 包）。
  // Dart 没有 let，直接内联写法见下方 _pickZip。
  Future<void> _doUpload(String name, String desc, String path) async {
    final api = widget.api;
    if (api == null) return;
    try {
      await api.upload(name: name, description: desc, filePath: path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('发布成功，已上架')),
      );
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('发布失败：$e')),
      );
    }
  }

  /// 下架自己的插件。
  Future<void> _remove(MarketPluginInfo p) async {
    final api = widget.api;
    if (api == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '下架插件',
        message: '确定下架「${p.name}」？下架后不再出现在列表中。',
        danger: true,
        confirmText: '下架',
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    );
    if (ok != true) return;
    try {
      await api.remove(p.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已下架')),
      );
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('下架失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      // 【正统定位】一代最初就叫「应用市场」，后来才扩建成插件/技能市场。
      //   这里把名字改回「应用市场」，副标题点明它已扩展到 AI 插件。
      title: '应用市场',
      subtitle: widget.showAiPublish
          ? '${_items.length} 个 AI 构建应用 · 仅限本应用内构建的软件'
          : '${_items.length} 个应用/插件 · 从应用市场扩展到 AI 插件',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.refresh,
          onTap: _load,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
        ),
        QIconButton(
          icon: widget.showAiPublish ? Icons.auto_awesome : Icons.publish_outlined,
          onTap: widget.showAiPublish ? _openAiPublish : _openPublish,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
          tooltip: widget.showAiPublish ? 'AI 发布软件' : '发布插件',
        ),
      ],
      child: Column(
        children: [
          _searchBar(),
          const SizedBox(height: QSpace.md),
          _topRow(),
          const SizedBox(height: QSpace.md),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
      child: Container(
        decoration: BoxDecoration(
          color: AColors.surface,
          borderRadius: BorderRadius.circular(QRadius.input),
          border: Border.all(color: AColors.lineSoft, width: 1),
        ),
        child: Row(
          children: [
            const SizedBox(width: QSpace.md),
            Icon(Icons.search, size: 18, color: AColors.muted),
            const SizedBox(width: QSpace.sm),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                style: TextStyle(fontSize: 14, color: AColors.ink),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '搜索插件、技能或作者',
                  hintStyle: TextStyle(fontSize: 14, color: AColors.faint),
                  contentPadding: const EdgeInsets.symmetric(vertical: 13),
                ),
                onSubmitted: (_) => _load(),
              ),
            ),
            if (_searchCtrl.text.isNotEmpty)
              GestureDetector(
                onTap: () {
                  _searchCtrl.clear();
                  _load();
                },
                child: Padding(
                  padding: const EdgeInsets.only(right: QSpace.md),
                  child: Icon(Icons.close, size: 16, color: AColors.muted),
                ),
              ),
            QIconButton(
              icon: Icons.search,
              size: 32,
              iconSize: 16,
              background: Colors.transparent,
              onTap: _load,
            ),
            const SizedBox(width: QSpace.xs),
          ],
        ),
      ),
    );
  }

  Widget _topRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
      child: Row(
        children: [
          // 排序胶囊
          Expanded(
            child: SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _sortLabels.length,
                separatorBuilder: (_, __) => const SizedBox(width: QSpace.sm),
                itemBuilder: (_, i) {
                  final selected = i == _sort && !_mineOnly;
                  return GestureDetector(
                    onTap: () {
                      if (i != _sort) {
                        setState(() => _sort = i);
                        _load();
                      }
                    },
                    // 【切换动画】颜色/边框/字重用 AnimatedContainer 平滑过渡，
                    // 不再瞬间变色（主人：「切换热门什么的没有动画」）。
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: _sortAnimMs),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.lg,
                        vertical: QSpace.sm,
                      ),
                      decoration: BoxDecoration(
                        color: selected ? AColors.accent : AColors.surface,
                        borderRadius: BorderRadius.circular(QRadius.pill),
                        border: Border.all(
                          color: selected ? AColors.accent : AColors.lineSoft,
                        ),
                        boxShadow: selected
                            ? <BoxShadow>[
                                BoxShadow(
                                  color: AColors.accent.withValues(alpha: 0.24),
                                  blurRadius: 10,
                                  offset: const Offset(0, 2),
                                ),
                              ]
                            : null,
                      ),
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: _sortAnimMs),
                        curve: Curves.easeOutCubic,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                          color: selected ? Colors.white : AColors.muted,
                        ),
                        child: Text(_sortLabels[i]),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: QSpace.sm),
          // 我的插件开关（登录后才显示）
          if (widget.api != null && widget.loggedIn)
            FilterChip(
              label: const Text('我的'),
              selected: _mineOnly,
              onSelected: (v) {
                setState(() => _mineOnly = v);
                _load();
              },
            ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading && _items.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (_error != null && _items.isEmpty) {
      return QEmpty(
        icon: Icons.cloud_off_outlined,
        text: _error!,
        action: QButton(
          label: '重试',
          style: QButtonStyle.tonal,
          onTap: _load,
        ),
      );
    }
    if (_items.isEmpty) {
      return QEmpty(
        icon: Icons.search_off_outlined,
        text: _mineOnly ? '你还没有发布插件' : '还没有插件',
      );
    }
    // 【2026-12-07 自适应】主人：「一个软件就是个方框，固定的，导致有些
    // 描述没占那么多空间」。GridView 的 childAspectRatio 强制等高，短描述卡片
    // 底部一大片空白。改成 ListView：每张卡片高度随描述内容自适应。
    // 切换排序/搜索时用 ValueKey(sort+query) 触发 AnimatedSwitcher 淡入，补上切换动画。
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: _sortAnimMs),
      switchInCurve: Curves.easeOutCubic,
      child: ListView.builder(
        key: ValueKey('${_sort}-${_mineOnly}-${_searchCtrl.text}'),
        padding: const EdgeInsets.fromLTRB(
          QSpace.page,
          QSpace.xs,
          QSpace.page,
          QSpace.xxl,
        ),
        itemCount: _items.length,
        itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.only(bottom: QSpace.md),
          child: QStaggeredIn(index: i, child: _card(_items[i])),
        ),
      ),
    );
  }

  Widget _card(MarketPluginInfo p) {
    return QCard(
      padding: EdgeInsets.zero,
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
                  child: Text(
                    p.name.characters.first,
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
                      Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink,
                        ),
                      ),
                      Text(
                        '@${p.author.isEmpty ? '匿名' : p.author}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10.5, color: AColors.muted),
                      ),
                    ],
                  ),
                ),
                if (_mineOnly && p.status == 9)
                  Icon(Icons.visibility_off, size: 14, color: AColors.faint),
              ],
            ),
            const SizedBox(height: QSpace.sm),
            // 【自适应】描述最多 4 行，跟随内容高度，不再用 Expanded
            // 撑满固定方格（那样短描述底部一大片空白）。
            Text(
              p.description.isEmpty ? '（无简介）' : p.description,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AColors.muted,
              ),
            ),
            const SizedBox(height: QSpace.sm),
            Row(
              children: [
                Icon(Icons.download_outlined, size: 12, color: AColors.faint),
                const SizedBox(width: 2),
                Text(
                  _fmtCount(p.downloads),
                  style: TextStyle(fontSize: 10.5, color: AColors.faint),
                ),
                const SizedBox(width: QSpace.sm),
                if (p.version.isNotEmpty)
                  Text(
                    'v${p.version}',
                    style: TextStyle(fontSize: 10.5, color: AColors.faint),
                  ),
                const Spacer(),
                if (_mineOnly)
                  GestureDetector(
                    onTap: () => _remove(p),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AColors.dangerSoft,
                        borderRadius: BorderRadius.circular(QRadius.pill),
                      ),
                      child: Text(
                        '下架',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AColors.danger,
                        ),
                      ),
                    ),
                  )
                else
                  GestureDetector(
                    onTap: () => _download(p),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AColors.accent,
                        borderRadius: BorderRadius.circular(QRadius.pill),
                      ),
                      child: const Text(
                        '安装',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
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