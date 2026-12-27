import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class InlineWebView extends StatefulWidget {
  final String url;
  final double height;
  final bool enableZoom;
  final void Function(InAppWebViewController)? onWebViewCreated;
  final void Function(int)? onProgressChanged;

  const InlineWebView({
    super.key,
    required this.url,
    this.height = 300,
    this.enableZoom = false,
    this.onWebViewCreated,
    this.onProgressChanged,
  });

  @override
  State<InlineWebView> createState() => _InlineWebViewState();
}

class _InlineWebViewState extends State<InlineWebView> {
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: InAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(widget.url)),
        initialSettings: InAppWebViewSettings(
          supportZoom: widget.enableZoom,
          displayZoomControls: widget.enableZoom,
          // 【2026-12-27】IDE 预览从 Web 切到 XML 时原生 WebView 浮在 Flutter
          //   层上方。Hybrid Composition 会把原生 View 直接嵌进视图树，
          //   切走时 dispose 滞后就留下一层盖住后续 Flutter 内容。
          //   关掉 hybrid composition 走 Virtual Display：原生 View 只作为
          //   纹理合成进 Flutter 层，卸载时随纹理一起消失，不会再叠层。
          useHybridComposition: false,
          // Android 混合内容（本地 HTTP 预览页常引用同域资源）
          mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        ),
        gestureRecognizers: {
          Factory<VerticalDragGestureRecognizer>(
            () => VerticalDragGestureRecognizer(),
          ),
          Factory<ScaleGestureRecognizer>(
            () => ScaleGestureRecognizer(),
          ),
          Factory<TapGestureRecognizer>(
            () => TapGestureRecognizer(),
          ),
          Factory<HorizontalDragGestureRecognizer>(
            () => HorizontalDragGestureRecognizer(),
          ),
        },
        onWebViewCreated: widget.onWebViewCreated,
        onProgressChanged: (controller, progress) {
          if (widget.onProgressChanged != null) {
            widget.onProgressChanged!(progress);
          }
        },
      ),
    );
  }
}
