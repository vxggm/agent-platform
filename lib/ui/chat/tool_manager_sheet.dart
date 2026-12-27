// 工具管理浮层 —— 模块分块开关（照 Operit2 preview.49 的
// SystemToolPromptCategory + tool_visibility / applyToolVisibility）。
//
// 每个模块一个总开关 + 可展开查看/细调单个工具；关掉模块 = 整块工具定义
// 不发给模型，直接砍掉提示词长度（空分类也会整块丢弃，不发空标题）。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/tool_enable_store.dart';
import '../../agent/tool_modules.dart';
import '../../agent/tool_registry.dart';
import '../../agent/tool_types.dart' show ToolSpec;
import '../../theme/theme_store.dart';
import 'composer_popup.dart' show showAnchoredPopup;
import '../design/q_design.dart';

const Map<String, (String, String)> _toolZh = {
  'read_file': ('读取文件', '读取文本文件内容，可按行号截取大文件片段'),
  'write_file': ('写入文件', '新建或完整覆盖一个文件，自动创建父目录'),
  'edit_file': ('编辑文件', '局部修改文件：把第一处 old 替换为 new'),
  'list_files': ('列出文件', '浏览目录、探索工作区结构'),
  'grep_code': ('搜索代码', '在文件里按正则搜索内容'),
  'plan': ('任务规划', '多步任务先列计划，逐步更新状态'),
  'terminal': ('终端命令', '在主终端执行命令'),
  'create_terminal_session': ('新建终端会话', '起一个独立 shell 会话'),
  'close_terminal_session': ('关闭终端会话', '关闭已建的终端会话'),
  'get_terminal_session_screen': ('查看终端屏幕', '读取终端当前屏幕内容'),
  'terminal_observe': ('观察终端', '观察终端输出变化'),
  'input_in_terminal_session': ('终端输入', '向终端会话输入文本/控制键'),
  'execute_hidden_terminal_command': ('后台命令', '执行隐藏命令'),
  'get_terminal_info': ('终端信息', '查看终端环境与可用性'),
  'install_apk': ('安装应用', '调起系统安装器安装 APK'),
  'toast': ('提示消息', '弹一条系统提示'),
  'set_clipboard_text': ('设置剪贴板', '复制文本到剪贴板'),
  'send_notification': ('发送通知', '发一条系统通知'),
  'modify_system_setting': ('修改系统设置', '改 system/secure/global 设置项'),
  'get_system_setting': ('读取系统设置', '读系统设置项'),
  'uninstall_app': ('卸载应用', '调起系统卸载页'),
  'list_installed_apps': ('列出应用', '列出已安装应用'),
  'start_app': ('启动应用', '启动指定包名的应用'),
  'stop_app': ('停止应用', '停止指定包名的应用'),
  'get_notifications': ('读取通知', '读取系统通知栏内容'),
  'get_app_usage_time': ('应用使用时长', '查询应用使用时长统计'),
  'get_device_location': ('设备定位', '获取设备位置'),
  'deviceInfo': ('设备信息', '获取设备型号/系统信息'),
  'captureScreenshot': ('截图', '截取当前屏幕'),
  'create_memory': ('保存记忆', '保存一条长期记忆'),
  'query_memory': ('查询记忆', '按关键词搜索长期记忆'),
  'get_memory_by_title': ('读取记忆', '按标题读取一条记忆'),
  'update_memory': ('更新记忆', '修改已有记忆'),
  'delete_memory': ('删除记忆', '删除一条长期记忆'),
  'link_memories': ('关联记忆', '建立两条记忆的关联'),
  'list_systems': ('列出系统', '列出终端系统'),
  'add_system': ('添加系统', '注册一个新的 rootfs 系统'),
  'remove_system': ('删除系统', '删除一个已注册系统'),
  'set_default_system': ('设为默认系统', '设置默认终端系统'),
  'mcp_list': ('列出 MCP', '列出已接入的 MCP 服务'),
  'mcp_add': ('添加 MCP', '接入一个 MCP 服务'),
  'mcp_remove': ('移除 MCP', '移除一个 MCP 服务'),
  'mcp_enable': ('启停 MCP', '启用或停用 MCP 服务'),
  'publish_plugin': ('发布插件', '把本地插件发布到市场'),
  'publish_app': ('发布应用', '把 AI 构建的 APK 发布到应用市场'),
  'manage_market_app': ('管理市场应用', '下架或修改已发布的应用'),
  'publish_mcp': ('发布 MCP', '把 MCP 源码打包发布到市场'),
  'workflow_manage': ('工作流仓库', '建公共仓库/分分支/查看自己和公共工作流信息'),
  'workflow_files': ('工作流文件', '上传源码到自己的分支，或列出/读取分支文件'),
  'workflow_control': ('工作流控制', '提交记录/快照一键恢复/触发 GitHub Actions 构建'),
  'remote_list': ('列出远程工作区', '列出已配置的 SSH 工作区'),
  'remote_test': ('测试远程连接', '探测 SSH 连接与主机公钥'),
  'remote_ls': ('远程列目录', '列出远程工作区目录'),
  'remote_read': ('远程读文件', '读取远程工作区文本文件'),
  'remote_write': ('远程写文件', '写入远程工作区文件'),
  'remote_edit': ('远程编辑', '精确替换远程文件内容'),
  'remote_grep': ('远程搜索', '在远程工作区按内容搜索'),
  'remote_glob': ('远程找文件', '按文件名查找远程文件'),
  'remote_shell': ('远程命令', '在远程工作区执行 shell 命令'),
  'ide_open': ('打开编辑器', '绑定项目目录/加载模板或新手课程'),
  'ide_list_tabs': ('查看编辑器状态', '读取打开的文件/光标位置/选中代码'),
  'ide_read_file': ('读取代码文件', '读取编辑器中打开或未保存的文件内容'),
  'ide_edit_file': ('修改代码文件', '实时修改编辑器里的代码，可一键撤销'),
  'ide_save_file': ('保存代码', '把编辑器未保存的修改写入磁盘'),
  'ide_build_run': ('运行预览', '实时预览网页/布局，或完整打包 APK'),
  'build_profile_manage': ('编译方案', '管理可复用的 IDE 编译脚本配方，选中即生效'),
  'my_app_manage': ('我的应用', '组装 dex + so + 宿主权限并运行，隔离私有目录'),
  'ide_read_logs': ('读取运行日志', '查看构建报错与运行日志'),
  'ide_apply_pending': ('审阅 AI 改动', '查看/接受/撤销 AI 对编辑器做的修改'),
};

(String, String) _zhOf(ToolSpec t) {
  final zh = _toolZh[t.name];
  if (zh != null) return zh;
  final name = t.name.contains('__') ? t.name.split('__').last : t.name;
  return (name, t.description);
}

/// 打开工具管理浮层。
Future<void> showToolManagerSheet(
  BuildContext context, {
  required ToolRegistry registry,
  Rect? anchor,
  VoidCallback? onChanged,
}) {
  return showAnchoredPopup<void>(
    context: context,
    anchorRect: anchor,
    alignment: Alignment.bottomRight,
    maxWidth: 360,
    maxHeight: 540,
    builder: (ctx, anim, dismiss) => _ToolManagerBody(
      registry: registry,
      onChanged: onChanged,
    ),
  );
}

class _ToolManagerBody extends StatefulWidget {
  const _ToolManagerBody({required this.registry, this.onChanged});
  final ToolRegistry registry;
  final VoidCallback? onChanged;

  @override
  State<_ToolManagerBody> createState() => _ToolManagerBodyState();
}

class _ToolManagerBodyState extends State<_ToolManagerBody> {
  final _searchCtrl = TextEditingController();
  final _store = ToolEnableStore.instance;
  final Set<String> _expandedModules = {};

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<ToolSpec> get _all => widget.registry.allSpecs();

  bool _matches(ToolSpec t, String q) {
    if (q.isEmpty) return true;
    final zh = _zhOf(t);
    return t.name.toLowerCase().contains(q) ||
        t.description.toLowerCase().contains(q) ||
        zh.$1.contains(q) ||
        zh.$2.contains(q);
  }

  int get _enabledCount => _all
      .where((t) =>
          _store.isModuleEnabled(moduleOfTool(t.name)) &&
          _store.isEnabled(t.name))
      .length;

  Future<void> _toggle(String name, bool v) async {
    HapticFeedback.selectionClick();
    await _store.setEnabled(name, v);
    if (!mounted) return;
    setState(() {});
    widget.onChanged?.call();
  }

  Future<void> _toggleModule(String id, bool v) async {
    HapticFeedback.selectionClick();
    await _store.setModuleEnabled(id, v);
    if (!mounted) return;
    setState(() {});
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final groups = groupSpecsByModule(
      _all.where((t) => _matches(t, q)),
    );
    final modById = {for (final m in toolModules) m.id: m};
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.construction_outlined, size: 17, color: AColors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text('工具模块',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AColors.ink)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AColors.accentSoft,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text('$_enabledCount/${_all.length}',
                    style: TextStyle(fontSize: 10, color: AColors.accent)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('按模块整块关闭可缩短工具提示词；展开模块可单独微调',
              style: TextStyle(fontSize: 10.5, color: AColors.muted)),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: AColors.surfaceAlt,
              borderRadius: BorderRadius.circular(10),
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: 12, color: AColors.ink),
              decoration: InputDecoration(
                hintText: '搜索模块 / 工具名 / 说明',
                prefixIcon: Icon(Icons.search, size: 16, color: AColors.muted),
                border: InputBorder.none,
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: QButton(
                  label: '全部开启',
                  style: QButtonStyle.outline,
                  onTap: () async {
                    await _store.setAllModules(true);
                    for (final t in _all) {
                      await _store.setEnabled(t.name, true);
                    }
                    if (!mounted) return;
                    setState(() {});
                    widget.onChanged?.call();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: QButton(
                  label: '全部关闭',
                  style: QButtonStyle.outline,
                  onTap: () async {
                    await _store.setAllModules(false);
                    if (!mounted) return;
                    setState(() {});
                    widget.onChanged?.call();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text('没有匹配的工具',
                    style: TextStyle(fontSize: 12, color: AColors.muted)),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: groups.length,
                separatorBuilder: (_, __) =>
                    Container(height: 1, color: AColors.lineSoft),
                itemBuilder: (_, i) {
                  final id = groups.keys.elementAt(i);
                  final list = groups[id]!;
                  final mod = modById[id];
                  final enabled = _store.isModuleEnabled(id);
                  final expanded = _expandedModules.contains(id);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            InkWell(
                              onTap: () => setState(() {
                                if (expanded) {
                                  _expandedModules.remove(id);
                                } else {
                                  _expandedModules.add(id);
                                }
                              }),
                              child: Row(
                                children: [
                                  Icon(
                                    expanded
                                        ? Icons.expand_more
                                        : Icons.chevron_right,
                                    size: 16,
                                    color: AColors.muted,
                                  ),
                                  const SizedBox(width: 4),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        mod?.label ?? id,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: enabled
                                              ? AColors.ink
                                              : AColors.faint,
                                        ),
                                      ),
                                      Text(
                                        '${mod?.description ?? ''} · ${list.length} 项',
                                        style: TextStyle(
                                            fontSize: 10,
                                            color: AColors.muted),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            Switch(
                              value: enabled,
                              activeColor: AColors.accent,
                              onChanged: (v) => _toggleModule(id, v),
                            ),
                          ],
                        ),
                      ),
                      if (expanded) ...[
                        ...list.map((t) => _toolRow(t, enabled)),
                        const SizedBox(height: 4),
                      ],
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _toolRow(ToolSpec t, bool moduleEnabled) {
    final enabled = _store.isEnabled(t.name);
    final isMcp = t.name.contains('__');
    final zh = _zhOf(t);
    final effective = moduleEnabled && enabled;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
      child: Row(
        children: [
          Icon(
            isMcp ? Icons.cable_outlined : Icons.build_outlined,
            size: 14,
            color: isMcp ? AColors.violet : AColors.muted,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  zh.$1,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: effective ? AColors.ink : AColors.faint),
                ),
                Text(
                  zh.$2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: AColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Switch(
            value: enabled,
            activeColor: AColors.accent,
            onChanged: (v) => _toggle(t.name, v),
          ),
        ],
      ),
    );
  }
}