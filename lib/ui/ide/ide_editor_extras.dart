// IDE 编辑器增强件（照 re_editor 官方 example 的 menu.dart 魔改中文版 + find 面板接线）。
//
// 官方 example：https://github.com/reqable/re-editor/tree/main/example
//   · menu.dart  → SelectionToolbarController（选中文本后的上下文菜单）
//   · find.dart  → CodeFindPanelView（查找 / 替换面板，已原样搬到 ide_find_panel.dart）
//
// 魔改差异（和官方 example 的区别）：
//   · 菜单全中文；加了 查找 / 替换（打开 re_editor 的 findPanel）
//   · 加了「问 AI：解释这段代码 / 让 AI 修改这段代码」——直接回调 IdePage 的 _goAskAi
//     （带着文件名 + 行号 + 选中代码回对话，AI 用 ide_* 工具改完实时回填编辑器）
//   · 回调由 IdePage 构造时注入
import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';

import '../../theme/theme_store.dart';
import 'ide_find_panel.dart';

class IdeContextMenuController implements SelectionToolbarController {
  const IdeContextMenuController({
    this.onFind,
    this.onReplace,
    this.onAskAi,
  });

  /// 打开查找面板（re_editor 的 CodeFindController.findMode）。
  final VoidCallback? onFind;

  /// 打开替换面板（CodeFindController.replaceMode）。
  final VoidCallback? onReplace;

  /// 询问 AI：selectedText 为当前选中文本（可能为空）。
  final void Function(String selectedText)? onAskAi;

  @override
  void hide(BuildContext context) {}

  @override
  void show({
    required BuildContext context,
    required CodeLineEditingController controller,
    required TextSelectionToolbarAnchors anchors,
    Rect? renderRect,
    required LayerLink layerLink,
    required ValueNotifier<bool> visibility,
  }) {
    final selected = controller.selectedText;
    showMenu<void>(
      context: context,
      position: RelativeRect.fromSize(
        anchors.primaryAnchor & const Size(210, double.infinity),
        MediaQuery.of(context).size,
      ),
      items: [
        _barItem('剪切', () => controller.cut(), icon: Icons.content_cut),
        _barItem('复制', () => controller.copy(), icon: Icons.copy_outlined),
        _barItem('粘贴', () => controller.paste(), icon: Icons.content_paste_outlined),
        _barItem('全选', () => controller.selectAll(), icon: Icons.select_all),
        if (onAskAi != null)
          _barItem(
            selected.trim().isEmpty ? '问 AI' : '问 AI 解释',
            () => onAskAi!(selected),
            icon: Icons.auto_awesome,
            highlight: true,
          ),
        if (onFind != null) _barItem('查找', onFind!, icon: Icons.search),
        if (onReplace != null) _barItem('替换', onReplace!, icon: Icons.find_replace),
      ],
    );
  }

  PopupMenuItem<void> _barItem(
    String text,
    VoidCallback onTap, {
    IconData? icon,
    bool highlight = false,
  }) {
    return PopupMenuItem<void>(
      height: 40,
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15, color: highlight ? AColors.accent : null),
            const SizedBox(width: 6),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: highlight ? FontWeight.w600 : FontWeight.w400,
              color: highlight ? AColors.accent : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// 查找面板构建器（re_editor 的 findBuilder 签名）。
PreferredSizeWidget ideFindBuilder(
  BuildContext context,
  CodeFindController controller,
  bool readOnly,
) {
  return CodeFindPanelView(controller: controller, readOnly: readOnly);
}