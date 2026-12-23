package io.github.emmetmattie.midair

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Starts a task against the test's own server, and reports the answer. Only adb can call it. */
class TestReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) {
        val p = PhoneService.live
        i.getStringExtra("savekey")?.let { Prefs(c).key = it; resultData = if (Prefs(c).key == it) "key ok" else "key broken"; return }
        val task = i.getStringExtra("task")
        if (task != null && p != null) { PhoneService.lastAnswer = null; p.begin(task, "test-key", "test/model", "http://10.0.2.2:8765") }
        resultData = if (p == null) "off" else "busy=${p.busy} answer=${PhoneService.lastAnswer}"
    }
}
