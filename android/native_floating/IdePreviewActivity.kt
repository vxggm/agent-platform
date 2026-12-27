package com.agentpad.workspace2

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.TextView
import dalvik.system.DexClassLoader
import java.io.File

/**
 * IDE 无构建完整预览宿主（dex 层热加载，2026-12-27）。
 *
 * 【为什么是反射约定而不是共享接口】
 *   IDE 的 ecj 编译 classpath 只有 android.jar，没有宿主 APK 的 classes.jar，
 *   所以动态 dex 里不能 implements 宿主接口。改用纯 android.jar 可表达的约定：
 *     public class GameMain {
 *         public static View createView(Activity activity) { ... }
 *         public static void onDestroy() { }   // 可选
 *     }
 *   入口类名由 intent 的 entryClass 传入，宿主反射调用 createView(Activity)，
 *   把返回的 View 铺满容器，游戏逻辑（SurfaceView/帧循环/触控）真跑起来。
 *
 * 【Android 14/15/16 限制应对】
 *   · dex 落 codeCacheDir（应用私有目录，不用 sdcard）
 *   · 写完后 setReadOnly()，满足 targetSdk>=34 的只读要求
 *   · 每次编译带递增版本号文件名，规避 mmap 覆盖失败
 *   · 纯标准 DexClassLoader，零隐藏 API、零反射注入 ActivityThread
 */
class IdePreviewActivity : Activity() {

    private var loadedClassLoader: DexClassLoader? = null
    private var entryClass: String? = null
    private var container: FrameLayout? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dexPath = intent.getStringExtra("dexPath").orEmpty()
        entryClass = intent.getStringExtra("entryClass").orEmpty()
        val label = intent.getStringExtra("label") ?: "完整预览"
        val soPaths = intent.getStringArrayListExtra("soPaths") ?: arrayListOf()
        val appDataDir = intent.getStringExtra("appDataDir").orEmpty()

        val root = FrameLayout(this).apply { setBackgroundColor(Color.rgb(0x1E, 0x1F, 0x22)) }
        val host = FrameLayout(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
        container = host
        root.addView(host)

        // 顶部「返回 IDE」细条，不遮挡游戏主体
        val bar = TextView(this).apply {
            text = "← 返回 IDE   ·   $label"
            textSize = 12f
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.argb(0xD8, 0x2B, 0x2D, 0x30))
            setPadding(20, 14, 20, 14)
            gravity = Gravity.CENTER_VERTICAL
            setOnClickListener { finish() }
        }
        root.addView(bar, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.TOP,
        ))
        setContentView(root)

        if (dexPath.isEmpty() || entryClass.isNullOrEmpty()) {
            showError("缺少 dexPath 或 entryClass")
            return
        }
        val dexFile = File(dexPath)
        if (!dexFile.isFile) {
            showError("dex 文件不存在：$dexPath")
            return
        }
        try {
            // 先加载关联原生库（宿主权限范围内，System.load 私有目录只读副本）
            for (so in soPaths) {
                val soFile = File(so)
                if (soFile.isFile) {
                    System.load(soFile.absolutePath)
                }
            }
            val optimizedDir = File(codeCacheDir, "dex-opt").apply { mkdirs() }
            val loader = DexClassLoader(dexFile.absolutePath, optimizedDir.absolutePath, null, classLoader)
            loadedClassLoader = loader
            val clazz = loader.loadClass(entryClass)
            // 约定二选一：createView(Activity, String) 优先（第二参 = 隔离数据目录），
            // 否则退回 createView(Activity)。用纯 android.jar 类型，动态 dex 零宿主依赖。
            val createView = try {
                clazz.getMethod("createView", Activity::class.java, String::class.java)
            } catch (_: NoSuchMethodException) {
                clazz.getMethod("createView", Activity::class.java)
            }
            val view = if (createView.parameterTypes.size == 2) {
                createView.invoke(null, this, appDataDir)
            } else {
                createView.invoke(null, this)
            } as? View
            if (view == null) {
                showError("$entryClass.createView(Activity) 返回 null")
                return
            }
            host.addView(view, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ))
        } catch (e: Throwable) {
            Log.e("IdePreviewActivity", "load dex failed", e)
            showError("加载失败：${e.javaClass.simpleName}: ${e.message}")
        }
    }

    private fun showError(msg: String) {
        container?.removeAllViews()
        container?.addView(TextView(this).apply {
            text = msg
            textSize = 13f
            setTextColor(Color.rgb(0xFF, 0x9A, 0x9A))
            setPadding(24, 24, 24, 24)
        })
    }

    override fun onDestroy() {
        try {
            loadedClassLoader?.loadClass(entryClass)
                ?.getMethod("onDestroy")
                ?.invoke(null)
        } catch (_: Throwable) {
            // onDestroy 是可选约定，缺省忽略
        }
        container?.removeAllViews()
        loadedClassLoader = null
        super.onDestroy()
    }
}
