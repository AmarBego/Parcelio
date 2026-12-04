package io.github.amarbego.parcelio.api

import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.auth.PendingPairing
import io.github.amarbego.parcelio.auth.challenge
import io.github.amarbego.parcelio.auth.validNonce
import io.github.amarbego.parcelio.data.Connection
import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ParcelioApiTest {
    @Test
    fun updatingTrackingMovesTheParcelBetweenLoadedSections() {
        val parcel = Shipment(id = 7, trackingNumber = "P007", visibility = "private", owned = true)
        val other = parcel.copy(id = 8, trackingNumber = "P008")
        val inbox = AppState(lists = mapOf(
            ShipmentSection.Active to listOf(other, parcel),
            ShipmentSection.Delivered to emptyList(),
        ))
        val updated = inbox.withParcel(parcel.copy(name = "Desk lamp"))
        assertEquals(listOf(other, parcel.copy(name = "Desk lamp")), updated.shipments)

        val delivered = parcel.copy(status = "delivered")
        val completed = updated.withParcel(delivered).withParcel(delivered)
        assertEquals(listOf(other), completed.shipments)
        assertEquals(listOf(delivered), completed.lists[ShipmentSection.Delivered])
        assertNull(completed.lists[ShipmentSection.Archived])

        val fromList = inbox.withSection(ShipmentSection.Delivered, listOf(delivered))
        assertEquals(completed.lists, fromList.lists)
    }

    @Test
    fun sessionsAndParcelsFromOlderServersUseAppearanceAndTrackingFallbacks() {
        val saved = json.decodeFromString<Connection>("""{"origin":"https://parcel.example/","token":"fixture"}""")
        val account = json.decodeFromString<DeviceAccount>("""{"display_name":"Alex"}""")
        val detail = json.decodeFromString<ShipmentDetail>(
            """{"parcel":{"id":1,"tracking_number":"OLD1","visibility":"private","owned":true},"events":[]}"""
        )
        assertNull(saved.accentColor)
        assertNull(account.accentColor)
        assertNull(detail.parcel.refreshPending)
        assertNull(detail.parcel.deliveryLabel)
        assertEquals("OLD1", detail.parcel.title)
    }

    @Test
    fun instanceAddressesAcceptOnlyRootUrlsAndRequireHttpsOutsideEmulator() {
        assertEquals("https://parcel.example/", InstanceUrl.parse("parcel.example", false).toString())
        assertNull(InstanceUrl.parse("https://me:secret@parcel.example", false))
        assertNull(InstanceUrl.parse("https://parcel.example/settings", false))
        assertNull(InstanceUrl.parse("https://parcel.example/?key=value", false))
        assertNull(InstanceUrl.parse("http://10.0.2.2:4000", false))
        assertEquals("http://10.0.2.2:4000/", InstanceUrl.parse("http://10.0.2.2:4000", true).toString())
        assertNull(InstanceUrl.parse("http://lan.example:4000", true))
    }

    @Test
    fun pairingKeepsTheVerifierOutOfTheBrowserAndExpires() {
        val instance = requireNotNull(InstanceUrl.parse("parcel.example", false))
        val pairing = PendingPairing.start(instance, 150)
        val url = pairing.approvalUrl(instance)
        assertEquals("/mobile/authorize", url.encodedPath)
        assertEquals(pairing.state, url.queryParameter("state"))
        assertEquals(challenge(pairing.verifier), url.queryParameter("challenge"))
        assertTrue(validNonce(pairing.state))
        assertTrue(validNonce(pairing.verifier))
        assertFalse(url.toString().contains(pairing.verifier))
        assertFalse(pairing.current(150 + 601_000))
    }

    @Test
    fun parcelRequestsKeepGatewayAndDeviceCredentialsSeparate() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(
                MockResponse.Builder().body(
                    """{"parcels":[{"id":7,"tracking_number":"TEST01234","visibility":"household","owned":false}]}"""
                ).build()
            )
            val api = ParcelioApi(HttpTransport(), server.url("/"), gateToken = "edge", deviceToken = "local")
            assertEquals(7L, api.parcels(ShipmentSection.Delivered).single().id)

            val request = server.takeRequest()
            assertEquals("/api/v1/parcels", request.url.encodedPath)
            assertEquals("delivered", request.url.queryParameter("section"))
            assertEquals("Bearer edge", request.headers["Authorization"])
            assertEquals("local", request.headers["X-Parcelio-Device-Token"])
        }
    }

    @Test
    fun redirectsNeverForwardDeviceCredentials() = runTest {
        MockWebServer().use { server ->
            MockWebServer().use { redirect ->
                server.start()
                redirect.start()
                server.enqueue(MockResponse.Builder().code(302).addHeader("Location", redirect.url("/")).build())
                val api = ParcelioApi(HttpTransport(), server.url("/"), deviceToken = "local")
                val failure = runCatching { api.session() }.exceptionOrNull() as ParcelioApiError
                assertEquals(302, failure.status)
                assertEquals(0, redirect.requestCount)
            }
        }
    }
    @Test
    fun identicalHttpsRedirectAndProxyFailureHaveSpecificDiagnostics() {
        val url = okhttp3.HttpUrl.Builder().scheme("https").host("parcelio.example").addPathSegment("api").build()
        fun redirect(location: String) = ParcelioApiError(301, null, emptyMap(),
            okhttp3.Headers.headersOf("Location", location), url).transportMessage().orEmpty()
        assertTrue(redirect("/api").contains("same HTTPS address"))
        assertFalse(redirect("/login").contains("same HTTPS address"))
        assertTrue(ParcelioApiError(503, "https_proxy_unverified", emptyMap()).transportMessage()!!.contains("proxy"))
        assertTrue(ParcelioApiError(503, null, emptyMap()).transportMessage()!!.contains("503"))
    }

}
