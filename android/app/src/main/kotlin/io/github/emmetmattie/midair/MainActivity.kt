package io.github.emmetmattie.midair

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.*

/** Setup, plus a box to type a request in. */
class MainActivity : Activity() {
    private val prefs by lazy { Prefs(this) }
    private lateinit var status: TextView
    private lateinit var access: Button
    private lateinit var keyBox: EditText
    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(12), dp(20), dp(28)) }
        col.addView(BloomView(this), LinearLayout.LayoutParams(dp(132), dp(132)).apply { gravity = Gravity.CENTER_HORIZONTAL })
        col.addView(text("Midair", 30f, true).apply { gravity = Gravity.CENTER })
        status = text("", 15f).apply { gravity = Gravity.CENTER; setPadding(0, dp(4), 0, dp(14)) }; col.addView(status)

        val ask = box("What should I do?", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_MULTI_LINE)
        col.addView(card(ask, row(
            button("Talk", false) { startActivity(Intent(this, ListenActivity::class.java)) },
            button("Do it", true) {
                val p = PhoneService.live
                when {
                    p == null -> toast("Turn Midair on in step 2 first")
                    prefs.key.isBlank() -> toast("Add your key in step 1 first")
                    ask.text.isNotBlank() -> { val t = ask.text.toString(); ask.text.clear(); moveTaskToBack(true); p.start(t) }
                }
            })))

        keyBox = box("Paste your OpenRouter key", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD)
        val model = box("Model", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS).apply { setText(prefs.model) }
        col.addView(card(text("1. Your key", 17f, true), text("Stored encrypted on this phone, and only ever sent to OpenRouter.", 14f), keyBox, model, row(
            button("Get a key", false) { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://openrouter.ai/keys"))) },
            button("Save", true) {
                if (keyBox.text.isNotBlank()) { prefs.key = keyBox.text.toString(); keyBox.text.clear() }
                prefs.model = model.text.toString(); model.setText(prefs.model); refresh(); toast("Saved")
            })))

        access = button("Open Accessibility settings", true) { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
        col.addView(card(text("2. Let it see and tap", 17f, true),
            text("Turn on Midair under Accessibility. While it's doing something you asked for, it sends pictures of your screen to OpenRouter. The rest of the time it doesn't look.\n\nGreyed out? Android does that to apps from outside the Play Store: open App info below, tap ⋮, then Allow restricted settings.", 14f),
            row(button("App info", false) { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))) }, access)))

        col.addView(card(
            switch("Ask before sending, paying or deleting", prefs.askFirst) { prefs.askFirst = it },
            switch("Say answers out loud", prefs.speak) { prefs.speak = it }))
        col.addView(text("Tap the orange cloud in any app and say what you want. Tap Stop at the top of the screen to stop it.\n\nBeta ${packageManager.getPackageInfo(packageName, 0).versionName}", 13f).apply { gravity = Gravity.CENTER; setPadding(0, dp(12), 0, 0) })

        setContentView(ScrollView(this).apply {
            isFillViewport = true; addView(col)
            setOnApplyWindowInsetsListener { v, i -> val b = i.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime() or WindowInsets.Type.displayCutout())
                v.setPadding(b.left, b.top, b.right, b.bottom); i }
        })
    }
    override fun onResume() { super.onResume(); refresh(); window.decorView.postDelayed({ refresh() }, 700) }

    private fun refresh() {
        val on = PhoneService.live != null; val key = prefs.key.isNotBlank()
        status.text = when { on && key -> "Ready"; !key -> "Two steps to set up"; else -> "One step left" }
        keyBox.hint = if (key) "Key saved. Paste a new one to replace it" else "Paste your OpenRouter key"
        access.text = if (on) "On" else "Turn on"
    }
    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_SHORT).show()
    private fun text(s: String, size: Float, bold: Boolean = false) = TextView(this).apply { text = s; textSize = size; setTextColor(PhoneService.INK); if (bold) typeface = Typeface.DEFAULT_BOLD }
    private fun box(h: String, type: Int) = EditText(this).apply { hint = h; inputType = type; textSize = 16f }
    private fun button(s: String, main: Boolean, act: () -> Unit) = Button(this).apply {
        text = s; isAllCaps = false; textSize = 15f; stateListAnimator = null; setPadding(dp(18), 0, dp(18), 0)
        setTextColor(PhoneService.INK)
        background = GradientDrawable().apply { cornerRadius = dp(24).toFloat(); setColor(if (main) 0xFFFFA04D.toInt() else 0xFFFFEBDB.toInt()) }
        setOnClickListener { act() }
    }
    private fun switch(s: String, on: Boolean, set: (Boolean) -> Unit) = Switch(this).apply { text = s; textSize = 16f; isChecked = on; setTextColor(PhoneService.INK); setPadding(0, dp(8), 0, dp(8)); setOnCheckedChangeListener { _, v -> set(v) } }
    private fun row(vararg v: View) = LinearLayout(this).apply { gravity = Gravity.END; setPadding(0, dp(10), 0, 0); v.forEach { addView(it, LinearLayout.LayoutParams(-2, dp(48)).apply { marginStart = dp(8) }) } }
    private fun card(vararg v: View) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; setPadding(dp(18), dp(16), dp(18), dp(16))
        background = GradientDrawable().apply { cornerRadius = dp(26).toFloat(); setColor(0xE6FFFFFF.toInt()); setStroke(dp(1), Color.WHITE) }
        v.forEach { addView(it, LinearLayout.LayoutParams(-1, -2)) }
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(14) }
    }
}
