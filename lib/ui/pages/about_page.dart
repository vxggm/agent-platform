// 关于页（AppRoute.about）。
//
// 【内容】应用名 + 版本 + 硬凭据（后端 / 官网）+ 说明，纯展示无操作。
//   一代对应「关于」区，二代没有独立页就补上 —— 设置页的「关于」行
//   之前 onTap 传 null，点了没反应。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({
    super.key,
    required this.version,
    this.onBack,
  });

  final String version;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '关于',
      subtitle: 'Workspace2 v$version',
      onBack: onBack ?? () => Navigator.of(context).maybePop(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'AgentPlatform Workspace2',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: AColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '版本 $version（Flutter 全平台）',
                  style: TextStyle(fontSize: 12.5, color: AColors.muted),
                ),
                const SizedBox(height: 12),
                Text(
                  '二代 · 全新 Flutter 实现：流式对话 / 思考链 / 多方案渠道 / '
                  '分支持久化 / 长对话分页 / 论坛账号 / 钱包卡密 / 深色模式。',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: AColors.inkSoft,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '服务地址',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AColors.inkSoft,
                  ),
                ),
                const SizedBox(height: 8),
                for (final t in const [
                  ('后端 API', 'https://agentpad.ddns.ge'),
                  ('官网', 'https://app.agentpad.ddns.ge'),
                  ('卡密购买', 'https://ds.xiaoman.top/liebiao/1BC00D1ED0F813B1'),
                ]) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${t.$1}：',
                          style: TextStyle(fontSize: 12.5, color: AColors.muted),
                        ),
                        Expanded(
                          child: SelectableText(
                            t.$2,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: AColors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}