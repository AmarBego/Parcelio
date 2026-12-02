package io.github.amarbego.parcelio.notifications

import io.github.amarbego.parcelio.api.json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BackgroundAlertPreferenceTest {
    @Test
    fun openingTheAppDoesNotMaskAnAutomaticCheckFailure() {
        val saved = json.decodeFromString<BackgroundAlertPreference>(
            """{"instance":"example","connectionKey":"key","cursor":10,"lastCheckedAt":5}""",
        )
        assertNull(saved.lastScheduledAt)
        val automatic = saved.record(scheduled = true, result = AlertCheck.Unreachable, now = 10)
        val foreground = automatic.record(scheduled = false, result = AlertCheck.Ready, now = 12)
        assertEquals(10L, foreground.lastScheduledAt)
        assertEquals(AlertCheck.Unreachable, foreground.scheduledCheck)
        assertEquals(AlertCheck.Ready, foreground.check)
        assertEquals(10L, foreground.cursor)
    }
}
