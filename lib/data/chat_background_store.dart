// 对话背景配置持久化 —— 照一代 ChatBackgroundStore。
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/chat/chat_background.dart';

class ChatBackgroundStore extends ChangeNotifier {
  ChatBackgroundStore._();
  static final ChatBackgroundStore instance = ChatBackgroundStore._();

  static const _kType = 'chat_bg_type_v1';
  static const _kImage = 'chat_bg_image_v1';
  static const _kAnimated = 'chat_bg_animated_v1';
  static const _kVideo = 'chat_bg_video_v1';
  static const _kVolume = 'chat_bg_volume_v1';
  static const _kSpeed = 'chat_bg_speed_v1';
  static const _kDim = 'chat_bg_dim_v1';

  ChatBackgroundConfig _config = const ChatBackgroundConfig();
  ChatBackgroundConfig get config => _config;

  Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    _config = ChatBackgroundConfig(
      type: _typeFrom(sp.getString(_kType)),
      imagePath: sp.getString(_kImage) ?? '',
      animatedId: sp.getString(_kAnimated) ?? 'aurora',
      videoPath: sp.getString(_kVideo) ?? '',
      videoVolume: sp.getInt(_kVolume) ?? 0,
      speed: sp.getDouble(_kSpeed) ?? 1.0,
      dim: sp.getDouble(_kDim) ?? 0.0,
    );
  }

  ChatBackgroundType _typeFrom(String? s) => switch (s) {
        'image' => ChatBackgroundType.image,
        'animated' => ChatBackgroundType.animated,
        'video' => ChatBackgroundType.video,
        _ => ChatBackgroundType.none,
      };

  String _typeStr(ChatBackgroundType t) => switch (t) {
        ChatBackgroundType.image => 'image',
        ChatBackgroundType.animated => 'animated',
        ChatBackgroundType.video => 'video',
        ChatBackgroundType.none => 'none',
      };

  Future<void> save(ChatBackgroundConfig c) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kType, _typeStr(c.type));
    await sp.setString(_kImage, c.imagePath);
    await sp.setString(_kAnimated, c.animatedId);
    await sp.setString(_kVideo, c.videoPath);
    await sp.setInt(_kVolume, c.videoVolume);
    await sp.setDouble(_kSpeed, c.speed);
    await sp.setDouble(_kDim, c.dim);
    _config = c;
    notifyListeners(); // 对话页监听到后立即换背景（视频/图片才会真正加载）
  }
}