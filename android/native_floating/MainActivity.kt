package com.agentpad.workspace2

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

/**
 * MainActivity —— 在 Flutter 模板基础上注入对话小窗桥。
 *
 * 【为什么要自定义】
 *   AgentFloatingService（Kotlin 悬浮窗）经 MethodChannel 与 Flutter 通信，
 *   悬浮窗是独立 Service（没有自己的 FlutterEngine），所以主引擎必须在
 *   FlutterEngineCache 里以固定 id 缓存，Service 侧才能拿到 messenger。
 *
 * 【channel 协议】
 *   Dart 侧：workspace2/floating 的 handler 已由 FloatingChannel 注册
 *     （getState / send / stop）。
 *   Kotlin 侧调用方向（Dart → Kotlin）：openFloating —— 校验 overlay
 *     权限并 startForegroundService(AgentFloatingService)。
 */
class MainActivity : io.flutter.embedding.android.FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 固定 id 缓存：AgentFloatingService 从这里拿 messenger
        FlutterEngineCache
            .getInstance()
            .put("workspace2_main_engine", flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/floating")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openFloating" -> {
                        val sessionId = call.argument<String>("sessionId") ?: ""
                        val ok = com.agentpad.workspace2.floating.AgentFloatingService
                            .open(this, sessionId)
                        result.success(ok)
                    }
                    else -> result.notImplemented()
                }
            }

        // 【屏幕控制】无障碍服务通道（照一代 ScreenControlManager.allowed）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/screen_control")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> {
                        result.success(com.agentpad.workspace2.screencontrol.ScreenControlService.connected)
                    }
                    "execute" -> {
                        // 手势/按键必须在主线程；元素读取在线程池也行，统一主线程简单可靠
                        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                        runOnMainThread {
                            result.success(executeScreenAction(args))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun runOnMainThread(block: () -> Unit) {
        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) block()
        else android.os.Handler(android.os.Looper.getMainLooper()).post(block)
    }

    /**
     * screen_control action 分发（照一代 ScreenActionSession.execute）。
     * 坐标 1000×1000 网格 → 屏幕像素。
     */
    private fun executeScreenAction(args: Map<*, *>): String {
        val svc = com.agentpad.workspace2.screencontrol.ScreenControlService.instance
            ?: return """{"success":false,"error":"无障碍服务未连接"}"""
        val action = args["action"] as? String ?: return """{"success":false,"error":"缺少 action"}"""
        val metrics = resources.displayMetrics
        fun gx(v: Any?): Float = ((v as? Number)?.toDouble() ?: 0.0).toFloat() / 1000f * metrics.widthPixels
        fun gy(v: Any?): Float = ((v as? Number)?.toDouble() ?: 0.0).toFloat() / 1000f * metrics.heightPixels

        return when (action) {
            "observe" -> {
                val capture = svc.captureElements()
                val json = StringBuilder("{\"success\":true,\"elements\":[")
                capture.elements.forEachIndexed { i, e ->
                    if (i > 0) json.append(",")
                    json.append("{\"index\":").append(e.index)
                        .append(",\"label\":\"").append(e.label.replace("\"", "\\\""))
                        .append("\",\"clickable\":").append(e.clickable)
                        .append(",\"editable\":").append(e.editable)
                        .append(",\"x\":").append(e.bounds.centerX())
                        .append(",\"y\":").append(e.bounds.centerY())
                        .append("}")
                }
                json.append("]}")
                json.toString()
            }
            "tap", "long_press" -> {
                val el = args["element"] as? Number
                val x: Float; val y: Float
                if (el != null) {
                    val e = svc.captureElements().elements.getOrNull(el.toInt())
                        ?: return """{"success":false,"error":"元素不存在"}"""
                    x = e.bounds.centerX().toFloat(); y = e.bounds.centerY().toFloat()
                } else {
                    x = gx(args["x"]); y = gy(args["y"])
                }
                val duration = if (action == "long_press") 800L else 60L
                val ok = svc.gesture(x, y, x, y, duration)
                """{"success":$ok}"""
            }
            "swipe" -> {
                val ok = svc.gesture(gx(args["x"]), gy(args["y"]), gx(args["to_x"]), gy(args["to_y"]), 300L)
                """{"success":$ok}"""
            }
            "scroll" -> {
                val dir = args["direction"] as? String ?: "up"
                val metricsH = metrics.heightPixels.toFloat()
                val (fx, fy, tx, ty) = when (dir) {
                    "up" -> Quad(metrics.widthPixels / 2f, metricsH * 0.7f, metrics.widthPixels / 2f, metricsH * 0.3f)
                    "down" -> Quad(metrics.widthPixels / 2f, metricsH * 0.3f, metrics.widthPixels / 2f, metricsH * 0.7f)
                    "left" -> Quad(metrics.widthPixels * 0.7f, metricsH / 2f, metrics.widthPixels * 0.3f, metricsH / 2f)
                    else -> Quad(metrics.widthPixels * 0.3f, metricsH / 2f, metrics.widthPixels * 0.7f, metricsH / 2f)
                }
                val ok = svc.gesture(fx, fy, tx, ty, 350L)
                """{"success":$ok}"""
            }
            "type" -> {
                val el = args["element"] as? Number
                val text = args["text"] as? String ?: ""
                val ok = svc.setTextElement(el?.toInt(), text)
                if (ok && args["submit"] == true && android.os.Build.VERSION.SDK_INT >= 30) {
                    svc.pressKey("enter")
                }
                """{"success":$ok}"""
            }
            "press" -> {
                val key = args["key"] as? String ?: "back"
                val ok = svc.pressKey(key)
                """{"success":$ok}"""
            }
            "open_app" -> {
                val app = args["app"] as? String ?: ""
                val pm = packageManager
                // 【getApplicationLabel 收 ApplicationInfo 不是 PackageInfo】
                //   正确链路：PackageInfo.applicationInfo → label。
                val pkg = runCatching {
                    pm.getInstalledPackages(0).firstOrNull {
                        it.packageName.contains(app, true) ||
                            it.applicationInfo?.let { ai ->
                                pm.getApplicationLabel(ai).toString()
                            }?.contains(app, true) == true
                    }?.packageName ?: app
                }.getOrDefault(app)
                val ok = svc.openApp(pkg)
                """{"success":$ok}"""
            }
            "list_apps" -> {
                val pm = packageManager
                val apps = pm.getInstalledPackages(0)
                    .filter { pm.getLaunchIntentForPackage(it.packageName) != null }
                    .take(100)
                val json = StringBuilder("{\"success\":true,\"apps\":[")
                apps.forEachIndexed { i, it ->
                    if (i > 0) json.append(",")
                    val name = it.applicationInfo?.let { ai ->
                        pm.getApplicationLabel(ai).toString()
                    } ?: it.packageName
                    json.append("{\"pkg\":\"").append(it.packageName)
                        .append("\",\"name\":\"")
                        .append(name.replace("\"", "\\\""))
                        .append("\"}")
                }
                json.append("]}")
                json.toString()
            }
            "wait" -> {
                val secs = ((args["seconds"] as? Number)?.toDouble() ?: 1.0)
                Thread.sleep((secs * 1000).toLong().coerceIn(500, 10_000))
                """{"success":true}"""
            }
            "screenshot" -> {
                // MediaProjection 截图需用户授权，一代同款放设置页；
                // 这里如实返回不支持提示（P2 接 MediaProjection）
                """{"success":false,"error":"screenshot 需要在设置页授权屏幕录制（P2 接入）"}"""
            }
            else -> """{"success":false,"error":"未知 action $action"}"""
        }
    }

    private data class Quad(val fx: Float, val fy: Float, val tx: Float, val ty: Float)

    override fun onDestroy() {
        // 不 remove engine 缓存：悬浮窗 Service 可能还活着，
        // 它需要 messenger 保持可用。引擎随进程生命周期回收。
        super.onDestroy()
    }
}