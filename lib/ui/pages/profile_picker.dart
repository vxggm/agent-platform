// 方案选择器（底部弹层）+ 方案管理页。
//
// 【为什么需要它】
//   主人反馈：输入区点模型直接跳进配置页要重配一遍。
//   一代 ApiConfigActivity 的做法是「点一条即切换」，「编辑」才进配置页。
//   二代把「选择」和「编辑」混成一个动作，所以每次换模型都得重填 key。
//
// 【数据来源】
//   ConfigStore.loadProfiles / loadActiveProfileName / setActiveProfile /
//   upsertProfile / removeProfile —— 存储层早已写好（v2 多方案 + v1 自动升级），
//   此前没有任何 UI 读它。
//
// 【控件】
//   全部用二代已有控件：QCard / QButton / QDialog / QSectionTitle / QEmpty，
//   保持 Q 弹圆角风格，不引入新视觉。
import 'package:flutter/material.dart';

import '../../ai/ai_client.dart';
import '../../ai/models.dart';
import '../../data/config_store.dart';
import 'ai_config_page.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

/// 弹出方案选择器。
///
/// 返回选中的方案名；用户点「管理方案」或关闭时返回 null。
Future<String?> showProfilePicker(
  BuildContext context, {
  required List<ProviderProfile> profiles,
  required String? activeName,
  VoidCallback? onManage,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _ProfileSheet(
      profiles: profiles,
      activeName: activeName,
      onManage: onManage,
    ),
  );
}

class _ProfileSheet extends StatelessWidget {
  const _ProfileSheet({
    required this.profiles,
    required this.activeName,
    this.onManage,
  });

  final List<ProviderProfile> profiles;
  final String? activeName;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    return Container(
      margin: const EdgeInsets.all(10),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottom),
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(QRadius.sheet),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QSectionTitle('选择方案'),
          const SizedBox(height: 6),
          Text(
            profiles.isEmpty
                ? '还没有保存任何方案。点下方「管理方案」新建一条。'
                : '点一条即可切换，不会改动已保存的配置。',
            style: TextStyle(fontSize: 12, color: AColors.muted),
          ),
          const SizedBox(height: 14),
          if (profiles.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.5,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: profiles.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  final p = profiles[i];
                  return _ProfileTile(
                    profile: p,
                    active: p.name == activeName,
                    onTap: () => Navigator.of(context).pop(p.name),
                  );
                },
              ),
            ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: QButton(
                  label: '管理方案',
                  style: QButtonStyle.outline,
                  pill: true,
                  expand: true,
                  onTap: () {
                    Navigator.of(context).pop();
                    onManage?.call();
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: QButton(
                  label: '关闭',
                  pill: true,
                  expand: true,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 一条方案卡片：名称 + 协议/模型摘要 + 选中态。
///
/// 选中态用左侧 4px 色条而不是整卡变色：深色模式下整卡变色会把文字压暗，
/// 色条既明确又不影响可读性。
class _ProfileTile extends StatelessWidget {
  const _ProfileTile({
    required this.profile,
    required this.active,
    required this.onTap,
  });

  final ProviderProfile profile;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return QCard(
      onTap: onTap,
      padding: EdgeInsets.zero,
      border: true,
      shadow: false,
      child: Row(
        children: [
          Container(
            width: 4,
            height: 58,
            decoration: BoxDecoration(
              color: active ? AColors.accent : Colors.transparent,
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(QRadius.card),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          profile.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink,
                          ),
                        ),
                      ),
                      if (active)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AColors.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '使用中',
                            style: TextStyle(
                              fontSize: 11,
                              color: AColors.accent,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    profile.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: AColors.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 「方案管理」页：列表 + 切换 + 重命名 + 删除 + 新建。
///
/// 只做存储层已有的能力；协议/模型字段的编辑仍交给 AiConfigPage。
class ProfileManagePage extends StatefulWidget {
  const ProfileManagePage({super.key, this.onBack, this.onEditProfile});

  final VoidCallback? onBack;

  /// 点「编辑」「新建」时交给调用方跳配置页（可选）。
  ///
  /// 【为什么默认内置跳转】
  ///   编辑必须带方案名和已有配置进 AiConfigPage，外部调用方
  ///   还得转发一次状态，容易漏。默认用 MaterialPageRoute
  ///   直接推 AiConfigPage，保存后 pop 回来自动刷新列表。
  final void Function(ProviderProfile profile)? onEditProfile;

  @override
  State<ProfileManagePage> createState() => _ProfileManagePageState();
}

class _ProfileManagePageState extends State<ProfileManagePage> {
  List<ProviderProfile> _profiles = const [];
  String? _active;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await ConfigStore.loadProfiles();
    final active = await ConfigStore.loadActiveProfileName();
    if (!mounted) return;
    setState(() {
      _profiles = list;
      _active = active;
      _loading = false;
    });
  }

  /// 打开配置页编辑某方案（或新建）。
  ///
  /// 【为什么用 Navigator.push 而不是 AppShell 的栈】
  ///   编辑页需要带 4 个初始值 + 方案名，走 AppShell 要在 main.dart
  ///   挂一堆可空状态。MaterialPageRoute 是标准的 Flutter 传参方式，
  ///   pop 回来 initState 不重跑没关系 —— await 拿到结果后手动 _load()。
  Future<void> _openEditor([ProviderProfile? profile]) async {
    if (widget.onEditProfile != null) {
      widget.onEditProfile!(profile ?? _profiles.first);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => AiConfigPage(
        profileName: profile?.name,
        initialKind: profile?.config.kind ?? ProviderKind.openaiChat,
        initialBaseUrl: profile?.config.baseUrl ?? '',
        initialApiKey: profile?.config.apiKey ?? '',
        initialModel: profile?.config.model ?? '',
        // 【必须带】把该方案已配的模型原样带进配置页，
        //   否则一进编辑页 _configuredModels 就是空的，
        //   保存时会把多模型列表整段写没（用过的 key/模型全丢）。
        initialModels: profile?.models ?? const <ModelProfile>[],
      ),
    ));
    // 回来后刷新（保存/没保存都可能变了）
    await _load();
  }

  Future<void> _activate(ProviderProfile p) async {
    await ConfigStore.setActiveProfile(p.name);
    await _load();
  }

  /// 【2026-12-10】直接切换某方案的当前模型（点卡片上的模型 chip）。
  /// withCurrentModel 只改 config.model、不动 models 列表，写回后刷新。
  Future<void> _switchModel(ProviderProfile p, ModelProfile m) async {
    await ConfigStore.upsertProfile(p.withCurrentModel(m.id));
    await _load();
  }

  Future<void> _remove(ProviderProfile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除方案',
        message: '确定删除「${p.name}」？该方案的密钥与模型设置会一并移除。',
        confirmText: '删除',
        danger: true,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    await ConfigStore.removeProfile(p.name);
    await _load();
  }

  Future<void> _rename(ProviderProfile p) async {
    final ctrl = TextEditingController(text: p.name);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => QDialog(
        title: '重命名方案',
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '方案名称'),
        ),
        confirmText: '保存',
        onConfirm: () => Navigator.of(context).pop(ctrl.text.trim()),
        onCancel: () => Navigator.of(context).pop(),
      ),
    );
    if (name == null || name.isEmpty || name == p.name) return;
    // 存储层以 name 为主键，改名 = 先删旧名再写新名
    await ConfigStore.removeProfile(p.name);
    await ConfigStore.upsertProfile(p.copyWith(name: name));
    if (_active == p.name) await ConfigStore.setActiveProfile(name);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '方案管理',
      subtitle: '多套渠道配置，随时切换',
      onBack: widget.onBack,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (_profiles.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: QEmpty(
                      icon: Icons.tune,
                      text: '还没有方案\n新建一个，填好接口地址和密钥即可',
                    ),
                  )
                else
                  for (final p in _profiles) ...[
                    QCard(
                      // 【2026-12-10】大卡片可点切换：点卡片=激活该方案，
                      // 不再只有进编辑页一条路（下面「编辑」chip 才是编辑）。
                      onTap: () => _activate(p),
                      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  p.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: AColors.ink,
                                  ),
                                ),
                              ),
                              if (p.name == _active)
                                Text(
                                  '使用中',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: AColors.accent,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            p.subtitle,
                            style: TextStyle(
                              fontSize: 12,
                              color: AColors.muted,
                            ),
                          ),
                          // 【照二代 provider 卡片】把本方案的模型摊出来，
                          //   而不是只留一句「共 N 模型」——管理页就是来看
                          //   到底挂了哪些模型的。
                          if (p.effectiveModels.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final m in p.effectiveModels)
                                  GestureDetector(
                                    // 【2026-12-10】点模型 chip 直接切换该方案的当前模型，
                                    // 不用进编辑页。写回 models 列表持久化。
                                    onTap: m.id == p.config.model
                                        ? null
                                        : () => _switchModel(p, m),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: m.id == p.config.model
                                            ? AColors.accentSoft
                                            : AColors.surfaceAlt,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: m.id == p.config.model
                                            ? null
                                            : Border.all(
                                                color: AColors.line.withValues(
                                                    alpha: 0.6)),
                                      ),
                                      child: Text(
                                        m.displayName,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: m.id == p.config.model
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                          color: m.id == p.config.model
                                              ? AColors.accent
                                              : AColors.inkSoft,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            children: [
                              _chip('切换', () => _activate(p)),
                              _chip('编辑',
                                  () => _openEditor(p)),
                              _chip('重命名', () => _rename(p)),
                              _chip('删除', () => _remove(p), danger: true),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                const SizedBox(height: 16),
                QButton(
                  label: '新建方案',
                  icon: Icons.add,
                  pill: true,
                  expand: true,
                  onTap: () => _openEditor(
                    ProviderProfile(
                      name: '新方案 ${_profiles.length + 1}',
                      // ProviderConfig 的 kind/baseUrl/apiKey/model 都是 required，
                      // 不能写 ProviderConfig() 空构造。
                      //
                      // 【为什么每次都建全新的空壳，不再借用 _profiles.first】
                      //   以前「新建」会抄上一条方案的 config，连 baseUrl/apiKey
                      //   一起继承 —— 结果新建出来的方案直接带着别人的 key，
                      //   既容易误以为配好了，也是凭据扩散。
                      config: const ProviderConfig(
                        kind: ProviderKind.openaiChat,
                        baseUrl: '',
                        apiKey: '',
                        model: '',
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _chip(String label, VoidCallback onTap, {bool danger = false}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: danger ? AColors.dangerSoft : AColors.surfaceAlt,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: danger ? AColors.danger : AColors.inkSoft,
          ),
        ),
      ),
    );
  }
}