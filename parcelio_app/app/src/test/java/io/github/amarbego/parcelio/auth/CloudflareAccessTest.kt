package io.github.amarbego.parcelio.auth

import io.github.amarbego.parcelio.api.HttpTransport
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.json
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.Headers.Companion.headersOf
import okhttp3.OkHttpClient
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudflareAccessTest {
    @Test
    fun managedAccessRegistersAPublicClientAndUsesPkceAndRefreshTokens() = runTest {
        MockWebServer().use { server ->
            val access = setup(server)
            val origin = server.url("/")
            server.reply(
                """{"issuer":"$origin","registration_endpoint":"${server.url("/register")}",
                    "authorization_endpoint":"${server.url("/authorize")}",
                    "token_endpoint":"${server.url("/token")}"}"""
            )
            server.reply("""{"client_id":"public-client"}""", 201)
            server.reply("""{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","expires_in":900}""")
            server.reply("""{"access_token":"access-2","refresh_token":"refresh-2","token_type":"Bearer","expires_in":900}""")

            val pending = access.begin(origin)
            assertEquals("/.well-known/oauth-authorization-server", server.takeRequest().url.encodedPath)
            val registration = json.decodeFromString<JsonObject>(requireNotNull(server.takeRequest().body).utf8())
            assertEquals(ACCESS_CALLBACK, registration["redirect_uris"]?.jsonArray?.single()?.jsonPrimitive?.content)
            assertEquals("none", registration["token_endpoint_auth_method"]?.jsonPrimitive?.content)
            assertEquals("S256", pending.browserUrl().queryParameter("code_challenge_method"))
            assertEquals(challenge(pending.verifier), pending.browserUrl().queryParameter("code_challenge"))
            assertFalse(pending.browserUrl().toString().contains(pending.verifier))
            assertEquals(origin.toString().trimEnd('/'), pending.browserUrl().queryParameter("resource"))

            val grant = access.exchange(pending, "browser-code")
            val exchange = server.takeRequest()
            assertEquals("/token", exchange.url.encodedPath)
            assertTrue(requireNotNull(exchange.body).utf8().contains("code_verifier=${pending.verifier}"))
            assertEquals("access-1", grant.token)
            val refreshed = access.refresh(grant)
            assertTrue(requireNotNull(server.takeRequest().body).utf8().contains("refresh_token=refresh-1"))
            assertEquals("refresh-2", refreshed.refreshToken)
        }
    }

    @Test
    fun oauthMetadataCannotSendCredentialsToAnUnrelatedHost() = runTest {
        MockWebServer().use { server ->
            val access = setup(server)
            server.reply(
                """{"issuer":"${server.url("/")}","registration_endpoint":"${server.url("/register")}",
                    "authorization_endpoint":"https://unrelated.example/authorize",
                    "token_endpoint":"${server.url("/token")}"}"""
            )
            assertTrue(runCatching { access.begin(server.url("/")) }.exceptionOrNull() is AccessSetupException)
            assertEquals(1, server.requestCount)
        }
    }

    @Test
    fun detectsEdgeAuthenticationSeparatelyFromParcelioDeviceAuthentication() {
        val access = CloudflareAccess(HttpTransport())
        val challenge = headersOf("WWW-Authenticate", """Bearer resource_metadata="https://test.example/.well-known/oauth-protected-resource"""")
        assertTrue(access.isManagedChallenge(ParcelioApiError(401, null, emptyMap(), challenge)))
        assertFalse(access.isManagedChallenge(ParcelioApiError(401, "device_unauthorized", emptyMap(), challenge)))
    }

    private fun setup(server: MockWebServer): CloudflareAccess {
        val certificate = HeldCertificate.Builder().addSubjectAlternativeName("localhost").build()
        val host = HandshakeCertificates.Builder().heldCertificate(certificate).build()
        val client = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build()
        server.useHttps(host.sslSocketFactory())
        server.start()
        val http = OkHttpClient.Builder()
            .sslSocketFactory(client.sslSocketFactory(), client.trustManager)
            .followRedirects(false)
            .build()
        return CloudflareAccess(HttpTransport(http)) { 100L }
    }

    private fun MockWebServer.reply(body: String, status: Int = 200) {
        enqueue(MockResponse.Builder().code(status).body(body).build())
    }
}
