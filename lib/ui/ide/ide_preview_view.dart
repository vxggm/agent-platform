// IDE 实时预览面板（全中文）：
//   1. Web 预览：Android 内嵌 WebView 加载本地 HTTP 服务，改代码 0.1s 刷新。
//   2. XML 布局预览：纯 Dart 解析 Android XML 布局（LinearLayout / RelativeLayout /
//      FrameLayout / TextView / Button / EditText / ImageView 等）→ 直接画出手机界面，
//      不跑 aapt、不签名、不装 APK（复刻 AIDE 一点即出的效果）。
//   3. Markdown / 文本预览。
import 'dart:io';

import 'package:browser_webview/browser_webview.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../theme/theme_store.dart';
import '../chat/md/md_view.dart';
import 'ide_controller.dart';

class IdePreviewView extends StatefulWidget {
  const IdePreviewView({
    super.key,
    required this.controller,
    this.onNextLesson,
    this.lessonTip = '',
    this.onOpenFullPreview,
  });

  final IdeController controller;
  final VoidCallback? onNextLesson;
  final String lessonTip;
  final VoidCallback? onOpenFullPreview;

  @override
  State<IdePreviewView> createState() => _IdePreviewViewState();
}

class _IdePreviewViewState extends State<IdePreviewView> {
  bool _buttonFeedback = false;
  int _clickCount = 0;
  final Map<String, TextEditingController> _editCtrls = {};

  @override
  void dispose() {
    for (final c in _editCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶栏状态条（中文）
            Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              color: AColors.surfaceAlt,
              child: Row(
                children: [
                  Icon(Icons.smartphone_outlined, size: 15, color: AColors.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _modeLabel(c.lastPreviewType),
                      style: TextStyle(fontSize: 11.5, color: AColors.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (c.lastPreviewType == 'web' && c.lastPreviewHtml != null) ...[
                    GestureDetector(
                      onTap: () {
                        // 加时间戳刷新 WebView（走同一本地 HTTP 服务，无需重建）
                        final base = c.lastPreviewHtml!.split('?').first;
                        c.showWebPreview('$base?_t=${DateTime.now().millisecondsSinceEpoch}');
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.refresh, size: 15, color: AColors.accent),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(child: _buildBody(c)),
          ],
        );
      },
    );
  }

  String _modeLabel(String? type) {
    switch (type) {
      case 'web':
        return '网页实时预览（0 构建）';
      case 'xml':
        return '布局实时预览（未打包 APK）';
      case 'markdown':
        return '文档预览';
      default:
        return '预览窗口（点 ▶ 运行后在此显示效果）';
    }
  }

  Widget _buildBody(IdeController c) {
    final type = c.lastPreviewType;
    if (type == null) {
      return _placeholder();
    }
    return Stack(
      children: [
        Positioned.fill(child: _bodyFor(type, c)),
        // 课程成功横幅（照 AIDE 蓝卡体验，全中文）
        if (_buttonFeedback || type == 'xml' || type == 'web')
          Positioned(
            left: 10,
            right: 10,
            top: 10,
            child: _SuccessBanner(
              onNext: widget.onNextLesson,
              isCourse: widget.onNextLesson != null,
            ),
          ),
      ],
    );
  }

  Widget _bodyFor(String type, IdeController c) {
    switch (type) {
      case 'web':
        final url = c.lastPreviewHtml ?? '';
        if (!kIsWeb && Platform.isAndroid) {
          // 【2026-12-27 根治 WebView 浮层】
          //   InlineWebView 的 Hybrid Composition 原生视图在切到 XML/Markdown
          //   预览时回收滞后，会盖在 Flutter 绘制的 XML 预览上面。
          //   给原生 PlatformView 套一层 Offstage + 显式 key 切换：
          //   非 web 模式下该子树彻底从 Element 树移除，触发 dispose 回收原生 View。
          return Container(
            color: Colors.white,
            child: Offstage(
              offstage: false,
              child: InlineWebView(
                key: ValueKey('ide-web-$url'),
                url: url,
                height: double.infinity,
                enableZoom: true,
              ),
            ),
          );
        }
        return _WebFallback(url: url);
      case 'xml':
        return _AndroidFrame(
          child: LayoutXmlRenderer(
            xml: c.lastPreviewLayoutXml ?? '',
            editCtrls: _editCtrls,
            onClickCount: () => setState(() => _clickCount++),
            clickCount: _clickCount,
          ),
        );
      case 'markdown':
        return Container(
          color: AColors.surface,
          padding: const EdgeInsets.fromLTRB(12, 54, 12, 12),
          child: SingleChildScrollView(
            child: MdView(data: c.lastPreviewHtml ?? '', streaming: false),
          ),
        );
      default:
        return Container(
          color: AColors.surface,
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Text(c.lastPreviewHtml ?? '', style: TextStyle(fontSize: 12, color: AColors.ink)),
          ),
        );
    }
  }

  Widget _placeholder() {
    return Container(
      color: AColors.surfaceAlt.withValues(alpha: 0.4),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.play_circle_outline, size: 44, color: AColors.faint),
          const SizedBox(height: 12),
          Text('点上方 ▶ 运行，在这里查看效果',
              style: TextStyle(fontSize: 13, color: AColors.muted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('· 网页项目：0 秒直接刷新\n· 安卓布局：直接解析画出界面，无需打包签名\n· Markdown：即时预览文档',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: AColors.muted, height: 1.6)),
        ],
      ),
    );
  }
}

// 平台判断使用 flutter/foundation.dart 的 kIsWeb

class _SuccessBanner extends StatefulWidget {
  const _SuccessBanner({this.onNext, required this.isCourse});
  final VoidCallback? onNext;
  final bool isCourse;

  @override
  State<_SuccessBanner> createState() => _SuccessBannerState();
}

class _SuccessBannerState extends State<_SuccessBanner> {
  bool _closed = false;

  @override
  Widget build(BuildContext context) {
    if (_closed) return const SizedBox.shrink();
    return Material(
      elevation: 3,
      color: const Color(0xFF3478F6),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: widget.isCourse
            ? widget.onNext
            : () => setState(() => _closed = true),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.isCourse
                      ? '运行成功！这就是由源码实时生成的界面。\n点击这里进入「下一课」 →'
                      : '运行成功！界面已实时刷新（点击关闭提示）',
                  style: const TextStyle(fontSize: 11, color: Colors.white, height: 1.35),
                ),
              ),
              if (!widget.isCourse)
                GestureDetector(
                  onTap: () => setState(() => _closed = true),
                  child: const Padding(
                    padding: EdgeInsets.only(left: 6),
                    child: Icon(Icons.close, size: 14, color: Colors.white70),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WebFallback extends StatelessWidget {
  const _WebFallback({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('本地预览地址：\n$url', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AColors.muted)),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_browser, size: 16),
              label: const Text('在浏览器中打开'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 给 XML 布局预览套一个手机机身外框，看起来就像一台运行中的真机。
class _AndroidFrame extends StatelessWidget {
  const _AndroidFrame({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF2B2D30),
      padding: const EdgeInsets.fromLTRB(14, 56, 14, 14),
      child: Center(
        child: AspectRatio(
          aspectRatio: 9 / 16,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border.all(color: Colors.black45, width: 2),
              ),
              child: Column(
                children: [
                  Container(
                    height: 22,
                    color: const Color(0xFFF5F5F5),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('实时预览', style: TextStyle(fontSize: 9, color: Colors.black54)),
                        Text('10:08  ▂▄▆ 100%', style: TextStyle(fontSize: 8, color: Colors.black45)),
                      ],
                    ),
                  ),
                  Expanded(child: child),
                  Container(height: 4, color: const Color(0xFFEEEEEE)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ==================== Android XML 布局解析器（纯 Dart） ====================

class _XmlNode {
  _XmlNode(this.tag, this.attrs, this.children, this.text);
  final String tag;
  final Map<String, String> attrs;
  final List<_XmlNode> children;
  String text;

  String attr(String k, [String def = '']) {
    for (final e in attrs.entries) {
      if (e.key == k || e.key.endsWith(':$k')) return e.value;
    }
    return def;
  }
}

List<_XmlNode> parseLayoutXml(String src) {
  final clean = src.replaceAll(RegExp(r'<\?xml[^>]*\?>'), '').replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
  final roots = <_XmlNode>[];
  final stack = <_XmlNode>[];
  final reg = RegExp(r'<([^>]+)>|([^<]+)');
  for (final m in reg.allMatches(clean)) {
    final tagText = m.group(1);
    if (tagText == null) {
      final t = (m.group(2) ?? '').trim();
      if (t.isNotEmpty && stack.isNotEmpty) {
        stack.last.text += t;
      }
      continue;
    }
    final trimmed = tagText.trim();
    if (trimmed.startsWith('!') || trimmed.startsWith('?')) continue;
    if (trimmed.startsWith('/')) {
      if (stack.isNotEmpty) {
        final n = stack.removeLast();
        if (stack.isEmpty) {
          roots.add(n);
        } else {
          stack.last.children.add(n);
        }
      }
      continue;
    }
    final selfClose = trimmed.endsWith('/');
    final body = selfClose ? trimmed.substring(0, trimmed.length - 1).trim() : trimmed;
    final sp = body.indexOf(RegExp(r'\s'));
    final tag = sp < 0 ? body : body.substring(0, sp);
    final attrsStr = sp < 0 ? '' : body.substring(sp + 1);
    final attrs = <String, String>{};
    for (final am in RegExp(r'''([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''').allMatches(attrsStr)) {
      attrs[am.group(1)!] = am.group(2) ?? am.group(3) ?? '';
    }
    final node = _XmlNode(tag, attrs, [], '');
    if (selfClose) {
      if (stack.isEmpty) {
        roots.add(node);
      } else {
        stack.last.children.add(node);
      }
    } else {
      stack.add(node);
    }
  }
  return roots;
}

class LayoutXmlRenderer extends StatelessWidget {
  const LayoutXmlRenderer({
    super.key,
    required this.xml,
    required this.editCtrls,
    required this.onClickCount,
    required this.clickCount,
  });

  final String xml;
  final Map<String, TextEditingController> editCtrls;
  final VoidCallback onClickCount;
  final int clickCount;

  @override
  Widget build(BuildContext context) {
    final roots = parseLayoutXml(xml);
    if (roots.isEmpty) {
      return const Center(child: Text('XML 内容为空或无法解析'));
    }
    return _renderNode(roots.first, 0);
  }

  Widget _renderNode(_XmlNode n, int depth) {
    if (depth > 20) return const SizedBox.shrink();
    final tag = n.tag.contains('.') ? n.tag.split('.').last : n.tag;
    final w = _dimen(n.attr('layout_width', 'wrap_content'));
    final h = _dimen(n.attr('layout_height', 'wrap_content'));
    final pad = _dimenValue(n.attr('padding', '0dp')) ?? 0;
    final mt = _dimenValue(n.attr('layout_marginTop', '0dp')) ?? 0;
    final ml = _dimenValue(n.attr('layout_marginLeft', '0dp')) ?? 0;
    final bg = _colorOf(n.attr('background', ''));
    final gravity = n.attr('gravity', '');

    Widget child;
    switch (tag) {
      case 'LinearLayout':
      case 'androidx.constraintlayout.widget.ConstraintLayout':
      case 'RelativeLayout':
        final vertical = n.attr('orientation', 'vertical') != 'horizontal';
        final kids = n.children.map((c) => _renderNode(c, depth + 1)).toList();
        if (vertical) {
          child = Column(
            mainAxisAlignment: _mainAxis(gravity),
            crossAxisAlignment: _crossAxis(gravity),
            mainAxisSize: MainAxisSize.min,
            children: _withMargins(kids, n.children),
          );
        } else {
          child = Row(
            mainAxisAlignment: _mainAxis(gravity),
            crossAxisAlignment: _crossAxis(gravity),
            mainAxisSize: MainAxisSize.min,
            children: kids,
          );
        }
        break;
      case 'FrameLayout':
        child = Stack(
          alignment: _align(gravity),
          children: n.children.map((c) => _renderNode(c, depth + 1)).toList(),
        );
        break;
      case 'ScrollView':
      case 'HorizontalScrollView':
        child = SingleChildScrollView(
          child: n.children.isEmpty ? const SizedBox.shrink() : _renderNode(n.children.first, depth + 1),
        );
        break;
      case 'Button':
      case 'MaterialButton':
        child = ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: _colorOf(n.attr('backgroundTint', '')) ?? const Color(0xFF1976D2),
            foregroundColor: _colorOf(n.attr('textColor', '')) ?? Colors.white,
          ),
          onPressed: onClickCount,
          child: Text(_textOf(n)),
        );
        break;
      case 'EditText':
      case 'TextInputEditText':
        final id = n.attr('id', '').hashCode.toString();
        final ctrl = editCtrls.putIfAbsent(id, () => TextEditingController(text: n.attr('text', '')));
        child = SizedBox(
          width: n.attr('layout_width') == 'match_parent' ? 200 : 180,
          child: TextField(
            controller: ctrl,
            decoration: InputDecoration(
              hintText: n.attr('hint', '请输入内容'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        );
        break;
      default:
        // TextView / 其它文本控件默认
        final size = _dimenValue(n.attr('textSize', '16sp')) ?? 16;
        child = Text(
          _textOf(n),
          textAlign: gravity.contains('center') ? TextAlign.center : TextAlign.start,
          style: TextStyle(
            fontSize: size,
            color: _colorOf(n.attr('textColor', '')) ?? const Color(0xFF222222),
            fontWeight: n.attr('textStyle').contains('bold') ? FontWeight.bold : FontWeight.normal,
          ),
        );
    }

    child = Padding(
      padding: EdgeInsets.fromLTRB(ml, mt, 0, 0),
      child: Container(
        width: w == double.infinity ? null : w,
        height: h == double.infinity ? null : h,
        color: bg,
        padding: EdgeInsets.all(pad),
        alignment: gravity.contains('center') ? Alignment.center : null,
        child: child,
      ),
    );
    return child;
  }

  List<Widget> _withMargins(List<Widget> kids, List<_XmlNode> nodes) {
    final out = <Widget>[];
    for (var i = 0; i < kids.length; i++) {
      final mt = _dimenValue(nodes[i].attr('layout_marginTop', '0dp')) ?? 0;
      if (mt > 0) {
        out.add(Padding(padding: EdgeInsets.only(top: mt), child: kids[i]));
      } else {
        out.add(kids[i]);
      }
    }
    return out;
  }

  String _textOf(_XmlNode n) {
    final raw = n.attr('text', n.text);
    if (raw.startsWith('@string/')) return raw.substring(8);
    return raw;
  }

  double? _dimenValue(String s) {
    if (s.isEmpty || s == 'wrap_content' || s == 'match_parent' || s == 'fill_parent') return null;
    final m = RegExp(r'(-?\d+(?:\.\d+)?)').firstMatch(s);
    return m == null ? null : double.tryParse(m.group(1)!);
  }

  double? _dimen(String s) {
    if (s == 'match_parent' || s == 'fill_parent') return null;
    return _dimenValue(s);
  }

  MainAxisAlignment _mainAxis(String g) {
    if (g.contains('center')) return MainAxisAlignment.center;
    if (g.contains('bottom') || g.contains('end')) return MainAxisAlignment.end;
    return MainAxisAlignment.start;
  }

  CrossAxisAlignment _crossAxis(String g) {
    if (g.contains('center')) return CrossAxisAlignment.center;
    if (g.contains('right') || g.contains('end')) return CrossAxisAlignment.end;
    return CrossAxisAlignment.start;
  }

  Alignment _align(String g) {
    if (g.contains('center')) return Alignment.center;
    return Alignment.topLeft;
  }

  Color? _colorOf(String s) {
    final hex = s.trim();
    if (!hex.startsWith('#')) return null;
    var h = hex.substring(1);
    if (h.length == 3) {
      h = h.split('').map((c) => '$c$c').join();
    }
    if (h.length == 6) h = 'FF$h';
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(v);
  }
}