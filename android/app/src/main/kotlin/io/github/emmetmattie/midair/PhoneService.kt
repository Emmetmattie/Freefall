package io.github.emmetmattie.midair

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.animation.ValueAnimator
import android.content.Intent
import android.graphics.*
import android.net.Uri
import android.os.*
import android.speech.tts.TextToSpeech
import android.util.Base64
import android.view.*
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.*
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.roundToInt

/** Midair's eyes and hands. Does nothing until you ask for something. */
class PhoneService : AccessibilityService(), Phone {
    private val ui = Handler(Looper.getMainLooper())
    private val windows by lazy { getSystemService(WindowManager::class.java) }
    private var agent: Agent? = null
    private var scale = 1f              // screen pixels per screenshot pixel
    private var tts: TextToSpeech? = null
    private var ttsReady = false

    private lateinit var bloom: BloomView
    private lateinit var bloomAt: WindowManager.LayoutParams
    private var pill: LinearLayout? = null
    private var pillText: TextView? = null
    private var card: View? = null
    private var pendingAsk: (() -> Unit)? = null

    override fun onServiceConnected() {
        live = this
        tts = TextToSpeech(this) { ttsReady = it == TextToSpeech.SUCCESS }
        bloom = BloomView(this)
        bloomAt = params(dp(68), dp(68)).apply { x = resources.displayMetrics.widthPixels - dp(76); y = resources.displayMetrics.heightPixels * 2 / 3 }
        bloom.setOnTouchListener(Drag())
        bloom.contentDescription = "Midair: tap and talk"
        windows.addView(bloom, bloomAt)
    }
    override fun onAccessibilityEvent(e: AccessibilityEvent?) {}
    override fun onInterrupt() {}
    override fun onUnbind(intent: Intent?): Boolean { shutDown(); return super.onUnbind(intent) }
    override fun onDestroy() { shutDown(); super.onDestroy() }
    private fun shutDown() {
        if (live !== this) return
        live = null; stop(); tts?.shutdown(); hidePill()
        runCatching { windows.removeView(bloom) }
    }

    // MARK: starting and stopping (main thread)

    val busy get() = agent != null
    fun start(task: String) = begin(task, Prefs(this).key, Prefs(this).model, Agent.BASE)

    internal fun begin(task: String, key: String, model: String, base: String) {
        if (task.isBlank()) return
        stop()
        if (key.isBlank()) { openApp(); return }
        lateinit var mine: Agent
        mine = Agent(this, key, model, base) { s -> ui.post { if (agent === mine) showPill(s, true) } }
        agent = mine
        showPill("Thinking…", true); bloom.mood = BloomView.Mood.WORKING; touchable(false)
        Thread({
            Thread.sleep(400)                       // let our own screen get out of the way
            val answer = try { mine.run(task) } catch (e: InterruptedException) { null }
                catch (e: Agent.Failure) { e.message } catch (e: Exception) { "Something went wrong: ${e.javaClass.simpleName}" }
            ui.post {
                if (agent !== mine) return@post
                agent = null; settle()
                lastAnswer = answer
                if (answer != null) {
                    showPill(answer, false); say(answer)
                    ui.postDelayed({ if (agent == null) hidePill() }, 5000L + answer.length * 60L)
                } else hidePill()
            }
        }, "midair-agent").start()
    }

    fun stop() {
        agent?.stop(); agent = null
        pendingAsk?.invoke(); hideCard(); tts?.stop(); hidePill()
        if (::bloom.isInitialized) settle()
    }
    private fun settle() { bloom.mood = BloomView.Mood.IDLE; touchable(true) }
    private fun say(s: String) { if (ttsReady && Prefs(this).speak) tts?.speak(s, TextToSpeech.QUEUE_FLUSH, null, "midair") }
    private fun openApp() = startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    // MARK: floating pieces (main thread)

    private fun dp(v: Int) = (v * resources.displayMetrics.density).roundToInt()
    private fun params(w: Int, h: Int) = WindowManager.LayoutParams(w, h, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
        PixelFormat.TRANSLUCENT).apply {
        gravity = Gravity.TOP or Gravity.START
        layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
    }
    private fun box(color: Int, radius: Int) = android.graphics.drawable.GradientDrawable().apply { setColor(color); cornerRadius = dp(radius).toFloat() }

    /** While it works, the cloud is a pointer: taps pass through it. */
    private fun touchable(on: Boolean) {
        val f = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        bloomAt.flags = if (on) bloomAt.flags and f.inv() else bloomAt.flags or f
        bloomAt.alpha = if (on) 1f else 0.75f        // Android only lets touches through see-through windows
        runCatching { windows.updateViewLayout(bloom, bloomAt) }
    }

    /** A slim bar at the very top, next to the camera, so it never covers what it's working on. */
    private fun showPill(text: String, working: Boolean) {
        val p = pill ?: LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = box(0xF0140A05.toInt(), 22); setPadding(dp(14), dp(6), dp(14), dp(6))
            val label = TextView(context).apply { setTextColor(Color.WHITE); textSize = 14f; ellipsize = android.text.TextUtils.TruncateAt.END }
            addView(label, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)); pillText = label
            addView(TextView(context).apply { this.text = "Stop"; tag = "stop"; textSize = 14f; setTextColor(ORANGE); typeface = Typeface.DEFAULT_BOLD; setPadding(dp(14), dp(4), 0, dp(4)) })
            setOnClickListener { if (busy) this@PhoneService.stop() else { tts?.stop(); hidePill() } }
            val at = params(resources.displayMetrics.widthPixels - dp(32), ViewGroup.LayoutParams.WRAP_CONTENT).apply { x = dp(16); y = dp(6) }
            windows.addView(this, at); pill = this
        }
        pillText?.text = text; pillText?.maxLines = if (working) 1 else 6
        p.findViewWithTag<View>("stop")?.visibility = if (working) View.VISIBLE else View.GONE
    }
    private fun hidePill() { pill?.let { runCatching { windows.removeView(it) } }; pill = null; pillText = null }
    private fun hideCard() { card?.let { runCatching { windows.removeView(it) } }; card = null }

    /** Drag the cloud anywhere, or tap it to talk. */
    private inner class Drag : View.OnTouchListener {
        private var dx = 0f; private var dy = 0f; private var moved = false
        override fun onTouch(v: View, e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { dx = e.rawX - bloomAt.x; dy = e.rawY - bloomAt.y; moved = false }
                MotionEvent.ACTION_MOVE -> {
                    val nx = (e.rawX - dx).toInt(); val ny = (e.rawY - dy).toInt()
                    if (moved || kotlin.math.hypot((nx - bloomAt.x).toFloat(), (ny - bloomAt.y).toFloat()) > dp(8)) {
                        moved = true; bloomAt.x = nx; bloomAt.y = ny; windows.updateViewLayout(bloom, bloomAt)
                    }
                }
                MotionEvent.ACTION_UP -> if (!moved) { v.performClick(); listen() }
            }
            return true
        }
    }
    private fun listen() {
        tts?.stop()
        startActivity(Intent(this, ListenActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    // MARK: Phone (agent thread)

    private fun <T> onUi(f: () -> T): T {
        var r: Result<T>? = null; val done = CountDownLatch(1)
        ui.post { r = runCatching(f); done.countDown() }
        if (!done.await(10, TimeUnit.SECONDS)) throw Agent.Failure("The phone stopped responding.")
        return r!!.getOrThrow()
    }

    override fun ask(question: String): Boolean {
        val done = CountDownLatch(1); val yes = AtomicBoolean(false)
        onUi {
            hideCard()
            val finish = { ok: Boolean -> yes.set(ok); pendingAsk = null; hideCard(); done.countDown() }
            pendingAsk = { finish(false) }
            if (agent == null) { finish(false); return@onUi }      // stopped in the meantime
            val v = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL; background = box(0xFFFFFAF5.toInt(), 26); setPadding(dp(20), dp(18), dp(20), dp(12)); elevation = dp(12).toFloat()
                addView(TextView(context).apply { text = question; textSize = 17f; setTextColor(INK) })
                addView(LinearLayout(context).apply {
                    gravity = Gravity.END
                    addView(Button(context, null, android.R.attr.borderlessButtonStyle).apply { text = "Don't allow"; isAllCaps = false; setTextColor(INK); setOnClickListener { finish(false) } })
                    addView(Button(context, null, android.R.attr.borderlessButtonStyle).apply { text = "Allow"; isAllCaps = false; setTextColor(0xFFC24A00.toInt()); typeface = Typeface.DEFAULT_BOLD; setOnClickListener { finish(true) } })
                })
            }
            val at = params(resources.displayMetrics.widthPixels - dp(32), ViewGroup.LayoutParams.WRAP_CONTENT).apply { gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL; y = dp(40) }
            windows.addView(v, at); card = v
            showPill("Needs your OK", true); say(question)
        }
        // No answer in two minutes counts as no.
        if (!done.await(2, TimeUnit.MINUTES)) ui.post { pendingAsk?.invoke() }
        return yes.get()
    }

    override fun look(): Phone.Screen {
        onUi { bloom.visibility = View.INVISIBLE }
        Thread.sleep(70)
        val shot = try { capture() } finally { ui.post { bloom.visibility = View.VISIBLE } }
        val m = windows.currentWindowMetrics.bounds
        scale = max(1f, max(m.width(), m.height()) / 1280f)
        val w = (m.width() / scale).roundToInt(); val h = (m.height() / scale).roundToInt()
        val jpeg = shot?.let {
            val small = Bitmap.createScaledBitmap(it, w, h, true)
            ByteArrayOutputStream().use { o -> small.compress(Bitmap.CompressFormat.JPEG, 72, o); Base64.encodeToString(o.toByteArray(), Base64.NO_WRAP) }
        }
        return Phone.Screen(jpeg, w, h, describe())
    }

    private fun capture(): Bitmap? {
        repeat(3) {
            var out: Bitmap? = null; var error = 0; val done = CountDownLatch(1)
            takeScreenshot(Display.DEFAULT_DISPLAY, { it.run() }, object : TakeScreenshotCallback {
                override fun onSuccess(s: ScreenshotResult) {
                    s.hardwareBuffer.use { b -> out = Bitmap.wrapHardwareBuffer(b, s.colorSpace)?.copy(Bitmap.Config.ARGB_8888, false) }
                    done.countDown()
                }
                override fun onFailure(code: Int) { error = code; done.countDown() }
            })
            done.await(4, TimeUnit.SECONDS)
            out?.let { return it }
            if (error != ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT) return null
            Thread.sleep(350)                       // Android allows about three a second
        }
        return null
    }

    private fun name(n: AccessibilityNodeInfo): String =
        if (n.isPassword) "(password box)" else (n.text ?: n.contentDescription ?: n.hintText ?: "").toString().replace(Regex("\\s+"), " ").trim()

    /** The labelled and tappable things on screen, one per line. */
    private fun describe(): String {
        val root = rootInActiveWindow ?: return "(nothing readable)"
        val out = StringBuilder("App: ${root.packageName}\n"); val r = Rect(); var lines = 0
        fun walk(n: AccessibilityNodeInfo, depth: Int) {
            if (lines >= 150 || depth > 60 || !n.isVisibleToUser) return
            val label = name(n).take(90)
            if (label.isNotEmpty() || n.isEditable || n.isCheckable) {
                n.getBoundsInScreen(r)
                if (!r.isEmpty) {
                    val kind = when { n.isEditable -> "text box"; n.isCheckable -> if (n.isChecked) "switch, on" else "switch, off"; n.isClickable -> "button"; else -> "text" }
                    out.append("${(r.centerX() / scale).roundToInt()},${(r.centerY() / scale).roundToInt()} $kind${if (n.isFocused) ", focused" else ""}: $label\n"); lines++
                }
            }
            for (i in 0 until n.childCount) n.getChild(i)?.let { walk(it, depth + 1) }
        }
        walk(root, 0)
        return out.toString()
    }

    /** What a tap at this point would press: the smallest clickable thing there, with the words inside it. */
    private fun labelAt(x: Int, y: Int): String {
        var best: AccessibilityNodeInfo? = null; var area = Long.MAX_VALUE; val r = Rect()
        fun walk(n: AccessibilityNodeInfo, depth: Int) {
            if (depth > 60) return
            n.getBoundsInScreen(r)
            if (n.isClickable && n.isVisibleToUser && r.contains(x, y)) { val a = r.width().toLong() * r.height(); if (a <= area) { area = a; best = n } }
            for (i in 0 until n.childCount) n.getChild(i)?.let { walk(it, depth + 1) }
        }
        rootInActiveWindow?.let { walk(it, 0) }
        val words = ArrayList<String>()
        fun gather(n: AccessibilityNodeInfo, depth: Int) {
            if (words.size > 6 || depth > 8) return
            name(n).takeIf { it.isNotEmpty() }?.let(words::add)
            for (i in 0 until n.childCount) n.getChild(i)?.let { gather(it, depth + 1) }
        }
        best?.let { gather(it, 0) }
        return words.distinct().joinToString(" ")
    }

    override fun act(name: String, a: JSONObject): String {
        // It may not press its own buttons, such as the one that turns asking off.
        if (rootInActiveWindow?.packageName == packageName && name !in setOf("key", "open_app", "open_link", "wait", "confirm"))
            return "Failed: Midair's own screen is off limits. Press home first."
        fun px(k: String) = (a.getDouble(k) * scale).toFloat()
        return when (name) {
            "tap", "long_press" -> {
                val x = px("x"); val y = px("y")
                val label = labelAt(x.toInt(), y.toInt())
                if (Prefs(this).askFirst && Rules.tapNeedsOk(label) && !ask("Press “${label.take(80)}”?")) return "The user said no."
                moveTo(x, y)
                gesture(Path().apply { moveTo(x, y) }, if (name == "tap") 60 else 700)
            }
            "swipe" -> {
                val x = px("x1"); val y = px("y1")
                moveTo(x, y)
                gesture(Path().apply { moveTo(x, y); lineTo(px("x2"), px("y2")) }, 350)
            }
            "type" -> type(a.getString("text"), a.optBoolean("replace"), a.optBoolean("enter"))
            "key" -> when (a.getString("name")) {
                "back" -> global(GLOBAL_ACTION_BACK); "home" -> global(GLOBAL_ACTION_HOME); "recents" -> global(GLOBAL_ACTION_RECENTS)
                "notifications" -> global(GLOBAL_ACTION_NOTIFICATIONS); "quick_settings" -> global(GLOBAL_ACTION_QUICK_SETTINGS)
                "enter" -> enter()
                else -> "Failed: no such key."
            }
            "open_app" -> open(a.getString("name"))
            "open_link" -> {
                val u = a.getString("url")
                if (!Rules.linkOk(u)) return "Failed: only http and https links."
                launch(Intent(Intent.ACTION_VIEW, Uri.parse(u)).addCategory(Intent.CATEGORY_BROWSABLE))
            }
            "wait" -> { Thread.sleep((a.optDouble("seconds", 1.0).coerceIn(0.1, 5.0) * 1000).toLong()); "Waited." }
            "confirm" -> if (ask(a.getString("question"))) "The user allowed it." else "The user said no."
            else -> "Failed: no such tool."
        }
    }

    private fun global(k: Int) = if (performGlobalAction(k)) { Thread.sleep(450); "Done." } else "Failed."

    /** Glides the cloud to where the tap will land. */
    private fun moveTo(x: Float, y: Float) {
        onUi {
            val fx = bloomAt.x; val fy = bloomAt.y; val tx = (x - bloom.width / 2f).toInt(); val ty = (y - bloom.height / 2f).toInt()
            ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 140
                addUpdateListener { val t = it.animatedValue as Float
                    bloomAt.x = (fx + (tx - fx) * t).toInt(); bloomAt.y = (fy + (ty - fy) * t).toInt(); runCatching { windows.updateViewLayout(bloom, bloomAt) } }
                start()
            }
        }
        Thread.sleep(150)
    }

    private fun gesture(p: Path, ms: Long): String {
        val b = windows.currentWindowMetrics.bounds; val r = RectF(); p.computeBounds(r, true)
        if (r.left < 0 || r.top < 0 || r.right > b.width() || r.bottom > b.height()) return "Failed: that point is off the screen."
        val done = CountDownLatch(1); val ok = AtomicBoolean(false)
        val pass = { on: Boolean -> pill?.let { v -> val lp = v.layoutParams as WindowManager.LayoutParams      // taps go under the bar
            val f = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
            lp.flags = if (on) lp.flags or f else lp.flags and f.inv(); lp.alpha = if (on) .75f else 1f
            runCatching { windows.updateViewLayout(v, lp) } }; Unit }
        val top = r.top < dp(60)
        if (top) { onUi { pass(true) }; Thread.sleep(50) }
        val sent = dispatchGesture(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(p, 0, ms)).build(), object : GestureResultCallback() {
            override fun onCompleted(g: GestureDescription?) { ok.set(true); done.countDown() }
            override fun onCancelled(g: GestureDescription?) { done.countDown() }
        }, ui)
        if (sent) done.await(ms + 3000, TimeUnit.MILLISECONDS)
        if (top) onUi { pass(false) }
        Thread.sleep(300)
        return if (ok.get()) "Done." else "Failed: the touch was interrupted."
    }

    private fun field() = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }

    private fun type(text: String, replace: Boolean, enter: Boolean): String {
        var f = field()
        repeat(5) { if (f == null) { Thread.sleep(200); f = field() } }
        val n = f ?: return "Failed: no text box is selected. Tap one first."
        if (n.isPassword) return "Failed: this is a password box. The user has to fill it in."
        val before = if (replace || n.isShowingHintText) "" else n.text?.toString() ?: ""
        val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, before + text) }
        if (!n.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) return "Failed: this box doesn't accept text."
        Thread.sleep(150)
        return if (enter) enter() else "Done."
    }
    private fun enter(): String {
        val n = field() ?: return "Failed: no text box is selected."
        val what = listOf(n.hintText, n.contentDescription, n.viewIdResourceName?.substringAfterLast('/')?.replace('_', ' ')).joinToString(" ") { it ?: "" }
        if (Prefs(this).askFirst && Rules.enterNeedsOk(what) && !ask("Send “${(n.text ?: "").take(200)}”?")) return "The user said no."
        return if (n.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)) { Thread.sleep(500); "Done." } else "Failed: no Enter key here. Look for a button."
    }

    private fun open(want: String): String {
        val pm = packageManager
        val apps = pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
        val i = Rules.app(want, apps.map { it.loadLabel(pm).toString() })
        if (i < 0) return "Failed: no app called “$want” is installed."
        return launch(pm.getLaunchIntentForPackage(apps[i].activityInfo.packageName) ?: return "Failed: it can't be opened.")
    }
    private fun launch(i: Intent) = try { startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); Thread.sleep(900); "Done." }
        catch (e: android.content.ActivityNotFoundException) { "Failed: nothing on this phone opens that." }

    companion object {
        /** The running service, or null while it's switched off in Settings. */
        @Volatile var live: PhoneService? = null; private set
        @Volatile var lastAnswer: String? = null; internal set
        const val ORANGE = 0xFFFF7A1A.toInt(); const val INK = 0xFF3A1A0A.toInt()
    }
}
