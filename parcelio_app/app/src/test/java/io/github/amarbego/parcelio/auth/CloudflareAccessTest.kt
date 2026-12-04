package io.github.amarbego.parcelio.auth

import io.github.amarbego.parcelio.api.COMPATIBILITY_PATH
import io.github.amarbego.parcelio.api.HttpTransport
import io.github.amarbego.parcelio.api.ParcelioApi
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.json
import java.io.IOException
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
                """{"issuer":"$origin","authorization_response_iss_parameter_supported":true,"registration_endpoint":"${server.url("/register")}",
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

            assertTrue(runCatching { access.exchange(pending, "code", "/access", listOf("https://different.example")) }.exceptionOrNull() is AccessSignInRequired)
            assertTrue(runCatching { access.exchange(pending, "code", "/access", emptyList()) }.exceptionOrNull() is AccessSignInRequired)
            assertTrue(runCatching { access.exchange(pending, "code", "/access", listOf(origin.toString(), origin.toString())) }.exceptionOrNull() is AccessSignInRequired)
            val grant = access.exchange(pending, "browser-code", "/access", listOf(origin.toString()))
            val exchange = server.takeRequest()
            assertEquals("/token", exchange.url.encodedPath)
            assertTrue(requireNotNull(exchange.body).utf8().contains("code_verifier=${pending.verifier}"))
            assertEquals("access-1", grant.token)

            // A temporary token-endpoint outage should be retried, not require browser sign-in.
            for (status in listOf(429, 503)) {
                server.enqueue(MockResponse.Builder().code(status).build())
            }
            server.reply("""{"error":"invalid_grant"}""", 400)

            val refreshed = access.refresh(grant)
            assertTrue(requireNotNull(server.takeRequest().body).utf8().contains("refresh_token=refresh-1"))
            assertEquals("refresh-2", refreshed.refreshToken)
            repeat(2) {
                assertTrue(runCatching { access.refresh(refreshed) }.exceptionOrNull() is IOException)
            }
            assertTrue(runCatching { access.refresh(refreshed) }.exceptionOrNull() is AccessSignInRequired)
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
        assertFalse(access.isManagedChallenge(ParcelioApiError(401, "invalid_token", emptyMap())))
        assertFalse(access.isManagedChallenge(ParcelioApiError(401, "device_unauthorized", emptyMap(), challenge)))
        assertFalse(access.isManagedChallenge(ParcelioApiError(302, null, emptyMap(), challenge)))
        assertFalse(access.isManagedChallenge(ParcelioApiError(302, null, emptyMap())))
        val login = headersOf("Location", "https://team.cloudflareaccess.com/cdn-cgi/access/login/parcelio.example")
        val browserOnly = ParcelioApiError(302, null, emptyMap(), login)
        assertTrue(access.isBrowserOnlyChallenge(browserOnly))
        assertFalse(access.isManagedChallenge(browserOnly))
        assertFalse(access.isBrowserOnlyChallenge(
            ParcelioApiError(302, null, emptyMap(), headersOf("Location", "https://not-cloudflare.example/login")),
        ))
    }

    @Test
    fun managedDiscoveryAcceptsCloudflareJsonInvalidTokenChallenge() = runTest {
        for (path in listOf("/api/v1/session", COMPATIBILITY_PATH)) checkManagedDiscovery(path)
    }

    private suspend fun checkManagedDiscovery(path: String) {
        MockWebServer().use { server ->
            val transport = transport(server)
            val access = CloudflareAccess(transport)
            val origin = server.url("/")
            val resource = server.url(path)
            val metadata = server.url("/.well-known/cloudflare-access-protected-resource$path")
            server.enqueue(MockResponse.Builder().code(401)
                .addHeader("Content-Type", "application/json")
                .addHeader("WWW-Authenticate", """Bearer error="invalid_token", resource_metadata="$metadata"""")
                .body("""{"error":"invalid_token","error_description":"Unauthorized","resource_metadata":"$metadata"}""")
                .build())
            server.reply("""{"resource":"$resource","authorization_servers":["$origin"]}""")
            server.reply(
                """{"issuer":"$origin","registration_endpoint":"${server.url("/register")}",
                    "authorization_endpoint":"${server.url("/authorize")}",
                    "token_endpoint":"${server.url("/token")}"}"""
            )
            server.reply("""{"client_id":"public-client"}""", 201)

            val api = ParcelioApi(transport, origin)
            val error = runCatching {
                if (path == COMPATIBILITY_PATH) api.compatibility() else api.session()
            }.exceptionOrNull()
            check(error is ParcelioApiError)
            assertEquals("invalid_token", error.code)
            assertTrue(access.isManagedChallenge(error))
            val pending = access.begin(origin, challenge = error)
            assertEquals("/authorize", pending.browserUrl().encodedPath)
            assertEquals(resource.toString(), pending.browserUrl().queryParameter("resource"))
            assertEquals(4, server.requestCount)
        }
    }

    @Test
    fun followsDiscoveryFromCloudflareRedirectWithoutFollowingBrowserLocation() = runTest {
        MockWebServer().use { server ->
            val access = setup(server)
            val origin = server.url("/")
            val resource = server.url("/api/v1/session")
            val probe = redirectChallenge(server.url("/.well-known/cloudflare-access-protected-resource/api/v1/session").toString(), resource)
            server.reply("""{"resource":"$resource","authorization_servers":["$origin"]}""")
            server.reply(
                """{"issuer":"$origin","registration_endpoint":"${server.url("/register")}",
                    "authorization_endpoint":"${server.url("/authorize")}",
                    "token_endpoint":"${server.url("/token")}"}"""
            )
            server.reply("""{"client_id":"public-client"}""")

            assertTrue(access.isManagedChallenge(probe))
            val pending = access.begin(origin, challenge = probe)
            assertEquals(resource.toString(), pending.browserUrl().queryParameter("resource"))
            assertEquals(ACCESS_CALLBACK + "/" + challenge(origin.toString()), pending.registration.callback)
            assertTrue(runCatching { access.exchange(pending, "code", "/access", emptyList()) }.exceptionOrNull() is AccessSignInRequired)
            assertEquals("/.well-known/cloudflare-access-protected-resource/api/v1/session", server.takeRequest().url.encodedPath)
            assertEquals("/.well-known/oauth-authorization-server", server.takeRequest().url.encodedPath)
            assertEquals("/register", server.takeRequest().url.encodedPath)
        }
    }

    @Test
    fun distinguishesMissingRegistrationFromMissingManagedOAuth() = runTest {
        MockWebServer().use { server ->
            val access = setup(server)
            val origin = server.url("/")
            server.reply("""{"resource":"$origin","authorization_servers":["$origin"]}""")
            server.reply(
                """{"issuer":"$origin","authorization_endpoint":"${server.url("/authorize")}",
                    "token_endpoint":"${server.url("/token")}"}"""
            )

            val error = runCatching {
                access.begin(origin, challenge = redirectChallenge(server.url("/.well-known/resource").toString(), origin))
            }.exceptionOrNull()
            assertTrue(error is AccessRegistrationUnavailable)
            assertEquals(2, server.requestCount)
        }
    }

    @Test
    fun refusesOffOriginResourceMetadata() = runTest {
        MockWebServer().use { server ->
            val access = setup(server)
            val error = runCatching {
                access.begin(server.url("/"), challenge = redirectChallenge("https://unrelated.example/.well-known/resource"))
            }.exceptionOrNull()
            assertTrue(error is AccessSetupException)
            assertEquals(0, server.requestCount)
        }
    }

    @Test
    fun resourceMetadataMustDescribeTheExactChallengedUrl() = runTest {
        MockWebServer().use { server ->
            val access = setup(server)
            val origin = server.url("/")
            val challenge = redirectChallenge(server.url("/.well-known/resource").toString(), server.url("/api/compatibility"))
            server.reply("""{"resource":"$origin","authorization_servers":["$origin"]}""")
            assertTrue(runCatching { access.begin(origin, challenge = challenge) }.exceptionOrNull() is AccessSetupException)
            assertEquals(1, server.requestCount)
        }
    }

    private fun redirectChallenge(metadata: String, requested: okhttp3.HttpUrl? = null) = ParcelioApiError(
        302, null, emptyMap(),
        headersOf(
            "WWW-Authenticate", """Cloudflare-Access resource_metadata="$metadata"""",
            "Location", "https://github.com/login/oauth/authorize",
        ), requested,
    )

    private fun setup(server: MockWebServer) = CloudflareAccess(transport(server)) { 100L }

    private fun transport(server: MockWebServer): HttpTransport {
        val certificate = HeldCertificate.Builder().addSubjectAlternativeName("localhost").build()
        val host = HandshakeCertificates.Builder().heldCertificate(certificate).build()
        val client = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build()
        server.useHttps(host.sslSocketFactory())
        server.start()
        val http = OkHttpClient.Builder()
            .sslSocketFactory(client.sslSocketFactory(), client.trustManager)
            .followRedirects(false)
            .build()
        return HttpTransport(http)
    }

    private fun MockWebServer.reply(body: String, status: Int = 200) {
        enqueue(MockResponse.Builder().code(status).body(body).build())
    }
}
