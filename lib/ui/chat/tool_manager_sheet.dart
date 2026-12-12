// MCP工具管理浮层（2026-12-12 主人定）—— 加号面板「MCP工具」入口。
//
// 【功能】
//   列出当前 App 全部可用工具（含已连 MCP 服务的工具），每个一个开关。
//   关掉的工具不再发给模型（specs() 过滤），实现颗粒化调用。
//   开关持久化（ToolEnableStore），下次请求生效，不打断飞行中的调用。
//
// 【复用】
//   走 showAnchoredPopup（加号/模型选择同一套锚定浮层），不另造 UI。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/tool_enable_store.dart';
import '../../agent/tool_registry.dart';
import '../../agent/tool_types.dart' show ToolSpec;
import '../../theme/theme_store.dart';
import 'composer_popup.dart' show showAnchoredPopup;
import '../design/q_design.dart';

/// 打开工具管理浮层。返回是否有改动（供调用方决定是否提示）。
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
    maxWidth: 320,
    maxHeight: 480,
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

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<ToolSpec> get _all => widget.registry.allSpecs();

  List<ToolSpec> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    final all = _all;
    if (q.isEmpty) return all;
    return all
        .where((t) =>
            t.name.toLowerCase().contains(q) ||
            t.description.toLowerCase().contains(q))
        .toList(growable: false);
  }

  int get _enabledCount => _all.where((t) => _store.isEnabled(t.name)).length;

  Future<void> _toggle(String name, bool v) async {
    HapticFeedback.selectionClick();
    await _store.setEnabled(name, v);
    if (!mounted) return;
    setState(() {});
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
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
                child: Text('MCP工具',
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
                    style:
                        TextStyle(fontSize: 10, color: AColors.accent)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('关掉的工具不会出现在模型的可用列表里（下次请求生效）',
              style: TextStyle(fontSize: 10.5, color: AColors.muted)),
          const SizedBox(height: 10),
          // 搜索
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
                hintText: '搜索工具名 / 说明',
                prefixIcon:
                    Icon(Icons.search, size: 16, color: AColors.muted),
                border: InputBorder.none,
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
            ),
          ),
          const SizedBox(height: 8),
          // 全开 / 全关
          Row(
            children: [
              Expanded(
                child: QButton(
                  label: '全部开启',
                  style: QButtonStyle.outline,
                  onTap: () async {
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
                    for (final t in _all) {
                      await _store.setEnabled(t.name, false);
                    }
                    if (!mounted) return;
                    setState(() {});
                    widget.onChanged?.call();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 工具列表
          if (list.isEmpty)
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
                itemCount: list.length,
                separatorBuilder: (_, __) =>
                    Container(height: 1, color: AColors.lineSoft),
                itemBuilder: (_, i) => _toolRow(list[i]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _toolRow(ToolSpec t) {
    final enabled = _store.isEnabled(t.name);
    final isMcp = t.name.contains('__'); // MCP 限定名 server__tool
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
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
                  t.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: enabled ? AColors.ink : AColors.faint),
                ),
                Text(
                  t.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      TextStyle(fontSize: 10, color: AColors.muted),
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