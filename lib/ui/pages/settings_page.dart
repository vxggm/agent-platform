// 设置页（SETTINGS）。全新圆角 Q 弹设计，分组卡片 + 设置行。
//
// 【分区】——按「用户最常改」到「最不常改」排序：
//   1. 账号（头像 / 昵称 / 钱包余额）
//   2. 外观（7 主色选择器 + 深色模式 + 跟随系统 + 旧款 UI）
//   3. 模型与渠道（默认渠道 / 思考强度 / 生图配置）
//   4. 终端与沙箱（字号 / 默认系统 / 重装）
//   5. 存储（会话占用 / 缓存清理 / 数据迁移）
//   6. 关于（版本 / 开源许可 / 日志）
//
// 【7 主色选择器】照搬 Android 侧 AccentTheme 的 7 个 id 与颜色，
//   横排小圆点，选中的加一圈描边 + 轻微放大（Q 弹）。
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/config_store.dart';
import '../../theme/palette.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.onBack,
    this.onOpenProfile,
    this.onOpenWallet,
    this.onOpenOfficialModels,
    this.onOpenModelChannels,
    this.onOpenMcpSettings,
    this.onOpenImageGen,
    this.onOpenTerminal,
    this.onOpenStorage,
    this.onOpenMigration,
    this.onOpenAbout,
    this.onOpenLog,
    this.onOpenDownloadEnv,
    this.onOpenBuiltinService,
    this.onOpenBackground,
    this.onOpenSystemManage,
    this.onOpenDeviceLink,
    this.onOpenRemoteWorkspace,
    this.onOpenDeploy,
    this.showDeploy = false,
    this.onOpenBrowser,
    this.onOpenUpdate,
    this.onOpenBuildProfiles,
    this.onOpenMyApps,
    this.version = '6.0.0',
  });

  final VoidCallback? onBack;
  final VoidCallback? onOpenProfile;
  final VoidCallback? onOpenWallet;
  final VoidCallback? onOpenOfficialModels;
  final VoidCallback? onOpenModelChannels;
  final VoidCallback? onOpenMcpSettings;
  final VoidCallback? onOpenImageGen;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenStorage;
  final VoidCallback? onOpenMigration;
  final VoidCallback? onOpenAbout;
  final VoidCallback? onOpenLog;
  final VoidCallback? onOpenDownloadEnv;
  final VoidCallback? onOpenBuiltinService;
  final VoidCallback? onOpenBackground;
  final VoidCallback? onOpenSystemManage;
 final VoidCallback? onOpenDeviceLink;
    final VoidCallback? onOpenRemoteWorkspace;
    final VoidCallback? onOpenDeploy;
  final VoidCallback? onOpenBuildProfiles;
  final VoidCallback? onOpenMyApps;

  /// 部署服务入口是否可见：dsh 依赖 proot，仅 Android arm64 支持。
  final bool showDeploy;
  final VoidCallback? onOpenBrowser;
  final VoidCallback? onOpenUpdate;
  final String version;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  // build() 里历史用裸字段名（原 StatelessWidget 写法），这里转发到 widget.xxx。
  String get version => widget.version;
  VoidCallback? get onBack => widget.onBack;
  VoidCallback? get onOpenProfile => widget.onOpenProfile;
  VoidCallback? get onOpenWallet => widget.onOpenWallet;
  VoidCallback? get onOpenOfficialModels => widget.onOpenOfficialModels;
  VoidCallback? get onOpenModelChannels => widget.onOpenModelChannels;
  VoidCallback? get onOpenMcpSettings => widget.onOpenMcpSettings;
  VoidCallback? get onOpenImageGen => widget.onOpenImageGen;
  VoidCallback? get onOpenTerminal => widget.onOpenTerminal;
  VoidCallback? get onOpenStorage => widget.onOpenStorage;
  VoidCallback? get onOpenMigration => widget.onOpenMigration;
  VoidCallback? get onOpenAbout => widget.onOpenAbout;
  VoidCallback? get onOpenLog => widget.onOpenLog;
  VoidCallback? get onOpenDownloadEnv => widget.onOpenDownloadEnv;
  VoidCallback? get onOpenBuiltinService => widget.onOpenBuiltinService;
  VoidCallback? get onOpenBackground => widget.onOpenBackground;
  VoidCallback? get onOpenSystemManage => widget.onOpenSystemManage;
  VoidCallback? get onOpenDeviceLink => widget.onOpenDeviceLink;
  VoidCallback? get onOpenRemoteWorkspace => widget.onOpenRemoteWorkspace;
  VoidCallback? get onOpenDeploy => widget.onOpenDeploy;
  bool get showDeploy => widget.showDeploy;
  VoidCallback? get onOpenBrowser => widget.onOpenBrowser;
  VoidCallback? get onOpenUpdate => widget.onOpenUpdate;
  VoidCallback? get onOpenBuildProfiles => widget.onOpenBuildProfiles;
  VoidCallback? get onOpenMyApps => widget.onOpenMyApps;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();

    return QScaffold(
      title: '设置',
      subtitle: 'v$version',
      onBack: onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          QSpace.page,
          0,
          QSpace.page,
          QSpace.xxl,
        ),
        children: [
          // ---------------- 账号 ----------------
          QStaggeredIn(
            index: 0,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  QSettingRow(
                    title: '个人信息',
                    subtitle: '昵称、头像与账号安全',
                    icon: Icons.person_outline,
                    showArrow: true,
                    onTap: onOpenProfile,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '钱包',
                    subtitle: '余额与充值记录',
                    icon: Icons.account_balance_wallet_outlined,
                    iconColor: AColors.amber,
                    showArrow: true,
                    onTap: onOpenWallet,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 外观 ----------------
          const QSectionTitle('外观'),
          QStaggeredIn(
            index: 1,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  // 主色选择器
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      QSpace.md,
                      QSpace.md,
                      QSpace.md,
                      QSpace.sm,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '主题色',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AColors.ink,
                          ),
                        ),
                        const SizedBox(height: QSpace.md),
                        _accentPicker(store),
                      ],
                    ),
                  ),
                  _divider(),
                  QSettingRow(
                    title: '深色模式',
                    subtitle: store.isFollowSystem ? '当前跟随系统' : '手动控制',
                    icon: Icons.dark_mode_outlined,
                    iconColor: AColors.violet,
                    trailing: Switch.adaptive(
                      value: store.isDark,
                      activeColor: AColors.accent,
                      onChanged: store.isFollowSystem
                          ? null // 跟随系统时手动开关禁用
                          : (v) => store.setDark(v),
                    ),
                  ),
                  _divider(),
                  QSettingRow(
                    title: '跟随系统',
                    subtitle: '系统切换深色时自动跟随',
                    icon: Icons.brightness_auto_outlined,
                    trailing: Switch.adaptive(
                      value: store.isFollowSystem,
                      activeColor: AColors.accent,
                      onChanged: (v) => store.setFollowSystem(v),
                    ),
                  ),
                  _divider(),
                  QSettingRow(
                    title: '对话背景',
                    subtitle: '图片 / 动态 / 视频背景',
                    icon: Icons.wallpaper_outlined,
                    iconColor: AColors.pink,
                    showArrow: true,
                    onTap: onOpenBackground,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 模型与渠道 ----------------
          const QSectionTitle('模型与渠道'),
          QStaggeredIn(
            index: 2,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
children: [
                   QSettingRow(
                     title: '官方模型',
                     subtitle: '113 个文本模型 · 价格 · 统一密钥',
                     icon: Icons.auto_awesome_outlined,
                     iconColor: AColors.violet,
                     showArrow: true,
                     onTap: onOpenOfficialModels,
                   ),
                    _divider(),
                   QSettingRow(
                     title: '模型渠道',
                     subtitle: '官方渠道与自定义 API',
                     icon: Icons.hub_outlined,
                     iconColor: AColors.teal,
                     showArrow: true,
                     onTap: onOpenModelChannels,
                   ),
                    _divider(),
                   QSettingRow(
                     // 【命名对齐主人定论】
                    // 【命名对齐主人定论】应用市场是一代的（APK/JS 插件包），
                    //   这里是**二代独有的 MCP 插件**，所以标题就叫「MCP 插件」，
                    //   别跟应用市场混。市场入口在这一页顶部的卡片里。
                    title: 'MCP 插件',
                    subtitle: '二代独有：MCP 市场 + 已接入的服务',
                    icon: Icons.cable_outlined,
                    iconColor: AColors.teal,
                    showArrow: true,
                    onTap: onOpenMcpSettings,
                  ),
                   _divider(),
                   QSettingRow(
                     title: '生图配置',
                    subtitle: 'OpenAI 兼容 /images/generations',
                    icon: Icons.image_outlined,
                    iconColor: AColors.pink,
                    showArrow: true,
                    onTap: onOpenImageGen,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 我的应用与编译方案 ----------------
          const QSectionTitle('我的应用'),
          QStaggeredIn(
            index: 13,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  QSettingRow(
                    title: '我的应用',
                    subtitle: 'dex + so + 宿主权限 · 不装 APK 直接运行',
                    icon: Icons.apps_outlined,
                    iconColor: AColors.accent,
                    showArrow: true,
                    onTap: onOpenMyApps,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '编译方案',
                    subtitle: '管理 IDE 编译脚本 · 选中即生效',
                    icon: Icons.build_outlined,
                    iconColor: AColors.teal,
                    showArrow: true,
                    onTap: onOpenBuildProfiles,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 内置服务 ----------------
          const QSectionTitle('内置服务'),
          QStaggeredIn(
            index: 9,
            child: QCard(
              padding: EdgeInsets.zero,
              child: QSettingRow(
                title: 'WorkBuddy 服务',
                subtitle: '签到 · 余额 · 最近使用 · 倍率（本地运行）',
                icon: Icons.auto_awesome_outlined,
                iconColor: AColors.accent,
                showArrow: true,
                onTap: onOpenBuiltinService,
              ),
            ),
          ),
          const SizedBox(height: 12),
          QStaggeredIn(
            index: 10,
            child: QCard(
              padding: EdgeInsets.zero,
              child: QSettingRow(
                title: '设备互联',
                subtitle: '同一 WiFi 下发现附近的手机 · 点对点不经过服务器',
                icon: Icons.devices_other_outlined,
                iconColor: AColors.teal,
                showArrow: true,
                onTap: onOpenDeviceLink,
              ),
            ),
          ),
          const SizedBox(height: 12),
          QStaggeredIn(
            index: 11,
            child: QCard(
              padding: EdgeInsets.zero,
              child: QSettingRow(
                title: '远程工作区',
                subtitle: 'SSH 连接远程服务器 · 给 AI 配 9 个远程工具',
                icon: Icons.dns_outlined,
                iconColor: AColors.violet,
                showArrow: true,
                onTap: onOpenRemoteWorkspace,
              ),
            ),
          ),
          if (showDeploy) ...[
            const SizedBox(height: 12),
            QStaggeredIn(
              index: 11,
              child: QCard(
                padding: EdgeInsets.zero,
                child: QSettingRow(
                  title: '部署服务',
                  subtitle: 'DeepSeek Harness · 常驻 Web 服务（仅 arm64）',
                  icon: Icons.cloud_upload_outlined,
                  iconColor: AColors.amber,
                  showArrow: true,
                  onTap: onOpenDeploy,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          QStaggeredIn(
            index: 12,
            child: QCard(
              padding: EdgeInsets.zero,
              child: QSettingRow(
                title: '浏览器',
                subtitle: 'App 内网页浏览 · 多标签 · 全量汉化',
                icon: Icons.public,
                iconColor: AColors.accent,
                showArrow: true,
                onTap: onOpenBrowser,
              ),
            ),
          ),

          // ---------------- 终端与沙箱 ----------------
          const QSectionTitle('终端与沙箱'),
          QStaggeredIn(
            index: 3,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  QSettingRow(
                    title: '下载环境',
                    subtitle: 'Cocoon AI OS rootfs（AI 终端底层系统）',
                    icon: Icons.download_outlined,
                    iconColor: AColors.success,
                    showArrow: true,
                    onTap: onOpenDownloadEnv,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '系统管理',
                    subtitle: '多 rootfs 切换 · Debian/Alpine/自定义 · AI 可增删',
                    icon: Icons.account_tree_outlined,
                    iconColor: AColors.violet,
                    showArrow: true,
                    onTap: onOpenSystemManage,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '终端设置',
                    subtitle: '字号、配色与快捷键',
                    icon: Icons.terminal,
                    iconColor: AColors.teal,
                    showArrow: true,
                    onTap: onOpenTerminal,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 存储 ----------------
          const QSectionTitle('存储'),
          QStaggeredIn(
            index: 4,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  QSettingRow(
                    title: '存储占用',
                    subtitle: '会话、缓存与沙箱体积',
                    icon: Icons.storage_outlined,
                    showArrow: true,
                    onTap: onOpenStorage,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '数据迁移',
                    subtitle: '导出 / 导入全部数据',
                    icon: Icons.swap_horiz,
                    iconColor: AColors.violet,
                    showArrow: true,
                    onTap: onOpenMigration,
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 关于 ----------------
          const QSectionTitle('关于'),
          QStaggeredIn(
            index: 5,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  QSettingRow(
                    title: '检查更新',
                    subtitle: '当前版本 $version · 检查新版本',
                    icon: Icons.system_update_alt,
                    iconColor: AColors.accent,
                    showArrow: true,
                    onTap: onOpenUpdate,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '关于 Cocoon AI',
                    subtitle: '版本 $version',
                    icon: Icons.info_outline,
                    showArrow: true,
                    onTap: onOpenAbout,
                  ),
                  _divider(),
                  QSettingRow(
                    title: '日志中心',
                    subtitle: '实时日志 · 分页查看 · 一键导出',
                    icon: Icons.description_outlined,
                    showArrow: true,
                    onTap: onOpenLog,
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: QSpace.xxl),
        ],
      ),
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.only(left: 58),
        child: Container(height: 1, color: AColors.lineSoft),
      );

  /// 7 主色选择器。选中的圈加描边 + 轻微放大，按下有 Q 弹。
  Widget _accentPicker(ThemeStore store) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (final t in AccentTheme.values)
          _AccentDot(
            theme: t,
            selected: store.accent == t,
            onTap: () => store.selectAccent(t),
          ),
      ],
    );
  }
}

class _AccentDot extends StatefulWidget {
  const _AccentDot({
    required this.theme,
    required this.selected,
    required this.onTap,
  });

  final AccentTheme theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_AccentDot> createState() => _AccentDotState();
}

class _AccentDotState extends State<_AccentDot> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final main = Color(widget.theme.main);
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: widget.selected ? 1.1 : (_pressed ? 0.9 : 1.0),
        duration: QDur.press,
        curve: QCurves.press,
        child: AnimatedContainer(
          duration: QDur.expand,
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: main,
            shape: BoxShape.circle,
            border: widget.selected
                ? Border.all(color: AColors.surface, width: 3)
                : null,
            boxShadow: widget.selected
                ? <BoxShadow>[
                    BoxShadow(
                      color: main.withValues(alpha: 0.4),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: widget.selected
              ? const Icon(Icons.check, size: 16, color: Colors.white)
              : null,
        ),
      ),
    );
  }
}