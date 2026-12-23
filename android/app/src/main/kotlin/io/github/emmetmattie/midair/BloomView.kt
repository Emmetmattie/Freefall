package io.github.emmetmattie.midair

import android.content.Context
import android.graphics.*
import android.os.SystemClock
import android.view.View
import kotlin.math.*

/** Midair's orange cloud around a pointer: the same mark as on the computer. */
class BloomView(context: Context) : View(context) {
    enum class Mood { IDLE, LISTENING, THINKING, WORKING }
    var mood = Mood.IDLE
        set(v) { field = v; invalidate() }
    /** How loud you are, 0 to 1: the cloud swells with your voice. */
    var level = 0f

    private val path = Path()
    private val arrow = Path()
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glow = Paint(Paint.ANTI_ALIAS_FLAG)
    private val rim = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; color = 0xFFFFF6EA.toInt() }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL_AND_STROKE; strokeJoin = Paint.Join.ROUND; color = 0xFF4A1505.toInt()
    }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) {
        val r = min(w, h) * 0.38f; val x = w / 2f; val y = h / 2f
        if (r <= 0) return
        fill.shader = RadialGradient(x + r * .08f, y + r * .3f, r * 1.25f,
            intArrayOf(0xFFF0400A.toInt(), 0xFFFF7A1A.toInt(), 0xFFFFC04D.toInt()), floatArrayOf(0f, .45f, 1f), Shader.TileMode.CLAMP)
        glow.shader = RadialGradient(x, y, min(w, h) / 2f, intArrayOf(0x99FF7A1A.toInt(), 0x66FF7A1A, 0x00FF7A1A),
            floatArrayOf(0f, .7f, 1f), Shader.TileMode.CLAMP)
        rim.strokeWidth = r * .16f; rim.maskFilter = BlurMaskFilter(r * .07f, BlurMaskFilter.Blur.NORMAL)
        ink.strokeWidth = r * .13f
        val s = r * .68f; val ax = x - r * .21f; val ay = y - r * .33f
        arrow.reset(); arrow.moveTo(ax, ay); arrow.lineTo(ax, ay + s * .95f); arrow.lineTo(ax + s * .25f, ay + s * .7f); arrow.lineTo(ax + s * .65f, ay + s * .66f); arrow.close()
    }

    override fun onDraw(canvas: Canvas) {
        val t = SystemClock.uptimeMillis() / 1000.0
        val spin = when (mood) { Mood.IDLE -> 0.0; Mood.LISTENING -> .5; Mood.THINKING -> 1.6; Mood.WORKING -> 2.4 }
        val r = min(width, height) * 0.38f * (1f + .15f * level.coerceIn(0f, 1f) + if (spin > 0) .025f * sin(t * 2.2).toFloat() else 0f)
        shape(width / 2f, height / 2f, r, t * spin - PI / 2, if (spin > 0) t * 1.6 else 0.0)
        canvas.drawCircle(width / 2f, height / 2f, min(width, height) / 2f, glow)
        canvas.drawPath(path, fill)
        canvas.save(); canvas.clipPath(path); canvas.drawPath(path, rim); canvas.restore()
        canvas.drawPath(arrow, ink)
        if (spin > 0 && isShown) postInvalidateOnAnimation()
    }

    private fun shape(cx: Float, cy: Float, r: Float, turn: Double, wobble: Double) {
        val d = .56; val q = .45; val step = 2 * PI / 7
        path.reset()
        for (i in 0 until 140) {
            val a = i / 140.0 * 2 * PI
            val o = a - (a / step).roundToInt() * step
            val drift = if (wobble == 0.0) 0.0 else .02 * sin(2 * a + wobble * 1.3)
            val e = r * (d * cos(o) + sqrt(max(0.0, q * q - (d * sin(o)).pow(2))) + drift)
            val x = cx + (cos(a + turn) * e).toFloat(); val y = cy + (sin(a + turn) * e).toFloat()
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        path.close()
    }
}
