package com.agentpad.workspace2

import android.content.Context
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.VideoView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * 对话背景视频 —— 照一代 ChatBackground.kt VideoBackground 的原生 VideoView 实现。
 *
 * 【为什么不用 video_player】video_player(ExoPlayer) 在这台真机上初始化始终失败，
 *   背景只剩底色（浅色白/深色黑）。一代用系统 VideoView + setVideoPath(真实路径)
 *   是真机验证过能播的，这里 1:1 搬过来：真实文件路径 + OnPrepared 里 loop/volume/start
 *   + cover 变换（撑满裁切，消除黑边）。
 */
class VideoBackgroundViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        return VideoBackgroundPlatformView(context, args as? Map<*, *>)
    }
}

class VideoBackgroundPlatformView(context: Context, args: Map<*, *>?) : PlatformView {
    // 外层容器撑满 Flutter 给的边界；VideoView 作为子在容器内居中裁切。
    // 【为什么不再用 videoView.x/y 平移】Flutter PlatformView 的 wrapper 会接管子 View 的
    //   translation/布局，videoView.x/y 被覆盖 → 视频顶对齐、底部露黑边（主人 12-13 实测）。
    //   改用 FrameLayout.LayoutParams + Gravity.CENTER 由容器负责居中，稳定可靠。
    private val container = FrameLayout(context)
    private val videoView: VideoView = VideoView(context)
    private var videoW = 0
    private var videoH = 0

    init {
        container.clipChildren = true
        container.addView(
            videoView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER, // 关键：容器居中，取代 videoView.x/y
            ),
        )

        val path = (args?.get("path") as? String) ?: ""
        val volume = ((args?.get("volume") as? Number)?.toInt() ?: 0).coerceIn(0, 100)
        if (path.isNotEmpty()) {
            videoView.setVideoPath(path)
            videoView.setOnPreparedListener { mp ->
                mp.isLooping = true
                val v = volume / 100f
                mp.setVolume(v, v)
                videoW = mp.videoWidth
                videoH = mp.videoHeight
                applyCover()
                videoView.start()
            }
            videoView.setOnErrorListener { _, _, _ -> true }
        }

        // 容器尺寸在 onPrepared 时可能还是 0 → 布局完成后再算一次 cover。
        container.viewTreeObserver.addOnGlobalLayoutListener(
            object : android.view.ViewTreeObserver.OnGlobalLayoutListener {
                override fun onGlobalLayout() {
                    if (videoW > 0 && videoH > 0) applyCover()
                }
            },
        )
    }

    /** cover：按视频宽高比撑满容器、居中裁切。只改 LayoutParams 宽高，居中交给 Gravity。 */
    private fun applyCover() {
        if (videoW <= 0 || videoH <= 0) return
        val cw = container.width
        val ch = container.height
        if (cw <= 0 || ch <= 0) return
        val vr = videoW.toFloat() / videoH.toFloat()
        val cr = cw.toFloat() / ch.toFloat()
        val tw: Int
        val th: Int
        if (vr > cr) {
            th = ch
            tw = (ch.toFloat() * vr).toInt()
        } else {
            tw = cw
            th = (cw.toFloat() / vr).toInt()
        }
        val lp = videoView.layoutParams as FrameLayout.LayoutParams
        if (lp.width != tw || lp.height != th) {
            lp.width = tw
            lp.height = th
            lp.gravity = Gravity.CENTER
            videoView.layoutParams = lp
        }
    }

    override fun getView(): android.view.View = container

    override fun dispose() {
        runCatching { videoView.stopPlayback() }
    }
}
