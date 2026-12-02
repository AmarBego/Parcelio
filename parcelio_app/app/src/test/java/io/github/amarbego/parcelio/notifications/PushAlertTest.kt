package io.github.amarbego.parcelio.notifications

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PushAlertTest {
    @Test
    fun usesShipmentContextAndStillAcceptsLegacyPushMessages() {
        val alert = PushAlert.parse(
            """{"url":"/parcels/42","tag":"parcelio-8","body":"Delivered · Alpine Outfitters · Swiss Post","title":"Hiking boots"}""",
        )
        assertEquals("Hiking boots", alert?.displayTitle)
        assertEquals("Delivered · Alpine Outfitters · Swiss Post", alert?.body)
        assertEquals(
            PushAlert(42L, "A shipment has an update.", "parcelio-8"),
            PushAlert.parse(
                """{"url":"/parcels/42","tag":"parcelio-8","body":"A shipment has an update."}""",
            ),
        )
        assertEquals("Parcelio", alert?.copy(title = " ")?.displayTitle)
        assertEquals("Parcelio", alert?.copy(title = "a".repeat(121))?.displayTitle)
    }

    @Test
    fun rejectsLinksOutsideParcelDetailsAndInvalidIdentifiers() {
        for (url in listOf("https://other.example/parcels/42", "/parcels/42/edit", "/parcels/0", "/parcels/9999999999999999999")) {
            assertNull(PushAlert.parse("""{"url":"$url","tag":"parcelio-8","body":"A shipment has an update."}"""))
        }
        assertNull(PushAlert.parse("""{"url":"/parcels/42","tag":"foreign","body":"A shipment has an update."}"""))
    }
}
