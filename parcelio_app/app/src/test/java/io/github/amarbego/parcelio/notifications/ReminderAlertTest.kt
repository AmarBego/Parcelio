package io.github.amarbego.parcelio.notifications

import io.github.amarbego.parcelio.api.ReminderFeed
import io.github.amarbego.parcelio.api.ReminderMessage
import org.junit.Assert.*
import org.junit.Test

class ReminderAlertTest {
    @Test fun remindersOpenOnlyTheOverview() {
        val payload = """{"url":"/","tag":"parcelio-reminder-23","body":"A parcel for Alex needs someone to receive it."}"""
        assertEquals(0L, PushAlert.parse(payload)?.shipment)
        assertNull(PushAlert.parse(payload.replace("reminder-23", "reminder-0")))
        assertNull(PushAlert.parse(payload.replace("\"/\"", "\"https://elsewhere.example/\"")))
    }
    @Test fun reminderCursorIsMonotonicAndInitialRegistrationSkipsPastReminders() {
        val one = ReminderMessage(3, "Check whether your refund arrived.")
        assertTrue(ReminderFeed(3, emptyList()).validAfter(null))
        assertFalse(ReminderFeed(3, listOf(one)).validAfter(null))
        assertFalse(ReminderFeed(3, listOf(one)).validAfter(3))
        assertFalse(ReminderFeed(4, listOf(one, one)).validAfter(1))
        assertTrue(ReminderFeed(4, listOf(one)).validAfter(1))
    }
}
