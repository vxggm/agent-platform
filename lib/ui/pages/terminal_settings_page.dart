// 终端设置页 —— 字号 / 字体自定义（TerminalPrefs 持久化）。
//
// 【主人 2026-12-06】设置 → 终端设置 进这里，不是跳终端本身。
//   · 字号：步进器（- / 值 / +），范围 9~28，保存即生效
//   · 字体：预设单选（系统 monospace / Roboto Mono / JetBrains Mono…）
//   TerminalPage 进入时读 prefs 应用；本页改动立即写盘。
import 'package:flutter/material.dart';

import '../../data/terminal_prefs.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class TerminalSettingsPage extends StatefulWidget {
  const TerminalSettingsPage({super.key, this.onBack});

  final VoidCallback? onBack;

  @override
  State<TerminalSettingsPage> createState() => _TerminalSettingsPageState();
}

class _TerminalSettingsPageState extends State<TerminalSettingsPage> {
  int _fontSize = TerminalPrefs.defaultFontSize;
  String _fontFamily = 'monospace';
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    TerminalPrefs.loadFontSize().then((v) {
      if (mounted) setState(() { _fontSize = v; _loaded = true; });
    });
    TerminalPrefs.loadFontFamily().then((v) {
      if (mounted) setState(() => _fontFamily = v);
    });
  }

  Future<void> _saveFontSize(int v) async {
    setState(() => _fontSize = v);
    await TerminalPrefs.saveFontSize(v);
  }

  Future<void> _saveFontFamily(String f) async {
    setState(() => _fontFamily = f);
    await TerminalPrefs.saveFontFamily(f);
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '终端设置',
      subtitle: '字号与字体 · 保存后下次打开终端生效',
      onBack: widget.onBack,
      child: _loaded
          ? ListView(
              padding: const EdgeInsets.all(QSpace.page),
              children: [
                // ---------------- 字号 ----------------
                _sectionCard(
                  title: '终端字号',
                  child: Row(
                    children: [
                      _stepBtn(Icons.remove, () {
                        if (_fontSize > TerminalPrefs.minFontSize) {
                          _saveFontSize(_fontSize - 1);
                        }
                      }),
                      Expanded(
                        child: Center(
                          // 用当前字体实字号预览
                          child: Text(
                            '$_fontSize',
                            style: TextStyle(
                              fontSize: _fontSize.toDouble() + 8,
                              fontFamily: _fontFamily,
                              color: AColors.ink,
                            ),
                          ),
                        ),
                      ),
                      _stepBtn(Icons.add, () {
                        if (_fontSize < TerminalPrefs.maxFontSize) {
                          _saveFontSize(_fontSize + 1);
                        }
                      }),
                    ],
                  ),
                ),
                const SizedBox(height: QSpace.lg),
                // ---------------- 预览 ----------------
                _sectionCard(
                  title: '预览',
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(QSpace.md),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0B0E13),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '~ \$ ls -la\nbuild/  lib/  pubspec.yaml\n~ \$ python3 -V\nPython 3.11',
                      style: TextStyle(
                        fontSize: _fontSize.toDouble(),
                        fontFamily: _fontFamily,
                        color: const Color(0xFFC3D2C8),
                        height: 1.6,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: QSpace.lg),
                // ---------------- 字体 ----------------
                _sectionCard(
                  title: '终端字体',
                  child: Column(
                    children: [
                      for (final (label, family) in TerminalPrefs.fontPresets)
                        _fontRow(label, family),
                    ],
                  ),
                ),
              ],
            )
          : const Center(child: CircularProgressIndicator()),
    );
  }

  Widget _sectionCard({required String title, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(QSpace.lg),
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(QRadius.card),
        border: Border.all(color: AColors.lineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AColors.ink,
            ),
          ),
          const SizedBox(height: QSpace.md),
          child,
        ],
      ),
    );
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: AColors.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 20, color: AColors.accent),
      ),
    );
  }

  Widget _fontRow(String label, String family) {
    final selected = _fontFamily == family;
    return InkWell(
      onTap: () => _saveFontFamily(family),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 18,
              color: selected ? AColors.accent : AColors.muted,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontFamily: family,
                  color: selected ? AColors.ink : AColors.inkSoft,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}