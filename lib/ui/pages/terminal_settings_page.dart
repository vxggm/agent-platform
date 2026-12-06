// 终端设置页 —— 字号 / 字体自定义（TerminalPrefs 持久化）。
//
// 【主人 2026-12-06】设置 → 终端设置 进这里，不是跳终端本身。
//   · 字号：步进器（- / 值 / +），范围 9~28，保存即生效
//   · 字体：三选项 —— 终端默认 / 系统默认 / 自行导入（ttf/otf）
//     导入用 file_selector 选文件（Android SAF / Windows 原生对话框
//     / macOS / Linux 全平台一致），FontLoader 动态注册。
//   TerminalPage 进入时读 prefs 应用；本页改动立即写盘。
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

  // ---- 字体导入状态 ----
  String? _importedLabel;   // 已导入字体的显示名（文件名去扩展）
  String? _importedFamily;  // 已导入字体的 family 标识（imported:<名>）
  bool _importing = false;
  String? _importError;

  @override
  void initState() {
    super.initState();
    TerminalPrefs.loadFontSize().then((v) {
      if (mounted) setState(() { _fontSize = v; _loaded = true; });
    });
    TerminalPrefs.loadFontFamily().then((v) async {
      if (!mounted) return;
      setState(() => _fontFamily = v);
      // 恢复已导入字体的显示名 + 若选中的是导入字体则动态加载
      if (v.startsWith(TerminalPrefs.fontImportedPrefix)) {
        final name = v.substring(TerminalPrefs.fontImportedPrefix.length);
        setState(() {
          _importedFamily = v;
          _importedLabel = name;
        });
        await _loadFontFromDisk(name);
      }
    });
  }

  /// 从磁盘加载字体进 engine（FontLoader，跨平台）。
  /// family 名固定为 `imported:<文件名>`，与 prefs 存的一致。
  Future<void> _loadFontFromDisk(String fileName) async {
    try {
      final f = await TerminalPrefs.importedFontFile(fileName);
      if (f == null) {
        setState(() => _importError = '字体文件丢失，请重新导入');
        return;
      }
      final bytes = f.readAsBytesSync();
      final family = '${TerminalPrefs.fontImportedPrefix}$fileName';
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.view(bytes.buffer)));
      await loader.load();
    } catch (e) {
      if (mounted) setState(() => _importError = '字体加载失败：$e');
    }
  }

  /// 选文件 → 落盘 → FontLoader 注册 → 保存 prefs → 应用预览。
  Future<void> _pickAndImportFont() async {
    setState(() {
      _importing = true;
      _importError = null;
    });
    try {
      const type = XTypeGroup(
        label: '字体文件',
        extensions: ['ttf', 'otf'],
      );
      final f = await openFile(acceptedTypeGroups: [type]);
      if (f == null) {
        setState(() => _importing = false);
        return;
      }
      final name = f.name;
      final lower = name.toLowerCase();
      if (!lower.endsWith('.ttf') && !lower.endsWith('.otf')) {
        setState(() {
          _importing = false;
          _importError = '请选择 .ttf 或 .otf 字体文件';
        });
        return;
      }
      // 复制进 App 私有目录
      final dest = await TerminalPrefs.importFont(f.path, name);
      // FontLoader 注册（family = imported:<文件名>）
      final bytes = dest.readAsBytesSync();
      final family = '${TerminalPrefs.fontImportedPrefix}$name';
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.view(bytes.buffer)));
      await loader.load();
      // 保存 + 应用
      await TerminalPrefs.saveFontFamily(family);
      if (!mounted) return;
      setState(() {
        _importedFamily = family;
        _importedLabel = name;
        _fontFamily = family;
        _importing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _importError = '导入失败：$e';
      });
    }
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
                // ---------------- 字体（三选项 + 导入）----------------
                _sectionCard(
                  title: '终端字体',
                  child: Column(
                    children: [
                      _fontRow(
                        '终端默认字体',
                        'xterm 内置等宽字形',
                        TerminalPrefs.fontDefault,
                      ),
                      _fontRow(
                        '系统默认字体',
                        'Android / Windows 系统字体',
                        TerminalPrefs.fontSystem,
                      ),
                      _fontRow(
                        _importedLabel ?? '自行导入字体',
                        _importedLabel != null
                            ? '已导入，点此重新选择'
                            : '选择 .ttf / .otf 文件',
                        _importedFamily ??
                            TerminalPrefs.fontImportedPrefix,
                      ),
                      const SizedBox(height: QSpace.sm),
                      // 导入按钮
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _importing ? null : _pickAndImportFont,
                          icon: _importing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.upload_file_outlined,
                                  size: 16),
                          label: Text(_importing ? '导入中…' : '导入字体文件'),
                        ),
                      ),
                      if (_importError != null) ...[
                        const SizedBox(height: QSpace.sm),
                        Text(
                          _importError!,
                          style: const TextStyle(
                              fontSize: 12, color: AColors.danger),
                        ),
                      ],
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

  Widget _fontRow(String title, String subtitle, String family) {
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      // 预览字体：导入项显示导入字体本身，其余用当前字体
                      fontFamily: family.startsWith(
                              TerminalPrefs.fontImportedPrefix)
                          ? (_importedFamily == family ? family : null)
                          : (family == TerminalPrefs.fontSystem
                              ? family
                              : null),
                      color: selected ? AColors.ink : AColors.inkSoft,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                        fontSize: 11, color: AColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}