// 工具模块分块（照 Operit2 preview.49 SystemToolPrompts.rs 的
// SystemToolPromptCategory + tool_visibility 机制）。
//
// 真源：reference/Operit2-2.0.0-preview.49/core/crates/provider/services/
//   src/chat/config/SystemToolPrompts.rs:35-50, 570-585
//   applyToolVisibility：按工具名过滤，某分类被清空则整块丢弃（不发空标题）。
//
// 目的：避免把所有工具 spec 一口气塞进提示词。按模块关掉的整块工具连定义
// 都不发给模型，prompt 长度直接砍掉用不到的块。
import 'tool_types.dart';

class ToolModule {
  const ToolModule({
    required this.id,
    required this.label,
    required this.description,
    required this.icon,
  });

  final String id;
  final String label;
  final String description;
  final String icon; // 仅用于 UI 选择图标的语义名

  /// 模块默认是否启用（远程工作区 / 工作流这类高级模块默认开，用户可关）。
  bool get defaultEnabled => true;
}

const toolModules = <ToolModule>[
  ToolModule(id: 'files', label: '本地文件', description: '读写/编辑/列目录/搜代码', icon: 'folder'),
  ToolModule(id: 'terminal', label: '终端与系统', description: '本地终端、多会话、系统操作、安装 APK', icon: 'terminal'),
  ToolModule(id: 'remote', label: '远程工作区', description: 'SSH 远程文件与命令（9 个 remote_* 工具）', icon: 'cloud'),
  ToolModule(id: 'workflow', label: '公共工作流', description: 'GitHub 公共仓库/分支/快照/Actions', icon: 'workflow'),
  ToolModule(id: 'ide', label: 'IDE 编辑器', description: '内置代码编辑器读写/运行预览/报错自愈（8 个 ide_*）', icon: 'code'),
  ToolModule(id: 'ppt', label: 'PPT 演示', description: '生成/预览/读取 PPT，模板库与加密导出（5 个 ppt_*）', icon: 'slideshow'),
  ToolModule(id: 'browser', label: '浏览器', description: '网页浏览与自动化', icon: 'browser'),
  ToolModule(id: 'memory', label: '记忆', description: '长期记忆增删改查与关联', icon: 'memory'),
  ToolModule(id: 'chat', label: '会话管理', description: '新建/切换/删除对话', icon: 'chat'),
  ToolModule(id: 'mcp', label: 'MCP 与市场', description: 'MCP 服务管理、技能/应用市场发布', icon: 'mcp'),
  ToolModule(id: 'ui', label: '交互与屏幕', description: 'ask_user / view_image / 屏幕控制 / 计划', icon: 'ui'),
];

/// 按工具名判定所属模块（前缀优先，再查显式映射）。
String moduleOfTool(String name) {
  if (name.startsWith('ppt_')) return 'ppt';
  if (name.startsWith('remote_')) return 'remote';
  if (name.startsWith('workflow_')) return 'workflow';
  if (name.startsWith('ide_') || name.startsWith('build_profile_') || name.startsWith('my_app_')) return 'ide';
  if (name.startsWith('browser_') || name.startsWith('web_')) return 'browser';
  if (name.startsWith('mcp__') || name.startsWith('mcp_')) return 'mcp';
  if (name.startsWith('create_memory') ||
      name.startsWith('query_memory') ||
      name.startsWith('get_memory') ||
      name.startsWith('update_memory') ||
      name.startsWith('delete_memory') ||
      name.startsWith('link_memories')) {
    return 'memory';
  }
  if (name.startsWith('terminal') ||
      name.startsWith('create_terminal') ||
      name.startsWith('close_terminal') ||
      name.startsWith('get_terminal') ||
      name.startsWith('input_in_terminal') ||
      name.startsWith('execute_hidden_terminal') ||
      name == 'install_apk') {
    return 'terminal';
  }
  if (name.startsWith('chat_') || name.startsWith('list_chats') || name.startsWith('get_chat')) {
    return 'chat';
  }
  if (name.startsWith('publish_') || name.startsWith('manage_')) {
    return 'mcp';
  }
  switch (name) {
    case 'read_file':
    case 'write_file':
    case 'edit_file':
    case 'list_files':
    case 'grep_code':
    case 'list_systems':
    case 'add_system':
    case 'remove_system':
    case 'set_default_system':
      return 'files';
    case 'ask_user':
    case 'view_image':
    case 'plan':
    case 'screen_control':
      return 'ui';
    default:
      return 'terminal';
  }
}

/// 按模块分组（保持 toolModules 顺序；空模块不输出，照 49 版 applyToolVisibility）。
Map<String, List<ToolSpec>> groupSpecsByModule(Iterable<ToolSpec> specs) {
  final out = <String, List<ToolSpec>>{};
  for (final m in toolModules) {
    final list = specs.where((s) => moduleOfTool(s.name) == m.id).toList();
    if (list.isNotEmpty) out[m.id] = list;
  }
  // 未知模块归到 ui，避免工具凭空消失
  final known = toolModules.map((m) => m.id).toSet();
  final rest = specs.where((s) => !known.contains(moduleOfTool(s.name))).toList();
  if (rest.isNotEmpty) out['ui'] = [...?out['ui'], ...rest];
  return out;
}