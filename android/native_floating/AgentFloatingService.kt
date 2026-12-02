package com.agentpad.workspace2.floating

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.text.Editable
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 对话小窗 —— 逐机制照一代 AgentFloatingService 复刻。
 *
 * 【一代机制清单（全部保留，主人定案：不用精简版）】
 *   · TYPE_APPLICATION_OVERLAY + FLAG_NOT_TOUCH_MODAL + TRANSLUCENT
 *   · 前台服务通知（IMPORTANCE_LOW + 关闭 action）
 *   · 原生触摸流：chrome（close/collapse/open/drag/header/bubble）与
 *     resize 手柄各占完整手势流，物理像素命中（dispatchTouchEvent 截获）
 *   · 三态：展开面板 / 气泡 140×48 / 关闭
 *   · 位置与尺寸记忆（SharedPreferences）
 *   · 边界 clamp（顶 24dp / 底 60dp）、尺寸下限 150×180
 *   · 可聚焦切换（NOT_FOCUSABLE 翻转，键盘交互）
 *   · 「↗ 打开完整对话」：拉起 Flutter 主界面并关小窗
 *
 * 【同一聊天引擎】
 *   数据经 MethodChannel 从 Flutter 的 DartExecutor（后台引擎）拉取：
 *     floating.getState  → {title, busy, messages:[{user,text}]}
 *     floating.send      → 文本（进同一个 ChatController.sendWithImages）
 *     floating.stop      → controller.stop()
 *   小窗**永远不是第二个引擎**，只是同一个 controller 的另一个视图 ——
 *   这正是一代 FloatingSessionHub 的铁律。
 *
 * 【为什么消息用原生 TextView 而不是嵌 FlutterView】
 *   往 WindowManager 悬浮窗里塞 FlutterView 需要第二个 FlutterEngine
 *   （渲染管线独占，主界面已有引擎会冲突），且 dart isolate 不能跨引擎
 *   共享内存 —— 那样就成了两个引擎两份数据，违背铁律。
 *   原生视图 + MethodChannel 拉快照 = 一个引擎、两个视图，语义与一代
 *   FloatingSessionHub（同一 ChatStore 两个 ComposeView）完全一致。
 */
class AgentFloatingService : Service() {
    companion object {
        private const val CHANNEL = "agent_floating_chat"
        private const val NOTICE = 0x5A42
        private const val OPEN = "agent.floating.OPEN"
        private const val CLOSE = "agent.floating.CLOSE"
        private const val FLUTTER_ENGINE_ID = "workspace2_main_engine"

        @Volatile
        var active = false
            private set

        fun open(context: Context, sessionId: String): Boolean {
            if (!Settings.canDrawOverlays(context)) {
                context.startActivity(
                    Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${context.packageName}"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
                Toast.makeText(context, "开启悬浮窗权限后，再点一次对话小窗", Toast.LENGTH_LONG).show()
                return false
            }
            context.startForegroundService(
                Intent(context, AgentFloatingService::class.java)
                    .setAction(OPEN).putExtra("session_id", sessionId)
            )
            return true
        }

        fun close(context: Context) {
            context.stopService(Intent(context, AgentFloatingService::class.java))
        }
    }

    private val ui = Handler(Looper.getMainLooper())
    private lateinit var windows: WindowManager
    private var container: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null

    private var sessionId = ""
    private var expanded = true
    private var frameWidth = 0
    private var frameHeight = 0

    // Flutter 侧快照（ui 线程更新）
    private var chatTitle = "对话小窗"
    private var busy = false
    private val messages = mutableListOf<Pair<Boolean, String>>() // (isUser, text)

    // 视图引用
    private var titleView: TextView? = null
    private var bubbleView: TextView? = null
    private var statusView: TextView? = null
    private var messagesColumn: LinearLayout? = null
    private var messagesScroll: ScrollView? = null
    private var inputEdit: EditText? = null
    private var sendBtn: TextView? = null

    // 原生触摸流（照一代）
    private val resizeHitRect = RectF()
    private var resizePointerId = MotionEvent.INVALID_POINTER_ID
    private var resizeStartRawX = 0f
    private var resizeStartRawY = 0f
    private var resizeStartWidth = 0
    private var resizeStartHeight = 0
    private val chromeHitRects = mutableMapOf<String, RectF>()
    private var chromePointerId = MotionEvent.INVALID_POINTER_ID
    private var chromeAction: String? = null
    private val chromeDownRect = RectF()
    private var chromeStartRawX = 0f
    private var chromeStartRawY = 0f
    private var chromeStartX = 0
    private var chromeStartY = 0
    private var chromeMoved = false
    private val chromeTouchSlop by lazy { ViewConfiguration.get(this).scaledTouchSlop }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).roundToInt()

    private fun accentColor() = 0xFF5B67E8.toInt()
    private fun violetColor() = 0xFF7C5CF0.toInt()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == CLOSE) { stopSelf(); return START_NOT_STICKY }
        val target = intent?.getStringExtra("session_id").orEmpty()
        if (target.isBlank() || !Settings.canDrawOverlays(this)) {
            stopSelf(); return START_NOT_STICKY
        }
        sessionId = target
        ensureNotification()
        if (container == null) installWindow()
        applyExpandedState(true)
        pullFlutterState(true)
        return START_NOT_STICKY
    }

    // ---------------- MethodChannel：同一聊天引擎 ----------------

    private fun channel(): MethodChannel? {
        val engine = FlutterEngineCache.getInstance().get(FLUTTER_ENGINE_ID)
            ?: return null
        return MethodChannel(engine.dartExecutor.binaryMessenger, "workspace2/floating")
    }

    /** 从 Flutter 拉会话快照（消息/标题/busy）。 */
    private fun pullFlutterState(force: Boolean) {
        val ch = channel() ?: return
        ch.invokeMethod("getState", sessionId, object : MethodChannel.Result {
            override fun success(result: Any?) {
                ui.post {
                    val m = result as? Map<*, *> ?: return@post
                    chatTitle = (m["title"] as? String) ?: chatTitle
                    busy = m["busy"] as? Boolean ?: false
                    val list = m["messages"] as? List<*> ?: return@post
                    messages.clear()
                    for (e in list) {
                        val em = e as? Map<*, *> ?: continue
                        messages.add(
                            (em["user"] as? Boolean ?: false) to (em["text"] as? String ?: "")
                        )
                    }
                    refreshMessagesView()
                    refreshChrome()
                }
            }
            override fun error(code: String?, msg: String?, details: Any?) {}
            override fun notImplemented() {}
        })
    }

    private fun sendToFlutter(text: String, onResult: (Boolean) -> Unit) {
        val ch = channel() ?: run { onResult(false); return }
        ch.invokeMethod("send", mapOf("sessionId" to sessionId, "text" to text),
            object : MethodChannel.Result {
                override fun success(result: Any?) = onResult(result as? Boolean == true)
                override fun error(code: String?, msg: String?, details: Any?) = onResult(false)
                override fun notImplemented() = onResult(false)
            })
    }

    private fun stopFlutter() {
        channel()?.invokeMethod("stop", sessionId)
    }

    /** Flutter 侧每 300ms 推一次状态（服务里轮询拉，保持实时）。 */
    private val pullTicker = object : Runnable {
        override fun run() {
            if (!active) return
            pullFlutterState(false)
            ui.postDelayed(this, 300)
        }
    }

    // ---------------- 窗体安装（照一代 installWindow 结构） ----------------

    private fun installWindow() {
        windows = getSystemService(WindowManager::class.java)
        val prefs = getSharedPreferences("agent_floating", MODE_PRIVATE)
        val bounds = resources.displayMetrics
        val savedWidth = prefs.getInt("width", dp(260))
        val savedHeight = prefs.getInt("height", dp(360))
        frameWidth = savedWidth.coerceIn(dp(150).coerceAtMost(bounds.widthPixels), bounds.widthPixels)
        frameHeight = savedHeight.coerceIn(dp(180).coerceAtMost(bounds.heightPixels),
            (bounds.heightPixels * 0.85f).toInt().coerceAtLeast(dp(180).coerceAtMost(bounds.heightPixels)))
        params = WindowManager.LayoutParams(
            frameWidth, frameHeight,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.LEFT
            x = prefs.getInt("x", dp(12))
            y = prefs.getInt("y", dp(100))
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
        }

        // 触摸宿主：chrome 与 resize 拥有完整原生手势流（照一代 dispatchTouchEvent）
        val host = object : FrameLayout(this@AgentFloatingService) {
            override fun dispatchTouchEvent(event: MotionEvent): Boolean {
                if (dispatchChromeTouch(event)) return true
                if (dispatchResizeTouch(event)) return true
                return super.dispatchTouchEvent(event)
            }
        }

        buildExpandedContent(host)
        buildBubbleContent(host)

        container = host
        runCatching { windows.addView(host, params) }.onSuccess {
            active = true
            ui.postDelayed(pullTicker, 300)
        }.onFailure {
            Toast.makeText(this, "小窗开启失败：${it.message}", Toast.LENGTH_LONG).show()
            stopSelf()
        }
    }

    // ---------------- 展开面板内容（原生，配色对齐一代） ----------------

    private fun buildExpandedContent(host: FrameLayout) {
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                cornerRadius = dp(24).toFloat()
                setColor(0xFFF6F7FA.toInt())
                setStroke(dp(1), (0xFF5B67E8 * 0.4f).toInt() or 0x66000000.toInt())
            }
            clipChildren = true
        }

        // ---- 标题栏（拖动手柄 + 三按钮，照一代 recordChromeBounds("header"/"drag")）----
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = GradientDrawable().apply {
                orientation = GradientDrawable.Orientation.LEFT_RIGHT
                colors = intArrayOf(accentColor(), violetColor())
            }
            setPadding(dp(12), 0, dp(4), 0)
        }
        titleView = TextView(this).apply {
            text = chatTitle
            setTextColor(0xFFFFFFFF.toInt())
            textSize = 13f
            maxLines = 1
            typeface = Typeface.DEFAULT_BOLD
            layoutParams = LinearLayout.LayoutParams(0, dp(36), 1f)
        }
        header.addView(titleView)
        // drag 命中区 = 标题文字区域（照一代 weight(1f) 的 drag 区）
        titleView!!.post {
            recordChromeBounds("drag", titleView!!)
            recordChromeBounds("header", header)
        }
        header.addView(headButton("↗", "open"))
        header.addView(headButton("−", "collapse"))
        header.addView(headButton("×", "close"))
        panel.addView(header, LinearLayout.LayoutParams(-1, dp(36)))

        // ---- 消息区 ----
        messagesScroll = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(-1, 0, 1f)
            setPadding(0, dp(6), 0, dp(6))
            isVerticalScrollBarEnabled = false
        }
        messagesColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(8), 0, dp(8), 0)
        }
        messagesScroll!!.addView(messagesColumn)
        panel.addView(messagesScroll)

        // ---- 输入行 ----
        val inputRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(4), dp(8), dp(4))
            setBackgroundColor(0xFFFFFFFF.toInt())
        }
        inputEdit = EditText(this).apply {
            hint = "发消息…"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setTextColor(0xFF10131A.toInt())
            setHintTextColor(0xFFA8AEBB.toInt())
            background = null
            setPadding(dp(4), dp(6), dp(4), dp(6))
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: Editable?) {
                    refreshSendButton()
                }
            })
        }
        inputRow.addView(inputEdit)
        sendBtn = TextView(this).apply {
            text = "↑"
            gravity = Gravity.CENTER
            setTextColor(0xFFFFFFFF.toInt())
            textSize = 14f
            typeface = Typeface.DEFAULT_BOLD
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(accentColor())
            }
            layoutParams = LinearLayout.LayoutParams(dp(28), dp(28)).apply {
                marginStart = dp(6)
            }
            // 点击在 chrome 流之外，走普通 onClick
            setOnClickListener {
                val t = inputEdit!!.text.toString().trim()
                if (busy) { stopFlutter(); return@setOnClickListener }
                if (t.isEmpty()) return@setOnClickListener
                sendToFlutter(t) { ok ->
                    ui.post {
                        if (ok) {
                            inputEdit!!.setText("")
                            hideKeyboard()
                        }
                    }
                }
            }
        }
        inputRow.addView(sendBtn)
        panel.addView(inputRow, LinearLayout.LayoutParams(-1, -2))

        // ---- 底部状态 + resize 手柄（照一代 16dp 行 + "◢"）----
        val footer = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(0xFFFFFFFF.toInt())
        }
        statusView = TextView(this).apply {
            text = "拖动右下角缩放"
            setTextColor(0xFF7D8492.toInt())
            textSize = 8f
            setPadding(dp(12), 0, 0, 0)
            layoutParams = LinearLayout.LayoutParams(0, dp(16), 1f)
        }
        footer.addView(statusView)
        val resizeHandle = TextView(this).apply {
            text = "◢"
            gravity = Gravity.CENTER
            setTextColor(accentColor())
            textSize = 16f
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(16))
            post { recordChromeBounds("__resize__", this) }
        }
        footer.addView(resizeHandle)
        panel.addView(footer, LinearLayout.LayoutParams(-1, dp(16)))

        host.addView(panel, FrameLayout.LayoutParams(-1, -1))
    }

    // ---------------- 气泡内容（收起态，140×48） ----------------

    private fun buildBubbleContent(host: FrameLayout) {
        bubbleView = TextView(this).apply {
            text = "AG  对话"
            gravity = Gravity.CENTER
            setTextColor(0xFFFFFFFF.toInt())
            textSize = 14f
            typeface = Typeface.DEFAULT_BOLD
            background = GradientDrawable().apply {
                cornerRadius = dp(22).toFloat()
                setColor(accentColor())
            }
            visibility = View.GONE
            post { recordChromeBounds("bubble", this) }
        }
        host.addView(bubbleView, FrameLayout.LayoutParams(-1, -1))
    }

    private fun headButton(label: String, action: String): TextView {
        return TextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(0xFFFFFFFF.toInt())
            textSize = 15f
            layoutParams = LinearLayout.LayoutParams(dp(28), dp(28))
            post { recordChromeBounds(action, this) }
        }
    }

    // ---------------- 视图刷新 ----------------

    private fun refreshMessagesView() {
        val col = messagesColumn ?: return
        col.removeAllViews()
        for ((isUser, text) in messages.takeLast(50)) {
            val tv = TextView(this).apply {
                this.text = if (text.isBlank()) "…" else text
                textSize = 12f
                maxLines = 6
                setPadding(dp(10), dp(6), dp(10), dp(6))
                background = GradientDrawable().apply {
                    cornerRadius = dp(12).toFloat()
                    setColor(if (isUser) accentColor() else 0xFFFAFBFC.toInt())
                }
                setTextColor(if (isUser) 0xFFFFFFFF.toInt() else 0xFF10131A.toInt())
                layoutParams = LinearLayout.LayoutParams(-2, -2).apply {
                    gravity = if (isUser) Gravity.END else Gravity.START
                    topMargin = dp(6)
                }
            }
            col.addView(tv)
        }
        messagesScroll?.post { messagesScroll?.fullScroll(View.FOCUS_DOWN) }
    }

    private fun refreshChrome() {
        titleView?.text = chatTitle
        statusView?.text = if (busy) "生成中" else "拖动右下角缩放"
        bubbleView?.text = if (busy) "AG  工作中" else "AG  对话"
        refreshSendButton()
        refreshMessagesView()
    }

    private fun refreshSendButton() {
        val b = sendBtn ?: return
        if (busy) {
            b.text = "×"
            b.background = (b.background as GradientDrawable).apply { setColor(0xFFFDECEC.toInt()) }
            b.setTextColor(0xFFE8508C.toInt())
        } else {
            b.text = "↑"
            b.background = (b.background as GradientDrawable).apply { setColor(accentColor()) }
            b.setTextColor(0xFFFFFFFF.toInt())
        }
    }

    // ---------------- 原生触摸流（逐机制照一代） ----------------

    private fun recordChromeBounds(key: String, v: View) {
        val loc = IntArray(2)
        v.getLocationInWindow(loc)
        val w = v.width
        val h = v.height
        chromeHitRects.getOrPut(key) { RectF() }.set(
            loc[0].toFloat(), loc[1].toFloat(),
            (loc[0] + w).toFloat(), (loc[1] + h).toFloat()
        )
        // 转换成窗体坐标（host 内）
        val hostLoc = IntArray(2)
        container?.getLocationInWindow(hostLoc)
        val r = chromeHitRects[key]!!
        r.offset(-hostLoc[0].toFloat(), -hostLoc[1].toFloat())
    }

    private fun dispatchChromeTouch(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            chromePointerId = MotionEvent.INVALID_POINTER_ID
            if (resizePointerId != MotionEvent.INVALID_POINTER_ID) return false
            val key = if (expanded) {
                listOf("close", "collapse", "open", "drag", "header").firstOrNull {
                    chromeHitRects[it]?.contains(event.x, event.y) == true
                }
            } else "bubble".takeIf { chromeHitRects[it]?.contains(event.x, event.y) == true }
            if (key == null) return false
            chromeAction = key
            chromePointerId = event.getPointerId(0)
            chromeStartRawX = event.rawX
            chromeStartRawY = event.rawY
            chromeStartX = params?.x ?: 0
            chromeStartY = params?.y ?: 0
            chromeMoved = false
            chromeDownRect.set(chromeHitRects.getValue(key))
            return true
        }
        if (chromePointerId == MotionEvent.INVALID_POINTER_ID) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                val index = event.findPointerIndex(chromePointerId)
                if (index < 0) { cancelChromeTouch(); return true }
                val rawX = event.rawX + event.getX(index) - event.x
                val rawY = event.rawY + event.getY(index) - event.y
                updateChromeDrag(rawX, rawY)
            }
            MotionEvent.ACTION_UP -> {
                val key = chromeAction
                updateChromeDrag(event.rawX, event.rawY)
                val clicked = !chromeMoved && chromeDownRect.contains(event.x, event.y)
                cancelChromeTouch()
                saveBounds()
                if (clicked) when (key) {
                    "close" -> stopSelf()
                    "collapse" -> applyExpandedState(false)
                    "open" -> openFullChat()
                    "bubble" -> applyExpandedState(true)
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.getPointerId(event.actionIndex) == chromePointerId) {
                    cancelChromeTouch(); saveBounds()
                }
            }
            MotionEvent.ACTION_CANCEL -> { cancelChromeTouch(); saveBounds() }
        }
        return true
    }

    private fun updateChromeDrag(rawX: Float, rawY: Float) {
        val dx = rawX - chromeStartRawX
        val dy = rawY - chromeStartRawY
        if (abs(dx) > chromeTouchSlop || abs(dy) > chromeTouchSlop) chromeMoved = true
        if (chromeMoved && chromeAction in setOf("drag", "header", "bubble")) {
            params?.let {
                it.x = chromeStartX + dx.roundToInt()
                it.y = chromeStartY + dy.roundToInt()
            }
            clampBounds(); updateWindow()
        }
    }

    private fun cancelChromeTouch() {
        chromePointerId = MotionEvent.INVALID_POINTER_ID
        chromeAction = null
        chromeMoved = false
    }

    private fun dispatchResizeTouch(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            resizePointerId = MotionEvent.INVALID_POINTER_ID
            if (!expanded || resizeHitRect.isEmpty) return false
            val hit = RectF(resizeHitRect).apply {
                inset(-dp(8).toFloat(), -dp(8).toFloat())
            }
            if (!hit.contains(event.x, event.y)) return false
            resizePointerId = event.getPointerId(0)
            resizeStartRawX = event.rawX
            resizeStartRawY = event.rawY
            resizeStartWidth = frameWidth
            resizeStartHeight = frameHeight
            return true
        }
        if (resizePointerId == MotionEvent.INVALID_POINTER_ID) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                val index = event.findPointerIndex(resizePointerId)
                if (index >= 0) {
                    val rawX = event.rawX + event.getX(index) - event.x
                    val rawY = event.rawY + event.getY(index) - event.y
                    resizeTo(
                        resizeStartWidth + (rawX - resizeStartRawX).roundToInt(),
                        resizeStartHeight + (rawY - resizeStartRawY).roundToInt()
                    )
                } else finishResizeTouch()
            }
            MotionEvent.ACTION_UP -> {
                resizeTo(
                    resizeStartWidth + (event.rawX - resizeStartRawX).roundToInt(),
                    resizeStartHeight + (event.rawY - resizeStartRawY).roundToInt()
                )
                finishResizeTouch()
            }
            MotionEvent.ACTION_CANCEL -> finishResizeTouch()
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.getPointerId(event.actionIndex) == resizePointerId) finishResizeTouch()
            }
        }
        return true
    }

    private fun finishResizeTouch() {
        resizePointerId = MotionEvent.INVALID_POINTER_ID
        saveBounds()
    }

    private fun resizeTo(width: Int, height: Int) {
        val metrics = resources.displayMetrics
        val nextWidth = width.coerceIn(dp(150).coerceAtMost(metrics.widthPixels), metrics.widthPixels)
        val nextHeight = height.coerceIn(dp(180).coerceAtMost(metrics.heightPixels),
            (metrics.heightPixels * 0.9f).toInt().coerceAtLeast(dp(180).coerceAtMost(metrics.heightPixels)))
        if (frameWidth == nextWidth && frameHeight == nextHeight) return
        frameWidth = nextWidth
        frameHeight = nextHeight
        params?.width = frameWidth
        params?.height = frameHeight
        clampBounds(); updateWindow()
    }

    private fun applyExpandedState(value: Boolean) {
        expanded = value
        if (!value) hideKeyboard()
        setWindowFocusable(value)
        val p = params ?: return
        p.width = if (value) frameWidth else dp(140)
        p.height = if (value) frameHeight else dp(48)
        clampBounds(); updateWindow()
        // 视图切换
        container?.let { c ->
            for (i in 0 until c.childCount) {
                val child = c.getChildAt(i)
                child.visibility = when {
                    i == 0 -> if (value) View.VISIBLE else View.GONE
                    else -> if (value) View.GONE else View.VISIBLE
                }
            }
        }
        if (!value) {
            // 气泡态 drag = 整颗气泡
            bubbleView?.post { recordChromeBounds("bubble", bubbleView!!) }
        } else {
            titleView?.post { recordChromeBounds("drag", titleView!!) }
        }
    }

    private fun clampBounds() {
        val metrics = resources.displayMetrics
        val p = params ?: return
        p.x = p.x.coerceIn(0, (metrics.widthPixels - p.width).coerceAtLeast(0))
        p.y = p.y.coerceIn(dp(24), (metrics.heightPixels - dp(60)).coerceAtLeast(dp(24)))
    }

    private fun updateWindow() {
        val c = container ?: return
        val p = params ?: return
        runCatching { windows.updateViewLayout(c, p) }
    }

    private fun setWindowFocusable(focusable: Boolean) {
        val p = params ?: return
        val next = if (focusable) p.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()
        else p.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        if (p.flags == next) return
        p.flags = next
        updateWindow()
    }

    private fun hideKeyboard() {
        container?.let {
            getSystemService(InputMethodManager::class.java)
                .hideSoftInputFromWindow(it.windowToken, 0)
            it.clearFocus()
        }
    }

    private fun saveBounds() {
        val p = params ?: return
        getSharedPreferences("agent_floating", MODE_PRIVATE).edit()
            .putInt("x", p.x).putInt("y", p.y)
            .putInt("width", frameWidth).putInt("height", frameHeight)
            .apply()
    }

    private fun openFullChat() {
        hideKeyboard()
        runCatching {
            // 拉起 Flutter 主 Activity（FlutterActivity），由它自己恢复会话
            val pm = packageName
            val intent = packageManager.getLaunchIntentForPackage(pm)
            intent?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
            startActivity(intent)
            stopSelf()
        }.onFailure {
            Toast.makeText(this, "打开完整对话失败：${it.message}", Toast.LENGTH_LONG).show()
        }
    }

    private fun ensureNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "对话小窗", NotificationManager.IMPORTANCE_LOW)
        )
        val stop = PendingIntent.getService(
            this, NOTICE,
            Intent(this, AgentFloatingService::class.java).setAction(CLOSE),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        startForeground(
            NOTICE,
            Notification.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Workspace 对话小窗")
                .setContentText("可发送消息、停止生成和调整窗口大小")
                .setOngoing(true)
                .addAction(android.R.drawable.ic_menu_close_clear_cancel, "关闭小窗", stop)
                .build()
        )
    }

    override fun onDestroy() {
        active = false
        ui.removeCallbacks(pullTicker)
        if (params != null) saveBounds()
        container?.let { runCatching { windows.removeViewImmediate(it) } }
        container = null
        titleView = null; bubbleView = null; statusView = null
        messagesColumn = null; messagesScroll = null
        inputEdit = null; sendBtn = null
        chromeHitRects.clear()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}