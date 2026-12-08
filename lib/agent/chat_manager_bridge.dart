// 聊天管理桥 —— 对齐二代 StandardChatManagerTool（PUBLIC 核心项）。
//
// 【为什么要桥接】
//   会话状态在 main.dart 的 _sessions / _chat / _openSession / _newSession 里，
//   ToolRegistry 在 agent/ 层，拿不到 UI 状态，也不能反向 import main。
//   定义抽象接口，由 main.dart._attachAgent 注入实现（沿用 onPublishPlugin 模式）。
//
// 【对齐二代的 PUBLIC 核心工具】
//   newChat / switchChat / deleteChat / renameChat / listChats / findChat /
//   getMessages / getMessagesRange / sendMessage / agentStatus
//
// 【切会话延后提交】
//   switchChat 返回 "pending" 语义即可，实际切换由 main 实现里
//   在 AgentDoneEvent 收尾后执行（避免流式输出中被换掉导致 UI 错乱）。
library;

/// 一条供 AI 读取的会话摘要。
class ChatSummary {
  const ChatSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.messageCount,
    required this.preview,
    this.isCurrent = false,
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final int messageCount;
  final String preview;
  final bool isCurrent;
}

/// 一条供 AI 读取的消息。
class ChatMessageView {
  const ChatMessageView({
    required this.id,
    required this.role,
    required this.content,
    this.createdAt,
  });

  final String id;
  final String role;
  final String content;
  final DateTime? createdAt;
}

/// 聊天管理桥接口。main.dart 实现并注入 ToolRegistry。
abstract class ChatManagerBridge {
  /// 新建会话（可不立刻切过去）。
  Future<String> newChat({String? title});

  /// 切换当前会话（实现里应延后到本轮结束后执行）。
  Future<String> switchChat(String idOrTitle);

  /// 删除会话。
  Future<String> deleteChat(String idOrTitle);

  /// 改标题。
  Future<String> renameChat(String idOrTitle, String newTitle);

  /// 列出所有会话（给 AI 看）。
  Future<List<ChatSummary>> listChats();

  /// 按标题/ id 模糊找会话。
  Future<List<ChatSummary>> findChat(String query);

  /// 读某会话的消息。
  Future<List<ChatMessageView>> getMessages(String idOrTitle);

  /// 读消息区间（含，0 起）。
  Future<List<ChatMessageView>> getMessagesRange(
    String idOrTitle,
    int start,
    int end,
  );

  /// 往某会话发一条消息并触发 AI 回复（高级，默认可不实现）。
  Future<String> sendMessage(String idOrTitle, String text);

  /// 当前 Agent 状态（是否正忙、当前会话）。
  Future<String> agentStatus();
}