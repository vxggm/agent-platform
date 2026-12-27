package com.agentpad.workspace2

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.content.ClipboardManager
import android.content.ClipData
import android.media.projection.MediaProjectionManager
import android.media.projection.MediaProjection
import android.webkit.WebView
import android.webkit.WebSettings
import android.webkit.WebChromeClient
import android.webkit.WebViewClient
import android.webkit.ValueCallback
import android.media.ImageReader
import android.graphics.ImageFormat
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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

    // ===== 2026-12-09 MediaProjection 截图（全版本，不依赖无障碍/root）=====
    private var projectionResult: io.flutter.plugin.common.MethodChannel.Result? = null
    private var mediaProjection: MediaProjection? = null
    private val screenshotReqCode = 4301

    // ===== 2026-12-09 浏览器自动化（安卓系统 WebView 内核，离屏）=====
    private var browserWebView: WebView? = null
    private val browserMainThread = Handler(Looper.getMainLooper())

    // ===== 2026-12-19 桌面长按快捷方式：缓存启动 route，Dart 启动后拉取 =====
    @Volatile private var pendingShortcut: String? = null

    // ===== 2026-12-19 外部分享文件给 AI：缓存 intent 里的 content:// URI =====
    @Volatile private var pendingSharedUris: java.util.ArrayList<String> = java.util.ArrayList()

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        pendingShortcut = intent?.getStringExtra("shortcut_id")
        // ACTION_SEND / ACTION_SEND_MULTIPLE：别的 App 分享文件给我们
        val action = intent?.action
        if (action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE) {
            pendingSharedUris.clear()
            try {
                if (action == Intent.ACTION_SEND) {
                    intent?.getParcelableExtra<android.net.Uri>(Intent.EXTRA_STREAM)?.let {
                        pendingSharedUris.add(it.toString())
                    }
                } else {
                    intent?.getParcelableArrayListExtra<android.net.Uri>(Intent.EXTRA_STREAM)?.let { list ->
                        pendingSharedUris.addAll(list.map { it.toString() })
                    }
                }
                // 保留读取授权（临时）
                pendingSharedUris.forEach { u ->
                    try {
                        val uri = android.net.Uri.parse(u)
                        grantUriPermission(packageName, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    } catch (_: Exception) {}
                }
            } catch (_: Exception) {}
        }
    }

    // ===== 2026-12-12 卸载确认（照 Operit2 preview.49 AndroidAppUninstaller）=====
    private class PendingUninstall(val code: Int) {
        val done = java.util.concurrent.CompletableFuture<Int>()
    }
    private val uninstallLock = Any()
    private var pendingUninstall: PendingUninstall? = null
    private val uninstallReqCode = java.util.concurrent.atomic.AtomicInteger(49000)

    private fun ensureBrowser(): WebView = browserWebView ?: synchronized(this) {
        browserWebView ?: runOnUiThreadSync {
            val wv = WebView(this)
            wv.settings.javaScriptEnabled = true
            wv.settings.domStorageEnabled = true
            wv.settings.loadWithOverviewMode = true
            wv.settings.useWideViewPort = true
            wv.settings.userAgentString = wv.settings.userAgentString +
                " Workspace2Browser/1.0"
            wv.webChromeClient = WebChromeClient()
            // 【2026-12-09】拦截所有外部跳转，绝不让系统浏览器被拉起。
            //   离屏 WebView 若没设 WebViewClient，intent:// market:// tel:
            //   等 scheme 会交给系统 Activity 处理 → 用户看到浏览器被打开。
            wv.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean {
                    // 只放行 http/https/data 在离屏内核里加载，其余一律吞掉。
                    return !(url.startsWith("http://") ||
                             url.startsWith("https://") ||
                             url.startsWith("data:"))
                }
            }
            browserWebView = wv
            wv
        }
    }

    /// 在主线程同步执行并返回（MethodChannel 已经是后台线程，需切主线程操作 WebView）。
    private fun <T> runOnUiThreadSync(block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val out = java.util.concurrent.atomic.AtomicReference<T>()
        val done = java.util.concurrent.CountDownLatch(1)
        browserMainThread.post {
            try { out.set(block()) } finally { done.countDown() }
        }
        done.await(10, java.util.concurrent.TimeUnit.SECONDS)
        return out.get()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // 【2026-12-12】卸载确认结果分发：唤醒后台等待线程（照二代 AndroidAppUninstaller.onActivityResult）
        synchronized(uninstallLock) {
            val pu = pendingUninstall
            if (pu != null && pu.code == requestCode) {
                pu.done.complete(resultCode)
                return
            }
        }
        if (requestCode == screenshotReqCode) {
            val pending = projectionResult ?: return
            projectionResult = null
            if (resultCode != RESULT_OK || data == null) {
                pending.success("错误：用户拒绝了屏幕捕获授权")
                return
            }
            try {
                val mpm = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                mediaProjection = mpm.getMediaProjection(resultCode, data)
                pending.success(captureWithProjection())
            } catch (e: Exception) {
                pending.success("截图失败：${e.message}")
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 【视频背景】注册原生 VideoView PlatformView（仅 Android 用；其它平台走 video_player）
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "videoBackground", VideoBackgroundViewFactory()
        )

        // 【2026-12-19】共享浏览器视图：把 AI 自动化的离屏 WebView reparent 到可见容器。
        //   getter 里 ensureBrowser() 保证实例存在（AI 没渲染过也能打开空白页）。
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "sharedBrowser",
            SharedBrowserViewFactory { ensureBrowser() },
        )

        // ===== 2026-12-19 dsh store zip 流式解压（照一代 DshService.kt）=====
        // 为什么不用 Dart 的 ZipDecoder.decodeBytes：它把 484MB/2.3万文件全解进内存
        // → 手机 OOM 卡死。这里用 java.util.zip.ZipFile 逐条流式拷贝，零内存峰值。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/dsh_unzip")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "unzipStore" -> {
                        val zipPath = call.argument<String>("zip") ?: ""
                        val destPath = call.argument<String>("dest") ?: ""
                        if (zipPath.isEmpty() || destPath.isEmpty()) {
                            result.error("bad_arg", "zip/dest 为空", null); return@setMethodCallHandler
                        }
                        Thread {
                            try {
                                val zf = java.util.zip.ZipFile(zipPath)
                                val entries = zf.entries()
                                val dest = File(destPath)
                                // Zip-Slip 防护：目标必须落在 dest 内
                                val destCanon = dest.canonicalPath
                                var done = 0
                                val buf = ByteArray(1 shl 16)
                                while (entries.hasMoreElements()) {
                                    val e = entries.nextElement()
                                    val out = File(dest, e.name)
                                    val outCanon = out.canonicalPath
                                    if (!outCanon.startsWith(destCanon + File.separator) && outCanon != destCanon) {
                                        continue
                                    }
                                    if (e.isDirectory) {
                                        out.mkdirs()
                                    } else {
                                        out.parentFile?.mkdirs()
                                        zf.getInputStream(e).use { ins ->
                                            out.outputStream().use { os ->
                                                while (true) {
                                                    val n = ins.read(buf)
                                                    if (n < 0) break
                                                    os.write(buf, 0, n)
                                                }
                                            }
                                        }
                                    }
                                    done++
                                }
                                zf.close()
                                runOnUiThread { result.success("OK:$done") }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("unzip_fail", e.message, null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }

        // 【nativeLibraryDir】jniLibs 迁移后 Dart 需要知道 so 的真实路径
        //   （/data/app/.../lib/<abi>/，系统保证可 exec，无需 chmod）。
        //   Dart 侧拿不到 applicationInfo，走这条通道拿。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    "hasUsageStatsPermission" -> {
                        // 【2026-12-24】照 rc.2 AndroidPlatformChannel.hasUsageStatsPermission
                        val appOps = getSystemService(APP_OPS_SERVICE) as android.app.AppOpsManager
                        @Suppress("DEPRECATION")
                        val mode = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
                            appOps.unsafeCheckOpNoThrow(
                                android.app.AppOpsManager.OPSTR_GET_USAGE_STATS,
                                android.os.Process.myUid(), packageName)
                        } else {
                            appOps.checkOpNoThrow(
                                android.app.AppOpsManager.OPSTR_GET_USAGE_STATS,
                                android.os.Process.myUid(), packageName)
                        }
                        result.success(mode == android.app.AppOpsManager.MODE_ALLOWED)
                    }
                    "consumeShortcut" -> {
                        // 桌面长按快捷方式：一次性返回启动 route，随后清空避免重复跳转。
                        val s = pendingShortcut
                        pendingShortcut = null
                        result.success(s ?: "")
                    }
                    "consumeSharedFiles" -> {
                        // 外部分享文件：把 content:// URI 复制到 App 私有目录，返回路径 JSON。
                        val outDir = java.io.File(cacheDir, "shared-in")
                        outDir.mkdirs()
                        val paths = java.util.ArrayList<String>()
                        for (u in pendingSharedUris) {
                            try {
                                val uri = android.net.Uri.parse(u)
                                val display = try {
                                    val cursor = contentResolver.query(uri, null, null, null, null)
                                    var n: String? = null
                                    if (cursor != null && cursor.moveToFirst()) {
                                        val idx = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                                        if (idx >= 0) n = cursor.getString(idx)
                                    }
                                    cursor?.close()
                                    n
                                } catch (_: Exception) { null }
                                val name = display ?: ("shared_" + System.currentTimeMillis() + "_" + paths.size)
                                val dst = java.io.File(outDir, name)
                                contentResolver.openInputStream(uri)?.use { ins ->
                                    dst.outputStream().use { os -> ins.copyTo(os, 1 shl 16) }
                                }
                                if (dst.exists()) paths.add(dst.absolutePath)
                            } catch (_: Exception) {}
                        }
                        pendingSharedUris.clear()
                        result.success(org.json.JSONArray(paths).toString())
                    }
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
                    // ===== 2026-12-09 系统操作（对齐二代 SystemOperationTools）=====
                    "toast" -> {
                        val text = call.argument<String>("text") ?: ""
                        android.widget.Toast.makeText(this, text, android.widget.Toast.LENGTH_SHORT).show()
                        result.success(true.toString())
                    }
                    "setClipboard" -> {
                        val text = call.argument<String>("text") ?: ""
                        val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
                        cm.setPrimaryClip(ClipData.newPlainText("workspace2", text))
                        result.success("已复制到剪贴板")
                    }
                    "sendNotification" -> {
                        // Dart 传 body=message（system_ops.sendNotification）
                        val title = call.argument<String>("title") ?: ""
                        val body = call.argument<String>("body") ?: ""
                        val ok = postSimpleNotification(title, body)
                        result.success(if (ok) "已发送通知" else "通知发送失败（可能无 POST_NOTIFICATIONS 权限）")
                    }
                    "modifySystemSetting" -> {
                        // Dart 传 namespace/setting/value
                        val ns = call.argument<String>("namespace") ?: "system"
                        val setting = call.argument<String>("setting") ?: ""
                        val value = call.argument<String>("value") ?: ""
                        result.success(modifySetting(ns, setting, value))
                    }
                    "getSystemSetting" -> {
                        val ns = call.argument<String>("namespace") ?: "system"
                        val setting = call.argument<String>("setting") ?: ""
                        result.success(getSetting(ns, setting))
                    }
                    "uninstallApp" -> {
                        val pkg = call.argument<String>("package_name") ?: ""
                        if (pkg.isEmpty()) { result.success("错误：package_name 为空"); return@setMethodCallHandler }

                        // 【2026-12-12 照二代真源 AndroidAppUninstaller 重写】
                        //   之前用 startActivity（不带 result）+ 纯轮询，导致卸载页成独立 task
                        //   秒退后「闪黑回对话」。真源用 startActivityForResult + EXTRA_RETURN_RESULT，
                        //   卸载页由本 Activity 启动、确认后正常返回，再查包是否真消失。
                        fun isInstalled(): Boolean = try {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(pkg, 0)
                            true
                        } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                            false
                        }
                        if (!isInstalled()) {
                            result.success("应用未安装：$pkg")
                            return@setMethodCallHandler
                        }

                        // 注册 pending（真源：一个时刻只允许一个卸载确认）
                        val req = synchronized(uninstallLock) {
                            if (pendingUninstall != null) {
                                result.success("错误：已有卸载确认在进行中，请稍后再试")
                                return@setMethodCallHandler
                            }
                            val code = uninstallReqCode.getAndIncrement()
                            PendingUninstall(code).also { pendingUninstall = it }
                        }

                        runOnUiThread {
                            try {
                                val intent = Intent(Intent.ACTION_DELETE, Uri.parse("package:$pkg"))
                                    .putExtra(Intent.EXTRA_RETURN_RESULT, true)
                                startActivityForResult(intent, req.code)
                            } catch (e: Exception) {
                                req.done.completeExceptionally(e)
                            }
                        }

                        // 后台等确认结果（真源 110 秒超时），再查包真的消失才算成功。
                        java.util.concurrent.CompletableFuture.runAsync {
                            var ok = false
                            var detail = ""
                            try {
                                val rc = req.done.get(110, java.util.concurrent.TimeUnit.SECONDS)
                                ok = rc == android.app.Activity.RESULT_OK && !isInstalled()
                                detail = when {
                                    rc != android.app.Activity.RESULT_OK -> "用户取消或被系统拒绝卸载"
                                    isInstalled() -> "系统返回成功但应用仍安装"
                                    else -> ""
                                }
                            } catch (e: java.util.concurrent.TimeoutException) {
                                // 超时兜底：有些 ROM 不回 result，但包可能已卸载——查一次
                                ok = !isInstalled()
                                detail = if (ok) "" else "卸载确认超时，且应用仍安装"
                            } catch (e: Exception) {
                                detail = "卸载异常：${e.message}"
                            } finally {
                                synchronized(uninstallLock) {
                                    if (pendingUninstall === req) pendingUninstall = null
                                }
                            }
                            val msg = if (ok) "已卸载：$pkg" else "卸载未完成：$detail"
                            runOnUiThread { result.success(msg) }
                        }
                    }
                    "listInstalledApps" -> result.success(listLaunchableApps())
                    "startApp" -> {
                        val pkg = call.argument<String>("package_name") ?: ""
                        val i = packageManager.getLaunchIntentForPackage(pkg)
                        if (i == null) result.success("错误：找不到可启动应用 $pkg")
                        else { i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(i); result.success("已启动 $pkg") }
                    }
                    "stopApp" -> {
                        val pkg = call.argument<String>("package_name") ?: ""
                        result.success(stopApp(pkg))
                    }
                    "getNotifications" -> {
                        val limit = call.argument<Int>("limit") ?: 10
                        val includeOngoing = call.argument<Boolean>("include_ongoing") ?: false
                        result.success(readNotifications(limit, includeOngoing))
                    }
                    "getAppUsageTime" -> {
                        val pkg = call.argument<String>("package_name") ?: ""
                        val hours = call.argument<Int>("since_hours") ?: 24
                        val limit = call.argument<Int>("limit") ?: 20
                        val includeSystem = call.argument<Boolean>("include_system_apps") ?: false
                        result.success(getUsageStats(pkg, hours, limit, includeSystem))
                    }
                    "getDeviceLocation" -> result.success(getLocation())
                    "isIgnoringBatteryOptimizations" -> {
                        val pm = getSystemService(POWER_SERVICE) as android.os.PowerManager
                        result.success(pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "requestIgnoreBatteryOptimizations" -> {
                        try {
                            val intent = Intent(
                                android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                android.net.Uri.parse("package:$packageName")
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success("无法弹出电池优化豁免请求：${e.message}")
                        }
                    }
                    "deviceInfo" -> result.success(deviceInfo())
                    "captureScreenshot" -> captureScreenshot(result)
                    "requestLocationPermission" -> {
                        if (checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) ==
                            android.content.pm.PackageManager.PERMISSION_GRANTED) {
                            result.success("已授权")
                        } else {
                            requestPermissions(arrayOf(android.Manifest.permission.ACCESS_FINE_LOCATION), 4202)
                            result.success("已弹出定位权限请求")
                        }
                    }
                    "openNotificationAccessSettings" -> {
                        startActivity(Intent(android.provider.Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success("已打开通知使用权设置")
                    }
                    "openUsageAccessSettings" -> {
                        startActivity(Intent(android.provider.Settings.ACTION_USAGE_ACCESS_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success("已打开使用情况访问设置")
                    }
                    "openWriteSettings" -> {
                        startActivity(Intent(android.provider.Settings.ACTION_MANAGE_WRITE_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success("已打开修改系统设置授权页")
                    }
                    else -> result.notImplemented()
                }
            }

        // ===== 2026-12-09 浏览器自动化（安卓系统 WebView 内核）=====
        // 控制层 JS 脚本照二代 RuntimeBrowserAutomationController，
        // 这里只负责把 JS 注入 WebView + 返回结果。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "workspace2/browser")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "currentUrl" -> browserMainThread.post {
                        result.success(browserWebView?.url ?: "")
                    }
                    "hasPage" -> browserMainThread.post {
                        val wv = browserWebView
                        result.success(wv != null && wv.url != null &&
                            wv.url !in listOf("", "about:blank"))
                    }
                    "runJavaScript" -> {
                        val script = call.argument<String>("script") ?: ""
                        val returning = call.argument<Boolean>("returningResult") ?: false
                        browserMainThread.post {
                            try {
                                val wv = ensureBrowser()
                                if (returning) {
                                    wv.evaluateJavascript(script) { v -> result.success(v) }
                                } else {
                                    wv.evaluateJavascript(script, null)
                                    result.success("OK")
                                }
                            } catch (e: Exception) {
                                result.error("browser_js", e.message, null)
                            }
                        }
                    }
                    "navigate" -> {
                        val url = call.argument<String>("url") ?: ""
                        browserMainThread.post {
                            try {
                                ensureBrowser().loadUrl(url)
                                result.success(url)
                            } catch (e: Exception) {
                                result.error("browser_nav", e.message, null)
                            }
                        }
                    }
                    "navigateBack" -> browserMainThread.post {
                        ensureBrowser().goBack(); result.success("OK")
                    }
                    "close" -> browserMainThread.post {
                        browserWebView?.stopLoading(); result.success("OK")
                    }
                    "closeAll" -> browserMainThread.post {
                        browserWebView?.stopLoading(); result.success("OK")
                    }
                    "tabs" -> {
                        // 安卓 WebView 单标签：list 返回一项，其它动作给提示。
                        val action = call.argument<String>("action") ?: "list"
                        val wv = browserWebView
                        val tab = "[{\"sessionId\":\"main\",\"url\":\"${wv?.url ?: ""}\"}]"
                        result.success(
                            when (action) {
                                "list" -> tab
                                "create" -> tab
                                "select" -> tab
                                "close" -> "OK"
                                else -> tab
                            }
                        )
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
                    // 【2026-12-12】专用 APK 安装入口（照二代 AndroidPackageOperations.install）：
                    //   返回明确状态字符串，先查「未知来源」权限再调起安装器。
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) { result.success("错误：path 为空"); return@setMethodCallHandler }
                        try {
                            val file = File(path)
                            if (!file.isFile) { result.success("错误：APK 不存在"); return@setMethodCallHandler }
                            val info = packageManager.getPackageArchiveInfo(file.absolutePath, 0)
                            val appName = info?.packageName ?: file.name
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                startActivity(Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                                result.success("请先在设置里允许「安装未知来源应用」，安装包已保留（$appName），返回后重试即可。")
                                return@setMethodCallHandler
                            }
                            val uri = OperitOpenFileProvider.uriForFile(this, file)
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                clipData = android.content.ClipData.newRawUri(file.name, uri)
                            }
                            startActivity(intent)
                            result.success("已打开系统安装器（$appName），请在系统窗口点「安装」。")
                        } catch (e: Exception) {
                            result.success("调起安装器失败：${e.message}")
                        }
                    }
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
                             // 【2026-12-12 照二代真源 AndroidPackageOperations.install】
                             //   Android 8+ 即使 Manifest 声明 REQUEST_INSTALL_PACKAGES，
                             //   仍需用户手动授予「安装未知来源应用」。没授权时 ACTION_VIEW
                             //   会被系统静默拒绝（主人看到的「安装界面拉不起」）。
                             //   先跳设置页授权，安装包保留不丢。
                             if (file.name.endsWith(".apk", ignoreCase = true) &&
                                 android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O &&
                                 !packageManager.canRequestPackageInstalls()
                             ) {
                                 try {
                                     val settingsIntent = Intent(
                                         android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                         Uri.parse("package:$packageName")
                                     ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                     startActivity(settingsIntent)
                                     result.success(true)
                                 } catch (e: Exception) {
                                     result.success("请先到系统设置允许本应用安装未知来源应用，再重试安装")
                                 }
                                 return@setMethodCallHandler
                             }
                             startActivity(intent)
                             result.success(true)
                         } catch (e: Exception) {
                             result.error("open_failed", "${e.message}", null)
                         }
                     }
                     "hostFilesDir" -> result.success(filesDir.absolutePath)
                    // 【2026-12-27】IDE 无构建完整预览：把编译好的 dex 拷进 codeCacheDir、
                    //   设只读，再拉起 IdePreviewActivity 用 DexClassLoader 加载执行。
                    "launchDexPreview" -> {
                        val dexPath = call.argument<String>("dexPath")
                        val entryClass = call.argument<String>("entryClass") ?: "GameMain"
                        val label = call.argument<String>("label") ?: "完整预览"
                        @Suppress("UNCHECKED_CAST")
                        val soPaths = call.argument<List<String>>("soPaths") ?: emptyList()
                        val appDataDir = call.argument<String>("appDataDir") ?: ""
                        if (dexPath.isNullOrEmpty()) {
                            result.error("empty_dex", "dexPath is empty", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val src = File(dexPath)
                            if (!src.isFile) {
                                result.success("错误：dex 不存在 $dexPath")
                                return@setMethodCallHandler
                            }
                            // 每次换递增版本文件名，规避已 mmap 的 dex 覆盖失败
                            val stamp = System.currentTimeMillis()
                            val dst = File(codeCacheDir, "ide-preview-$stamp.dex")
                            src.inputStream().use { input ->
                                dst.outputStream().use { out -> input.copyTo(out) }
                            }
                            // Android 14+ (targetSdk>=34) 要求动态代码文件只读
                            dst.setReadOnly()
                            val safeSoPaths = ArrayList<String>()
                            for (soPath in soPaths) {
                                try {
                                    val soSrc = File(soPath)
                                    if (soSrc.isFile) {
                                        val soDst = File(codeCacheDir, "ide-so-${System.nanoTime()}-${soSrc.name}")
                                        soSrc.inputStream().use { input ->
                                            soDst.outputStream().use { out -> input.copyTo(out) }
                                        }
                                        soDst.setReadOnly()
                                        safeSoPaths.add(soDst.absolutePath)
                                    }
                                } catch (_: Exception) {}
                            }
                            val intent = Intent(this@MainActivity, IdePreviewActivity::class.java).apply {
                                putExtra("dexPath", dst.absolutePath)
                                putExtra("entryClass", entryClass)
                                putExtra("label", label)
                                putStringArrayListExtra("soPaths", safeSoPaths)
                                putExtra("appDataDir", appDataDir)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success("已启动完整预览：$entryClass")
                        } catch (e: Exception) {
                            result.error("launch_dex_failed", "${e.message}", null)
                        }
                    }
                    // 【2026-12-27】显式弹出「使用其他应用打开」面板，绝不硬跳浏览器。
                     //   Intent.createChooser 强制系统展示所有能处理该 MIME 的应用；
                     //   APK 仍走安装器专用逻辑。
                     "openWithChooser" -> {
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
                             if (file.name.endsWith(".apk", ignoreCase = true)) {
                                 val apkUri = OperitOpenFileProvider.uriForFile(this@MainActivity, file)
                                 val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                     setDataAndType(apkUri, "application/vnd.android.package-archive")
                                     addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                                     clipData = android.content.ClipData.newRawUri(file.name, apkUri)
                                 }
                                 startActivity(installIntent)
                                 result.success(true)
                                 return@setMethodCallHandler
                             }
                             val uri = OperitOpenFileProvider.uriForFile(this@MainActivity, file)
                             val mime = contentResolver.getType(uri) ?: "application/octet-stream"
                             val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                                 setDataAndType(uri, mime)
                                 addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                                 clipData = android.content.ClipData.newRawUri(file.name, uri)
                             }
                             val chooser = Intent.createChooser(viewIntent, "使用其他应用打开：${file.name}").apply {
                                 addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                             }
                             startActivity(chooser)
                             result.success(true)
                         } catch (e: Exception) {
                             result.error("open_with_failed", "${e.message}", null)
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

    // ===== 2026-12-09 系统操作辅助实现 =====
    private fun postSimpleNotification(title: String, body: String): Boolean {
        return try {
            val channelId = "workspace2_agent"
            if (android.os.Build.VERSION.SDK_INT >= 26) {
                val ch = android.app.NotificationChannel(channelId, "Agent", android.app.NotificationManager.IMPORTANCE_DEFAULT)
                (getSystemService(android.content.Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).createNotificationChannel(ch)
            }
            val b = if (android.os.Build.VERSION.SDK_INT >= 26) {
                android.app.Notification.Builder(this, channelId)
            } else {
                @Suppress("DEPRECATION")
                android.app.Notification.Builder(this)
            }
            b.setContentTitle(title).setContentText(body)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setAutoCancel(true)
            val nm = getSystemService(android.content.Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
            @Suppress("MissingPermission")
            nm.notify((System.currentTimeMillis() % 100000).toInt(), b.build())
            true
        } catch (e: Exception) { false }
    }

    private fun modifySetting(namespace: String, setting: String, value: String): String {
        return try {
            if (android.os.Build.VERSION.SDK_INT >= 23 && !android.provider.Settings.System.canWrite(this)) {
                return "错误：需要「修改系统设置」权限，请用户在引导页开启。"
            }
            val ok = when (namespace) {
                "secure" -> android.provider.Settings.Secure.putString(contentResolver, setting, value)
                "global" -> android.provider.Settings.Global.putString(contentResolver, setting, value)
                else -> android.provider.Settings.System.putString(contentResolver, setting, value)
            }
            if (ok) "已修改 $namespace.$setting=$value" else "修改失败：$namespace.$setting"
        } catch (e: Exception) { "修改系统设置失败：${e.message}" }
    }

    private fun getSetting(namespace: String, setting: String): String {
        return try {
            val v = when (namespace) {
                "secure" -> android.provider.Settings.Secure.getString(contentResolver, setting)
                "global" -> android.provider.Settings.Global.getString(contentResolver, setting)
                else -> android.provider.Settings.System.getString(contentResolver, setting)
            } ?: "（未设置）"
            "$namespace.$setting=$v"
        } catch (e: Exception) { "读取系统设置失败：${e.message}" }
    }

    private fun listLaunchableApps(): String {
        val pm = packageManager
        val apps = pm.getInstalledPackages(0).filter { pm.getLaunchIntentForPackage(it.packageName) != null }
        val sb = StringBuilder("已安装应用（${apps.size}）：\n")
        for (it in apps) {
            val label = it.applicationInfo?.let { ai -> pm.getApplicationLabel(ai).toString() } ?: it.packageName
            sb.append("· ${it.packageName} | $label\n")
        }
        return sb.toString()
    }

    private fun stopApp(pkg: String): String {
        return try {
            val am = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
            @Suppress("MissingPermission")
            am.killBackgroundProcesses(pkg)
            "已请求停止 $pkg"
        } catch (e: Exception) { "停止应用失败：${e.message}" }
    }

    private fun readNotifications(limit: Int, includeOngoing: Boolean): String {
        return try {
            CocoonNotificationListener.read(this, limit, includeOngoing)
        } catch (e: Exception) {
            "错误：读取通知失败：${e.message}（请用 open_notification_access_settings 授权通知使用权）"
        }
    }

    private fun getUsageStats(
        requestedPkg: String,
        hours: Int,
        limit: Int,
        includeSystem: Boolean,
    ): String {
        return try {
            val appOps = getSystemService(APP_OPS_SERVICE) as android.app.AppOpsManager
            @Suppress("DEPRECATION")
            val mode = appOps.checkOpNoThrow(
                android.app.AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(), packageName)
            if (mode != android.app.AppOpsManager.MODE_ALLOWED) {
                return "错误：读取应用使用时长需要「使用情况访问」权限。请用 open_usage_access_settings 引导用户开启。"
            }
            val end = System.currentTimeMillis()
            val start = end - hours.toLong() * 60L * 60L * 1000L
            val manager = getSystemService(USAGE_STATS_SERVICE) as android.app.usage.UsageStatsManager
            val requested = requestedPkg.trim().takeIf { it.isNotEmpty() }
            val pm = packageManager
            fun isSystem(info: android.content.pm.ApplicationInfo): Boolean =
                (info.flags and (android.content.pm.ApplicationInfo.FLAG_SYSTEM or
                    android.content.pm.ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0
            val entries = manager.queryAndAggregateUsageStats(start, end).values
                .mapNotNull { stats ->
                    if (requested != null && stats.packageName != requested) return@mapNotNull null
                    val info = try {
                        pm.getApplicationInfo(stats.packageName, 0)
                    } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                        return@mapNotNull null
                    }
                    val sys = isSystem(info)
                    if (!includeSystem && sys && requested == null) return@mapNotNull null
                    Triple(stats.packageName, pm.getApplicationLabel(info).toString(),
                        stats.totalTimeInForeground)
                }
                .sortedByDescending { it.third }
                .take(limit)
            val sb = StringBuilder("应用使用时长（最近 $hours 小时，${entries.size} 项）：\n")
            for ((pkg, label, ms) in entries) {
                val min = ms / 60000
                sb.append("· $label ($pkg) | ${min} 分钟\n")
            }
            sb.toString()
        } catch (e: Exception) {
            "错误：读取使用时长失败：${e.message}"
        }
    }

    private fun getLocation(): String {
        return try {
            if (checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED) {
                return "错误：定位权限未授予。请用 request_location_permission 申请，或在设置里授予。"
            }
            val lm = getSystemService(LOCATION_SERVICE) as android.location.LocationManager
            @Suppress("MissingPermission")
            val loc = lm.getLastKnownLocation(android.location.LocationManager.GPS_PROVIDER)
                ?: lm.getLastKnownLocation(android.location.LocationManager.NETWORK_PROVIDER)
            if (loc == null) "（暂无定位缓存，请稍后重试）"
            else "纬度=${loc.latitude}，经度=${loc.longitude}，精度=${loc.accuracy}m"
        } catch (e: Exception) { "获取定位失败：${e.message}" }
    }

    private fun deviceInfo(): String {
        return try {
            val sb = StringBuilder("设备信息：\n")
            sb.append("· 型号：${android.os.Build.MODEL}\n")
            sb.append("· 品牌：${android.os.Build.BRAND}\n")
            sb.append("· Android：${android.os.Build.VERSION.RELEASE} (API ${android.os.Build.VERSION.SDK_INT})\n")
            val metrics = resources.displayMetrics
            sb.append("· 屏幕：${metrics.widthPixels}×${metrics.heightPixels} @${metrics.density}dpi\n")
            val am = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
            val mi = android.app.ActivityManager.MemoryInfo()
            am.getMemoryInfo(mi)
            sb.append("· 可用内存：${mi.availMem / 1024 / 1024}MB / 总 ${mi.totalMem / 1024 / 1024}MB\n")
            sb.toString()
        } catch (e: Exception) { "设备信息获取失败：${e.message}" }
    }

    private fun captureScreenshot(result: io.flutter.plugin.common.MethodChannel.Result) {
        // 已有 projection 直接抓；没有就弹系统屏幕捕获授权（Android 5.0+/API 21 起可用，
        // 不依赖无障碍/root；Android 10 及以下无需前台服务）。
        if (mediaProjection != null) {
            result.success(captureWithProjection())
            return
        }
        try {
            val mpm = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            projectionResult = result
            startActivityForResult(mpm.createScreenCaptureIntent(), screenshotReqCode)
        } catch (e: Exception) {
            projectionResult = null
            result.success("截图授权启动失败：${e.message}")
        }
    }

    private fun captureWithProjection(): String {
        val mp = mediaProjection ?: return "错误：屏幕捕获未授权"
        var reader: ImageReader? = null
        var vd: android.hardware.display.VirtualDisplay? = null
        try {
            val metrics = resources.displayMetrics
            val w = metrics.widthPixels
            val h = metrics.heightPixels
            val density = metrics.densityDpi
            // RGBA_8888：可直接 copyPixelsFromBuffer，无需字节拼 Bitmap
            reader = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
            val latch = java.util.concurrent.CountDownLatch(1)
            val holder = arrayOfNulls<android.graphics.Bitmap>(1)
            reader.setOnImageAvailableListener({ r ->
                val img = r.acquireLatestImage()
                if (img != null) {
                    try {
                        val plane = img.planes[0]
                        val rowPadding = plane.rowStride - plane.pixelStride * w
                        val bmpW = w + rowPadding / plane.pixelStride
                        val bmp = android.graphics.Bitmap.createBitmap(
                            bmpW, h, android.graphics.Bitmap.Config.ARGB_8888)
                        bmp.copyPixelsFromBuffer(plane.buffer)
                        // 裁掉右侧 padding
                        holder[0] = if (bmpW == w) bmp
                            else android.graphics.Bitmap.createBitmap(bmp, 0, 0, w, h)
                    } finally {
                        img.close()
                    }
                    latch.countDown()
                }
            }, Handler(Looper.getMainLooper()))

            vd = mp.createVirtualDisplay(
                "workspace2-screenshot", w, h, density,
                android.hardware.display.DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface, null, null
            )
            // 等最多 3 秒拿一帧
            if (!latch.await(3, java.util.concurrent.TimeUnit.SECONDS)) {
                return "错误：截屏超时（未拿到画面帧）"
            }
            val bmp = holder[0] ?: return "错误：截屏无数据"
            val dir = java.io.File(cacheDir, "screenshots")
            if (!dir.exists()) dir.mkdirs()
            val f = java.io.File(dir, "shot_${System.currentTimeMillis()}.png")
            java.io.FileOutputStream(f).use { out ->
                bmp.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out)
            }
            bmp.recycle()
            return "截图已保存：${f.absolutePath}（${w}×${h}）"
        } catch (e: Exception) {
            return "截图失败：${e.message}"
        } finally {
            vd?.release()
            reader?.close()
        }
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