package com.agentpad.workspace2

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * MainActivity —— Flutter 入口（含屏幕控制无障碍通道）。
 *
 * 【对话小窗已移除】2026-12-03 主人定案：二代悬浮窗体验远差于一代
 *   （焦点抢夺/无缩放/无圆角/滚动跳底），与其留半残品不如砍掉。
 *   AgentFloatingService.kt / floating_channel.dart 已删除。
 *
 * 【保留】screen_control 无障碍服务通道（照一代 ScreenControlManager）。
 */
class MainActivity : io.flutter.embedding.android.FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 【nativeLibraryDir】jniLibs 迁移后 Dart 需要知道 so 的真实路径
        //   （/data/app/.../lib/<abi>/，系统保证可 exec，无需 chmod）。
        //   Dart 侧拿不到 applicationInfo，走这条通道拿。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    "isManageStorageGranted" -> {
                        // Android 11+（R+）：Environment.isExternalStorageManager()
                        // Android 10-：WRITE_EXTERNAL_STORAGE runtime 权限由 Dart 侧处理
                        result.success(
                            android.os.Build.VERSION.SDK_INT < 30 ||
                                android.os.Environment.isExternalStorageManager()
                        )
                    }
                    "requestManageStorage" -> {
                        // 【主人 2026-12-03 指令】启动即申请。
                        //   Android 11+ 没有「真弹窗」API，唯一路径是系统页：
                        //   先试带包名的直达页（部分 ROM 直接给确认框），
                        //   失败退通用列表页（用户在列表里找到本 App 点开）。
                        if (android.os.Build.VERSION.SDK_INT >= 30 &&
                            !android.os.Environment.isExternalStorageManager()
                        ) {
                            try {
                                val i = Intent(android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                                i.data = android.net.Uri.parse("package:$packageName")
                                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(i)
                                result.success(false)
                            } catch (e: Exception) {
                                try {
                                    val i2 = Intent(android.provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                    i2.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    startActivity(i2)
                                    result.success(false)
                                } catch (e2: Exception) {
                                    result.error("intent", "${e2.message}", null)
                                }
                            }
                        } else {
                            result.success(true)
                        }
                    }
                    "requestLegacyStorage" -> {
                        // Android 10-：WRITE_EXTERNAL_STORAGE runtime 弹窗
                        if (android.os.Build.VERSION.SDK_INT < 30) {
                            val perm = android.Manifest.permission.WRITE_EXTERNAL_STORAGE
                            if (checkSelfPermission(perm) == android.content.pm.PackageManager.PERMISSION_GRANTED) {
                                result.success(true)
                            } else {
                                requestPermissions(arrayOf(perm), 4201)
                                result.success(false) // 弹窗中，回来后再查
                            }
                        } else {
                            result.success(true)
                        }
                    }
                    "openAccessibilitySettings" -> {
                        startActivity(
                            Intent(android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // 【外部文件打开 / APK 安装】照 Operit2 preview.49 的 AndroidFileOpener：
        //   用 OperitOpenFileProvider 生成 content:// URI + FLAG_GRANT_READ_URI_PERMISSION。
        //   targetSdk=30 下绝不能把 App 私有目录的 file:// 交给外部应用，
        //   否则 StrictMode FileUriExposedException 直接崩（主人实测 helloworld.apk）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/open_file")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "open" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("empty_path", "path is empty", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val file = File(path)
                            if (!file.isFile) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val uri = OperitOpenFileProvider.uriForFile(this, file)
                            val mime = contentResolver.getType(uri) ?: "*/*"
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, mime)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                // APK 必须是 application/vnd.android.package-archive
                                if (file.name.endsWith(".apk", ignoreCase = true)) {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                }
                                clipData = android.content.ClipData.newRawUri(file.name, uri)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("open_failed", "${e.message}", null)
                        }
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