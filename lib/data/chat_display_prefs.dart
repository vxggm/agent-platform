// 对话界面显示偏好 —— 存在 SharedPreferences，跨会话/重启保留。
//
// 【为什么单独一个文件】
//   目前只有一个「显示消息时间戳」开关，但这类界面开关一定会越来越多
//   （思考默认展开、工具默认展开、气泡透明度……）。
//   集中在一个 key 前缀下，方便将来批量管理/重置。
//
// 【为什么不用 ConfigStore】
//   ConfigStore 管的是「模型/接口」配置（baseUrl、apiKey、model），
//   属于**连接凭据**；这里是**纯界面观感**。
//   混在一起会让「重置接口配置」意外清掉界面偏好，反之亦然。
import 'package:shared_preferences/shared_preferences.dart';

/// 对话界面显示偏好。
class ChatDisplayPrefs {
  const ChatDisplayPrefs._();

  static const String _keyShowTimestamp = 'chat_display_show_timestamp_v1';

  /// 是否在 AI 气泡下方显示消息时间戳。
  ///
  /// 【默认 false（照抄 Operit2 的默认值）】
  ///   真源 MessageHeaderMetadata 里这个开关默认关闭。
  ///   连续对话时每条都挂一个 14:32 是纯噪声 ——
  ///   用户真正需要的是「这条是多久以前说的」，而不是每条都精确到分。
  ///   想要的人自己从加号面板打开。
  static Future<bool> loadShowTimestamp() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_keyShowTimestamp) ?? false;
  }

  /// 保存开关。
  static Future<void> saveShowTimestamp(bool value) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_keyShowTimestamp, value);
  }
}