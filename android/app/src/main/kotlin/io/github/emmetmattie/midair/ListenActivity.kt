package io.github.emmetmattie.midair

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputType
import android.view.Gravity
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/** The little sheet that hears you. Your words appear as you say them; you can type instead. */
class ListenActivity : Activity(), RecognitionListener {
    private var ears: SpeechRecognizer? = null
    private lateinit var bloom: BloomView
    private lateinit var words: TextView
    private lateinit var typed: EditText
    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (PhoneService.live == null || Prefs(this).key.isBlank()) {
            startActivity(Intent(this, MainActivity::class.java)); finish(); return
        }
        bloom = BloomView(this)
        words = TextView(this).apply { textSize = 20f; setTextColor(PhoneService.INK); gravity = Gravity.CENTER; text = "Listening…"; setPadding(0, dp(4), 0, dp(12)) }
        typed = EditText(this).apply {
            hint = "or type it"; inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES; imeOptions = EditorInfo.IME_ACTION_GO
            setOnFocusChangeListener { _, on -> if (on) quiet("Type what you want") }
            setOnEditorActionListener { v, id, e -> if (id == EditorInfo.IME_ACTION_GO || e?.keyCode == KeyEvent.KEYCODE_ENTER) { go(v.text.toString()); true } else false }
        }
        val sheet = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL; isClickable = true
            background = android.graphics.drawable.GradientDrawable().apply { setColor(0xF7FFFAF5.toInt()); cornerRadius = dp(30).toFloat() }
            setPadding(dp(22), dp(14), dp(22), dp(18))
            addView(bloom, LinearLayout.LayoutParams(dp(120), dp(120)))
            addView(words, LinearLayout.LayoutParams(-1, -2)); addView(typed, LinearLayout.LayoutParams(-1, -2))
        }
        val page = FrameLayout(this).apply {
            setOnClickListener { finish() }
            addView(sheet, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply { setMargins(dp(12), 0, dp(12), dp(12)) })
            setOnApplyWindowInsetsListener { v, i ->
                val b = i.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.ime()); v.setPadding(b.left, b.top, b.right, b.bottom); i }
        }
        setContentView(page)
        page.isFocusableInTouchMode = true; page.requestFocus()      // the keyboard stays down until you tap the box
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) listen()
        else requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 1)
    }
    override fun onRequestPermissionsResult(code: Int, p: Array<out String>, r: IntArray) {
        if (r.firstOrNull() == PackageManager.PERMISSION_GRANTED) listen() else quiet("Microphone is off, so type it")
    }
    private fun listen() {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) { quiet("This phone has no speech recognition, so type it"); return }
        bloom.mood = BloomView.Mood.LISTENING
        ears = SpeechRecognizer.createSpeechRecognizer(this).also {
            it.setRecognitionListener(this)
            it.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                .putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 1500))
        }
    }
    private fun quiet(why: String) { ears?.destroy(); ears = null; bloom.mood = BloomView.Mood.IDLE; bloom.level = 0f; words.text = why }
    private fun go(s: String) { if (s.isBlank()) return; val p = PhoneService.live; finish(); p?.start(s.trim()) }
    override fun onDestroy() { ears?.destroy(); ears = null; super.onDestroy() }
    override fun onStop() { super.onStop(); if (!isChangingConfigurations) finish() }

    private fun best(b: Bundle?) = b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
    override fun onPartialResults(b: Bundle?) { best(b).takeIf { it.isNotBlank() }?.let { words.text = it } }
    override fun onResults(b: Bundle?) { best(b).let { if (it.isBlank()) quiet("I didn't catch that. Tap outside to close, or type it") else go(it) } }
    override fun onRmsChanged(db: Float) { bloom.level = (db / 10f).coerceIn(0f, 1f) }
    override fun onError(e: Int) = quiet(if (e == SpeechRecognizer.ERROR_NO_MATCH || e == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) "I didn't hear anything. You can type it" else "Listening didn't work. You can type it")
    override fun onReadyForSpeech(b: Bundle?) {}
    override fun onBeginningOfSpeech() {}
    override fun onBufferReceived(b: ByteArray?) {}
    override fun onEndOfSpeech() { bloom.mood = BloomView.Mood.THINKING; bloom.level = 0f }
    override fun onEvent(t: Int, b: Bundle?) {}
}
