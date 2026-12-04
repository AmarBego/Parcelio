package io.github.amarbego.parcelio.ui.shipments

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SharedTrackingTest {
    @Test fun prefillFromLinksAndSelectedText() {
        assertEquals(listOf("1Z1234567890"), SharedTracking.candidates("https://carrier.example/track?tracknum=1Z1234567890&utm=123456789"))
        assertEquals(listOf("AB123456789CH"), SharedTracking.candidates("https://carrier.example/parcel/AB123456789CH"))
        assertEquals(listOf("AB123456789CH"), SharedTracking.candidates("Order 876543210. Tracking number: AB123456789CH"))
        assertEquals(listOf("9400 0000 1234"), SharedTracking.candidates("9400 0000 1234"))
        assertEquals(listOf("9400 0000 1234"), SharedTracking.candidates("Tracking number: 9400 0000 1234."))
    }

    @Test fun suggestsDistinctCandidatesAndLeavesUnrecognizedMessagesEditable() {
        assertEquals(listOf("AB123456789CH", "CD123456789CH"),
            SharedTracking.candidates("https://carrier.example/?nums=ab123456789ch,CD123456789CH,AB123456789CH"))
        assertTrue(SharedTracking.candidates("My parcel is almost here!").isEmpty())
        assertTrue(SharedTracking.candidates("https://carrier.example/track?session=123456789").isEmpty())
    }
}
