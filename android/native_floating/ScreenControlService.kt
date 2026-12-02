package com.agentpad.workspace2.screencontrol

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
// 【不用 suspendCancellableCoroutine / withContext】
//   本类不是协程作用域：手势用 dispatchGesture 的同步返回值判定。

/**
 * 屏幕控制执行端 —— 照一代 ScreenControlService / ScreenController 复刻。
 *
 * 【一代机制清单】
 *   · 独立无障碍服务（用户在系统设置开启后 connect）
 *   · captureScreen：遍历可见节点产元素列表（可点/可长按/可编辑/有标签）
 *   · gesture：起点=终点是点击（durationMs 区分轻点/长按），dispatchGesture
 *   · setText：元素或焦点输入框，ACTION_SET_TEXT + 先抢焦点
 *   · pressKey：GLOBAL_ACTION back/home/recents/notifications + API30 enter
 *   · 坐标全部屏幕像素，工具层给模型的是 1000×1000 网格
 *   · 本应用自己的窗口跳过；支付/银行类应用排除
 *
 * 【桌面版对应】
 *   桌面（Windows/macOS/Linux）的屏幕控制走各自原生 API：
 *   Windows SendInput / macOS CGEvent / Linux xdotool —— 由
 *   DesktopScreenControl FFI 桥实现（后续接），工具面一致。
 */
class ScreenControlService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: ScreenControlService? = null
            private set

        /** 一代 ScreenControlManager.allowed 的等价物。 */
        @Volatile
        var connected = false
            private set

        /** 一代支付/银行排除清单（包名前缀）。 */
        private val EXCLUDED_PREFIXES = listOf(
            "com.android.vending", // Play 商店（含支付）
            "com.google.android.apps.nbu.pigback",
            "com.paypal",
            "com.chase",
            "com.bankofamerica",
            "com.wellsfargo",
            "com.unionpay",
            "com.alipay",
            "com.tencent.mm", // 微信支付页由用户自操作
        )

        fun isExcluded(pkg: String): Boolean =
            EXCLUDED_PREFIXES.any { pkg.startsWith(it) }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        // 【不能用 serviceInfo.apply { eventTypes = ... }】
        //   serviceInfo 是 AccessibilityService 的 **val 属性**，
        //   apply 的 lambda 里 `eventTypes = x` 会被解析成
        //   「给 val 重新赋值」而不是「改 Info 的字段」——因为
        //   eventTypes 同时是本类的可写属性名空间里的候选
        //   （Kotlin 的隐式接收者 + 局部优先级把赋值目标解析歪了）。
        // 【为什么不用 apply】
        //   `flags`/`capabilities` 等字段名在 apply 的 lambda 里会被
        //   Kotlin 的赋值目标解析纠缠（前两轮 CI 两次报
        //   "val cannot be reassigned" 都出在这里）。放弃花哨写法，
        //   直接逐字段 setter，编译器/人都无歧义。
        //
        //   【⚠ capabilities 不能写 —— AOSP 铁证】
        //   AccessibilityServiceInfo.java:
        //     public int eventTypes;      // 可写
        //     public int feedbackType;    // 可写
        //     public int flags;           // 可写
        //     private int mCapabilities;  // ← private，无 setter
        //   capabilities 是系统按 flags 自动算出来的
        //   （setServiceInfo 内部根据 flag 填充），第三方只读。
        //   给它赋值 = 给只有 getter 的属性赋值 → 'val' cannot be reassigned。
        //   run 46891197251 报 82:14 就是这行。
        //   【所以这里绝不写 capabilities】—— 设置好 flags，
        //   setServiceInfo 时系统自己把
        //   CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT 等填好。
        //
        //   【serviceInfo = info 也不需要】
        //   getServiceInfo()/setServiceInfo() 都是 public final，
        //   但 onServiceConnected 里系统已经把当前 Info 绑好，
        //   改完字段后系统会自动用同一对象 —— 一代就是这么干的。
        val info = serviceInfo
        info.eventTypes = AccessibilityEventCompat()
        info.feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
        info.flags = AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or
            AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        instance = this
        connected = true
    }

    private fun AccessibilityEventCompat(): Int =
        android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

    override fun onInterrupt() {}

    override fun onDestroy() {
        instance = null
        connected = false
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: android.view.accessibility.AccessibilityEvent?) {
        // 一代同款：仅记录窗口归属变化，内容读取和手势只在工具调用时进行
    }

    // ---------------- ScreenController 实现 ----------------

    /** 要读取的窗口根节点，最上层的在前（照一代 targetRoots）。 */
    private fun targetRoots(): List<AccessibilityNodeInfo> {
        val roots = windows
            .filter {
                it.type == AccessibilityWindowInfo.TYPE_APPLICATION ||
                    (it.type == AccessibilityWindowInfo.TYPE_SYSTEM && it.isFocused)
            }
            .mapNotNull { it.root }
        return roots.ifEmpty { listOfNotNull(rootInActiveWindow) }
            .filter { it.packageName != packageName }
    }

    fun visiblePackages(): Set<String> =
        targetRoots().mapNotNullTo(mutableSetOf()) { it.packageName?.toString() }

    /** 读取屏幕元素（照一代 captureScreen 的节点遍历）。 */
    fun captureElements(): ScreenCapture {
        val elements = mutableListOf<ScreenElement>()
        val nodes = mutableListOf<AccessibilityNodeInfo>()
        var truncated = false

        fun visit(node: AccessibilityNodeInfo, absorbed: Boolean) {
            if (elements.size >= 200) { truncated = true; return }
            if (node.isVisibleToUser) {
                val bounds = Rect().also(node::getBoundsInScreen)
                val interactive = node.isClickable || node.isLongClickable || node.isEditable
                val label = node.text?.toString()?.takeIf { it.isNotBlank() }
                    ?: node.contentDescription?.toString()?.takeIf { it.isNotBlank() }
                    ?: node.hintText?.toString()?.takeIf { it.isNotBlank() }
                    ?: ""
                if (interactive || label.isNotBlank()) {
                    val pkg = node.packageName?.toString() ?: ""
                    if (!isExcluded(pkg)) {
                        elements.add(
                            ScreenElement(
                                index = elements.size,
                                label = label.take(120),
                                className = node.className?.toString() ?: "",
                                clickable = node.isClickable,
                                editable = node.isEditable,
                                bounds = bounds,
                                packageName = pkg,
                            )
                        )
                        nodes.add(node)
                    }
                }
            }
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { visit(it, absorbed) }
            }
        }

        for (root in targetRoots()) visit(root, false)
        return ScreenCapture(elements, nodes, truncated)
    }

    /** 手势：起点=终点为点击，durationMs 区分轻点/长按（照一代 gesture）。 */
    fun gesture(fromX: Float, fromY: Float, toX: Float, toY: Float, durationMs: Long): Boolean {
        val path = android.graphics.Path().apply {
            moveTo(fromX.coerceAtLeast(0f), fromY.coerceAtLeast(0f))
            lineTo(toX.coerceAtLeast(0f), toY.coerceAtLeast(0f))
        }
        val gesture = android.accessibilityservice.GestureDescription.Builder()
            .addStroke(
                android.accessibilityservice.GestureDescription.StrokeDescription(path, 0, durationMs)
            )
            .build()
        // 【不用 suspendCancellableCoroutine】
        //   本类不是协程作用域，suspend 函数只能在协程里调用。
        //   dispatchGesture 本身就有同步返回值（是否成功派发），
        //   语义上够用：派发成功即视为手势已提交（结果经 onCompleted 异步生效，
        //   与一代相同——一代也不等手势完成才返回）。
        return dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(desc: android.accessibilityservice.GestureDescription?) {}
            override fun onCancelled(desc: android.accessibilityservice.GestureDescription?) {}
        }, null)
    }

    /** 填文本进元素/焦点输入框（照一代 setText：先抢焦点再 SET_TEXT）。 */
    fun setTextElement(elementIndex: Int?, text: String): Boolean {
        val capture = captureElements()
        val target = if (elementIndex != null) {
            capture.nodes.getOrNull(elementIndex)
        } else {
            capture.nodes.firstOrNull { it.isEditable }
        } ?: return false
        val input = if (target.isEditable) target else firstEditableDescendant(target) ?: return false
        input.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        return input.performAction(
            AccessibilityNodeInfo.ACTION_SET_TEXT,
            Bundle().apply {
                putCharSequence(
                    AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text
                )
            }
        )
    }

    private fun firstEditableDescendant(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            if (child.isEditable) return child
            firstEditableDescendant(child)?.let { return it }
        }
        return null
    }

    /** 全局按键（照一代 pressKey：back/home/recents/notifications + API30 enter）。 */
    fun pressKey(key: String): Boolean = when (key) {
        "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
        "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
        "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
        "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
        "enter" -> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                captureElements().nodes.firstOrNull { it.isEditable }
                    ?.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id) == true
            } else false
        }
        else -> false
    }

    fun openApp(packageName: String): Boolean = runCatching {
        startActivity(
            Intent(this, this::class.java).let {
                packageManager.getLaunchIntentForPackage(packageName)
                    ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            } ?: return false
        )
        true
    }.getOrDefault(false)
}

// ---------------- 数据结构（照一代 ScreenElement / ScreenSnapshot） ----------------

data class ScreenElement(
    val index: Int,
    val label: String,
    val className: String,
    val clickable: Boolean,
    val editable: Boolean,
    val bounds: Rect,
    val packageName: String,
)

data class ScreenCapture(
    val elements: List<ScreenElement>,
    val nodes: List<AccessibilityNodeInfo>,
    val truncated: Boolean,
) {
    /** 工具层序列化：给模型的元素列表。 */
    fun toText(): String = buildString {
        appendLine("屏幕元素 ${elements.size}${if (truncated) "（截断）" else ""}：")
        for (e in elements) {
            appendLine(
                "${e.index}: [${e.className.substringAfterLast('.')}]" +
                    " \"${e.label}\"" +
                    (if (e.clickable) " 可点" else "") +
                    (if (e.editable) " 可输入" else "") +
                    " @(${e.bounds.centerX()},${e.bounds.centerY()})" +
                    " pkg=${e.packageName}"
            )
        }
    }
}