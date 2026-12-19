package com.agentpad.workspace2

import android.content.Context
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * 共享浏览器视图 —— 把 AI 自动化用的那个离屏 WebView 实例直接显示出来。
 *
 * 【关键】不新建 WebView、不 loadUrl：
 *   MainActivity.browserWebView 是 AI 通过 workspace2/browser 通道操作的同一个实例。
 *   这里用 reparent（从旧 parent 移除 → addView 到可见容器），DOM/滚动/登录态全部保留。
 *   用户在可见界面里的点击/输入就是操作同一个 WebView → AI 侧的 snapshot/click 看到的是同一份状态。
 *
 * 【生命周期】dispose 时把 WebView 从容器移除，交还给离屏持有者（不 destroy），
 *   这样下次加号入口再进来还能看到同一实例。
 */
class SharedBrowserViewFactory(
    private val getBrowserWebView: () -> android.webkit.WebView?,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        SharedBrowserPlatformView(context, getBrowserWebView())
}

class SharedBrowserPlatformView(
    context: Context,
    private val webView: android.webkit.WebView?,
) : PlatformView {
    private val container = FrameLayout(context)

    init {
        container.clipChildren = true
        if (webView != null) {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                // 从旧 parent 摘下来（旧的可能是 Flutter 上一个 PlatformView 容器）
                (webView.parent as? ViewGroup)?.removeView(webView)
                container.addView(
                    webView,
                    FrameLayout.LayoutParams(
                        FrameLayout.LayoutParams.MATCH_PARENT,
                        FrameLayout.LayoutParams.MATCH_PARENT,
                    ),
                )
            }
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            // 只从容器移除，绝不 destroy —— WebView 实例要留给 AI 自动化继续使用。
            (webView?.parent as? ViewGroup)?.removeView(webView)
            container.removeAllViews()
        }
    }
}