package io.github.emmetmattie.midair

/** What Midair stops and asks you about, whatever the model says. */
object Rules {
    private val risky = Regex(
        "\\b(send|pay|buy|purchase|order|check ?out|subscribe|transfer|withdraw|donate|bid|book now|delete|remove|erase|reset|uninstall|discard|" +
            "post|publish|tweet|share|call|dial|allow|grant|permit|install|authori[sz]e|accept|agree|confirm|sign out|log out|block|unfriend|leave)\\b",
        RegexOption.IGNORE_CASE)
    private val messageBox = Regex("\\b(message|reply|comment|chat|post|email|text)\\b", RegexOption.IGNORE_CASE)

    fun tapNeedsOk(label: String) = label.length <= 80 && risky.containsMatchIn(label)
    /** Enter in a message box usually sends it. */
    fun enterNeedsOk(field: String) = messageBox.containsMatchIn(field)
    /** Only ordinary web links: never tel:, intent:, file: and the like. */
    fun linkOk(url: String) = url.startsWith("https://") || url.startsWith("http://")
    fun app(want: String, names: List<String>): Int {
        val w = want.trim().lowercase()
        if (w.isEmpty()) return -1
        val n = names.map { it.trim().lowercase() }
        n.indexOf(w).let { if (it >= 0) return it }
        n.indexOfFirst { it.startsWith(w) }.let { if (it >= 0) return it }
        return n.indexOfFirst { it.contains(w) }
    }
}
