package io.github.amarbego.parcelio.api

import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AlertFeedTest {
    @Test
    fun baselineHasNoAlertsAndRequestsAfterItAreScopedToTheDevice() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.reply("""{"cursor":24,"alerts":[]}""")
            server.reply("""{"cursor":28,"alerts":[{"id":28,"parcel_id":4,"body":"Delivered"}]}""")
            server.reply("""{"cursor":29,"alerts":[{"id":29,"parcel_id":5,"title":"Hiking boots","body":"Delivered · Alpine Outfitters · Swiss Post"}]}""")

            val api = ParcelioApi(HttpTransport(), server.url("/"), gateToken = "edge", deviceToken = "local")
            val baseline = api.alertFeed()
            assertEquals(24L, baseline.cursor)
            assertTrue(baseline.alerts.isEmpty())
            val page = api.alertFeed(baseline.cursor)
            assertEquals(listOf(ShipmentAlert(28, 4, "Delivered")), page.alerts)

            assertNull(server.takeRequest().url.query)
            val request = server.takeRequest()
            assertEquals("/api/v1/notifications", request.url.encodedPath)
            assertEquals("24", request.url.queryParameter("after"))
            assertEquals("local", request.headers["X-Parcelio-Device-Token"])
            assertEquals("Bearer edge", request.headers["Authorization"])

            val richPage = api.alertFeed(page.cursor)
            assertEquals(listOf(ShipmentAlert(29, 5, "Delivered · Alpine Outfitters · Swiss Post", "Hiking boots")), richPage.alerts)
        }
    }

    @Test
    fun cursorCannotRewindOrReplayAlertsAndOnlyOneUpdatePerParcelIsAccepted() {
        val alert = ShipmentAlert(10, 8, "Delivered")
        assertTrue(AlertFeed(12, listOf(alert)).validAfter(9))
        assertFalse(AlertFeed(12, listOf(alert)).validAfter(null))
        assertFalse(AlertFeed(12, listOf(alert)).validAfter(10))
        assertFalse(AlertFeed(9, emptyList()).validAfter(10))
        assertFalse(AlertFeed(12, listOf(alert, alert.copy(id = 11))).validAfter(9))
        assertFalse(AlertFeed(9, listOf(alert)).validAfter(0))
    }

    @Test
    fun malformedFeedDoesNotLookLikeAValidCheck() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.reply("""{"cursor":8,"alerts":[]}""")
            val api = ParcelioApi(HttpTransport(), server.url("/"), deviceToken = "local")
            val error = runCatching { api.alertFeed(9) }.exceptionOrNull() as ParcelioApiError
            assertEquals("invalid_response", error.code)
        }
    }

    private fun MockWebServer.reply(body: String) {
        enqueue(MockResponse.Builder().body(body).build())
    }
}
