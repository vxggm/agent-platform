// 对话背景设置页 —— 选图片/动态/视频背景，照一代 ThemeSettingsBackgroundTab。
library;

import 'dart:io' show Directory, File;

import 'package:flutter/material.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/chat_background_store.dart';
import '../../theme/theme_store.dart';
import '../chat/chat_background.dart';
import '../design/q_design.dart';

class BackgroundSettingsPage extends StatefulWidget {
  const BackgroundSettingsPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<BackgroundSettingsPage> createState() => _BackgroundSettingsPageState();
}

class _BackgroundSettingsPageState extends State<BackgroundSettingsPage> {
  late ChatBackgroundConfig _cfg;

  @override
  void initState() {
    super.initState();
    _cfg = ChatBackgroundStore.instance.config;
  }

  Future<void> _save(ChatBackgroundConfig next) async {
    await ChatBackgroundStore.instance.save(next);
    if (!mounted) return;
    setState(() => _cfg = next);
  }

  Future<void> _pickMedia(bool video) async {
    final XFile? file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: video ? '视频' : '图片', extensions: video
            ? ['mp4', 'mov', 'webm', 'mkv']
            : ['jpg', 'jpeg', 'png', 'gif', 'webp']),
      ],
    );
    if (file == null) return;

    // 【2026-12-12 修「视频背景无效」根因】
    //   Android 的 file_selector 走 SAF，file.path 可能是 content:// URI，
    //   video_player 的 VideoPlayerController.file(File(path)) 打不开 content://
    //   → 永远黑屏。这里统一读字节拷进 App 私有目录，存真实文件路径。
    //   XFile.readAsBytes() 在 SAF 下依然可用，跨平台一致。
    String savedPath = file.path;
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory('${support.path}/backgrounds');
      if (!await dir.exists()) await dir.create(recursive: true);
      final ext = _extOf(file.name) ?? (video ? 'mp4' : 'png');
      final target = '${dir.path}/bg_${DateTime.now().millisecondsSinceEpoch}.$ext';
      final bytes = await file.readAsBytes();
      await File(target).writeAsBytes(bytes, flush: true);
      savedPath = target;
    } catch (e) {
      // 拷贝失败就退回原 path（桌面端本来就是真实路径，不会走到这里失败）
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('媒体拷贝失败，直接使用原路径：$e')),
      );
    }

    await _save(_cfg.copyWith(
      type: video ? ChatBackgroundType.video : ChatBackgroundType.image,
      videoPath: video ? savedPath : _cfg.videoPath,
      imagePath: video ? _cfg.imagePath : savedPath,
    ));
  }

  /// 从文件名取扩展名（小写，无点）。
  String? _extOf(String name) {
    final i = name.lastIndexOf('.');
    if (i < 0 || i == name.length - 1) return null;
    return name.substring(i + 1).toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '对话背景',
      subtitle: '图片 · 动态 · 视频',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(QSpace.page, QSpace.md, QSpace.page, QSpace.xxl),
        children: [
          const QSectionTitle('背景类型'),
          QCard(child: Column(
            children: [
              for (final t in [
                (ChatBackgroundType.none, Icons.block, '无背景'),
                (ChatBackgroundType.image, Icons.image_outlined, '图片'),
                (ChatBackgroundType.animated, Icons.auto_awesome, '动态'),
                (ChatBackgroundType.video, Icons.videocam_outlined, '视频'),
              ])
                ListTile(
                  leading: Icon(t.$2, size: 20,
                      color: _cfg.type == t.$1 ? AColors.accent : AColors.muted),
                  title: Text(t.$3, style: TextStyle(
                      fontSize: 14,
                      color: _cfg.type == t.$1 ? AColors.accent : AColors.ink,
                      fontWeight: _cfg.type == t.$1 ? FontWeight.w600 : FontWeight.normal)),
                  trailing: _cfg.type == t.$1
                      ? Icon(Icons.check, size: 18, color: AColors.accent)
                      : null,
                  onTap: () {
                    if (t.$1 == ChatBackgroundType.image || t.$1 == ChatBackgroundType.video) {
                      _pickMedia(t.$1 == ChatBackgroundType.video);
                    } else {
                      _save(_cfg.copyWith(type: t.$1));
                    }
                  },
                ),
            ],
          )),
          const SizedBox(height: QSpace.lg),

          if (_cfg.type == ChatBackgroundType.image) ...[
            const QSectionTitle('图片'),
            QCard(child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('当前：${_cfg.imagePath.isEmpty ? "未选择" : _cfg.imagePath}',
                    style: TextStyle(fontSize: 12, color: AColors.muted)),
                const SizedBox(height: QSpace.sm),
                OutlinedButton.icon(
                  onPressed: () => _pickMedia(false),
                  icon: const Icon(Icons.image, size: 16),
                  label: const Text('选择图片'),
                ),
              ],
            )),
            const SizedBox(height: QSpace.lg),
          ],

          if (_cfg.type == ChatBackgroundType.video) ...[
            const QSectionTitle('视频'),
            QCard(child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('当前：${_cfg.videoPath.isEmpty ? "未选择" : _cfg.videoPath}',
                    style: TextStyle(fontSize: 12, color: AColors.muted)),
                const SizedBox(height: QSpace.sm),
                OutlinedButton.icon(
                  onPressed: () => _pickMedia(true),
                  icon: const Icon(Icons.videocam, size: 16),
                  label: const Text('选择视频'),
                ),
                const SizedBox(height: QSpace.md),
                Text('音量：${_cfg.videoVolume}%',
                    style: TextStyle(fontSize: 12, color: AColors.inkSoft)),
                Slider(
                  value: _cfg.videoVolume.toDouble(),
                  min: 0, max: 100, divisions: 10,
                  onChanged: (v) => _save(_cfg.copyWith(videoVolume: v.round())),
                ),
              ],
            )),
            const SizedBox(height: QSpace.lg),
          ],

          if (_cfg.type == ChatBackgroundType.animated) ...[
            const QSectionTitle('动态背景'),
            QCard(child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(spacing: QSpace.sm, runSpacing: QSpace.sm, children: [
                  for (final b in kAnimatedBackgrounds)
                    ChoiceChip(
                      label: Text(b.$2),
                      selected: _cfg.animatedId == b.$1,
                      onSelected: (_) => _save(_cfg.copyWith(animatedId: b.$1)),
                    ),
                ]),
                const SizedBox(height: QSpace.md),
                Text('速度：${_cfg.speed.toStringAsFixed(1)}×',
                    style: TextStyle(fontSize: 12, color: AColors.inkSoft)),
                Slider(
                  value: _cfg.speed.clamp(0.2, 3.0),
                  min: 0.2, max: 3.0, divisions: 14,
                  onChanged: (v) => _save(_cfg.copyWith(speed: v)),
                ),
              ],
            )),
            const SizedBox(height: QSpace.lg),
          ],

          const QSectionTitle('压暗遮罩'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('压暗背景让文字更清晰：${(_cfg.dim * 100).round()}%',
                  style: TextStyle(fontSize: 12, color: AColors.inkSoft)),
              Slider(
                value: _cfg.dim.clamp(0.0, 0.85),
                min: 0, max: 0.85, divisions: 17,
                onChanged: (v) => _save(_cfg.copyWith(dim: v)),
              ),
            ],
          )),
        ],
      ),
    );
  }
}