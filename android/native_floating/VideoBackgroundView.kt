package com.agentpad.workspace2

import android.content.Context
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
    private val videoView: VideoView = VideoView(context)

    init {
        val path = (args?.get("path") as? String) ?: ""
        val volume = ((args?.get("volume") as? Number)?.toInt() ?: 0).coerceIn(0, 100)
        videoView.layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        )
        if (path.isNotEmpty()) {
            videoView.setVideoPath(path)
            videoView.setOnPreparedListener { mp ->
                mp.isLooping = true
                val v = volume / 100f
                mp.setVolume(v, v)
                val vw = mp.videoWidth
                val vh = mp.videoHeight
                videoView.post { applyCover(vw, vh) }
                videoView.start()
            }
            videoView.setOnErrorListener { _, _, _ -> true }
        }
    }

    /** cover：按视频宽高比撑满容器、居中裁切（照一代 applyCoverTransform）。 */
    private fun applyCover(vw: Int, vh: Int) {
        if (vw <= 0 || vh <= 0) return
        val cw = videoView.width
        val ch = videoView.height
        if (cw <= 0 || ch <= 0) return
        val vr = vw.toFloat() / vh.toFloat()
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
        val lp = videoView.layoutParams ?: FrameLayout.LayoutParams(tw, th)
        lp.width = tw
        lp.height = th
        videoView.layoutParams = lp
        videoView.x = (cw - tw) / 2f
        videoView.y = (ch - th) / 2f
    }

    override fun getView(): android.view.View = videoView

    override fun dispose() {
        runCatching { videoView.stopPlayback() }
    }
}
