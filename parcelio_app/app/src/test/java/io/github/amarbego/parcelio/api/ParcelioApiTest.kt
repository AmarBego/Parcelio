package io.github.amarbego.parcelio.api

import io.github.amarbego.parcelio.auth.PendingPairing
import io.github.amarbego.parcelio.auth.challenge
import io.github.amarbego.parcelio.auth.validNonce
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
}
