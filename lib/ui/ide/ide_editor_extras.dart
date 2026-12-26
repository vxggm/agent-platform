// IDE 编辑器增强件（照 re_editor 官方 example 的 menu.dart 中文版 + find 面板接线）。
//
// 官方 example：https://github.com/reqable/re-editor/tree/main/example
//   · menu.dart  → SelectionToolbarController（选中文本后的上下文菜单）
//   · find.dart  → CodeFindPanelView（查找 / 替换面板，已原样搬到 ide_find_panel.dart）
//
// 这里做三件事：
//   1. 中文上下文菜单（剪切 / 复制 / 粘贴 / 全选 / 查找）
//   2. 每 Tab 一个 CodeFindController（打开查找面板用）
//   3. 查找面板构建器（findBuilder → CodeFindPanelView，中文替换）
import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';

import 'ide_find_panel.dart';

class IdeContextMenuController implements SelectionToolbarController {
  const IdeContextMenuController();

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
    showMenu<void>(
      context: context,
      position: RelativeRect.fromSize(
        anchors.primaryAnchor & const Size(150, double.infinity),
        MediaQuery.of(context).size,
      ),
      items: [
        _item('剪切', () => controller.cut()),
        _item('复制', () => controller.copy()),
        _item('粘贴', () => controller.paste()),
        _item('全选', () => controller.selectAll()),
        _item('查找', () => controller.cancelSelection()),
      ],
    );
  }

  PopupMenuItem<void> _item(String text, VoidCallback onTap) {
    return PopupMenuItem<void>(
      height: 34,
      onTap: onTap,
      child: Text(text, style: const TextStyle(fontSize: 13)),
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