package io.github.emmetmattie.midair

import org.junit.Assert.*
import org.junit.Test

class RulesTest {
    @Test fun asksBeforeRiskyButtons() {
        for (s in listOf("Send", "Send message", "PAY $12.00", "Buy now", "Delete", "Place order", "Checkout", "Uninstall", "Allow", "Authorise")) assertTrue(s, Rules.tapNeedsOk(s))
        for (s in listOf("", "Search", "Settings", "Sender", "Display", "Display size and text", "Next", "Paypal", "Back")) assertFalse(s, Rules.tapNeedsOk(s))
    }
    @Test fun asksBeforeEnterInMessages() { assertTrue(Rules.enterNeedsOk("Text message")); assertFalse(Rules.enterNeedsOk("Search settings")) }
    @Test fun onlyWebLinks() { assertTrue(Rules.linkOk("https://example.com")); for (s in listOf("tel:911", "intent://x", "file:///x", "javascript:1")) assertFalse(s, Rules.linkOk(s)) }
    @Test fun findsApps() {
        val n = listOf("Chrome Beta", "Chrome", "Google Maps", "Settings")
        assertEquals(1, Rules.app("chrome", n)); assertEquals(2, Rules.app("maps", n)); assertEquals(3, Rules.app(" Sett", n)); assertEquals(-1, Rules.app("Signal", n)); assertEquals(-1, Rules.app("", n))
    }
}
