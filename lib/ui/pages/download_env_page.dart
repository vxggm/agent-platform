// 下载环境页 —— Cocoon AI OS rootfs 下载/安装入口。
//
// 【状态 2026-12-04】下载/解包链路已整体拆除，等待重做。
//   现状：页面壳 + 状态卡片保留，「下载并安装」按钮暂不可用。
//   重做说明见 docs/交接文档-2026-12-04-下载器重做.md（唯一交接入口）。
import 'package:flutter/material.dart';

import '../../ai/cocoon_env_catalog.dart';
import '../design/q_design.dart';
import '../../theme/theme_store.dart';

class DownloadEnvPage extends StatefulWidget {
  const DownloadEnvPage({
    super.key,
    required this.workspaceDir,
    this.onBack,
    this.onInstalled,
  });

  final String workspaceDir;
  final VoidCallback? onBack;
  final VoidCallback? onInstalled;

  @override
  State<DownloadEnvPage> createState() => _DownloadEnvPageState();
}

class _DownloadEnvPageState extends State<DownloadEnvPage> {
  bool _installed = false;

  EnvCard? get _card => CocoonEnvCatalog.cardForThisDevice();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    final card = _card;
    if (card == null) return;
    setState(() {
      _installed = card.installed(CocoonEnvCatalog.rootfsDir(widget.workspaceDir));
    });
  }

  @override
  Widget build(BuildContext context) {
    final card = _card;
    return QScaffold(
      title: '下载环境',
      subtitle: 'Cocoon AI OS · rootfs',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(QSpace.page, 0, QSpace.page, QSpace.xxl),
        children: [
          const QSectionTitle('本机适用'),
          if (card == null)
            QCard(
              child: Column(children: [
                Icon(Icons.desktop_windows_outlined, size: 40, color: AColors.muted),
                SizedBox(height: QSpace.md),
                Text('当前平台不需要下载 rootfs（桌面走系统 shell）',
                    style: TextStyle(color: AColors.ink)),
              ]),
            )
          else
            QCard(
              padding: EdgeInsets.zero,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.all(QSpace.lg),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.memory_outlined, color: AColors.teal, size: 22),
                      const SizedBox(width: QSpace.sm),
                      Expanded(child: Text(card.title,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AColors.ink))),
                    ]),
                    const SizedBox(height: QSpace.md),
                    Text(card.desc, style: TextStyle(fontSize: 13, color: AColors.muted, height: 1.5)),
                    const SizedBox(height: QSpace.md),
                    Wrap(spacing: QSpace.sm, runSpacing: QSpace.sm, children: [
                      _chip('ABI: ${CocoonEnvCatalog.abiKey}'),
                      _chip(card.sizeText),
                      _chip(_installed ? '已安装' : '未安装',
                          color: _installed ? AColors.success : AColors.amber),
                    ]),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.all(QSpace.md),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AColors.muted,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.download),
                      label: const Text('下载链路重做中，暂不可用'),
                      onPressed: null,
                    ),
                  ),
                ),
              ]),
            ),
          const SizedBox(height: QSpace.lg),
          const QSectionTitle('说明'),
          QCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('· rootfs 是 AI 终端与 proot 容器的底层系统',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· 下载链路重做中：见 docs/交接文档-2026-12-04-下载器重做.md',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _chip(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: (color ?? AColors.muted).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(text, style: TextStyle(fontSize: 11, color: color ?? AColors.muted)),
      );
}