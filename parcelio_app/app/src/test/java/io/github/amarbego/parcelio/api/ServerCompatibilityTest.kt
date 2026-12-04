package io.github.amarbego.parcelio.api

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.zip.GZIPOutputStream
import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.Request
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ServerCompatibilityTest {
    @Test
    fun differentlyVersionedReleasesWorkWhenTheySpeakTheSameApi() {
        assertEquals(CompatibilityStatus.Compatible, metadata.status(androidBuild = 2))
        assertTrue(metadata.supports("android_push"))
        assertFalse(metadata.supports("android_push", version = 2))
        assertFalse(metadata.supports("unknown_feature"))
    }

    @Test
    fun distinguishesAdvisoryAppUpdatesFromBreakingChangesInEitherDirection() {
        val recommended = metadata.copy(recommendedAndroidBuild = 3)
        assertEquals(CompatibilityStatus.UpdateRecommended, recommended.status(androidBuild = 2))
        assertFalse(recommended.status(androidBuild = 2).blocking)
        assertEquals(CompatibilityStatus.Compatible, recommended.status(androidBuild = 3))
        assertEquals(
            CompatibilityStatus.UpdateAndroid,
            metadata.copy(minimumAndroidBuild = 3).status(androidBuild = 2),
        )
        assertEquals(
            CompatibilityStatus.UpdateAndroid,
            metadata.copy(apiVersions = setOf(2)).status(androidBuild = 2),
        )
        assertEquals(CompatibilityStatus.UpdateServer, metadata.status(androidBuild = 5, apiVersion = 2))
        assertEquals(
            CompatibilityStatus.NoSharedApi,
            metadata.copy(apiVersions = setOf(1, 3)).status(androidBuild = 5, apiVersion = 2),
        )
    }

    @Test
    fun stableRouteUsesTheGatewayTokenButDoesNotSendTheDeviceToken() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.reply("""{"server_version":"0.2.1","api_versions":[1,2],"features":{"new_feature":5},"future_field":true}""")
            val api = ParcelioApi(HttpTransport(), server.url("/"), gateToken = "edge", deviceToken = "device")
            val info = requireNotNull(api.compatibility())
            assertEquals(CompatibilityStatus.Compatible, info.status(androidBuild = 2))
            assertTrue(info.supports("new_feature", version = 5))
            assertFalse(info.supports("android_push"))

            val request = server.takeRequest()
            assertEquals("/api/compatibility", request.url.encodedPath)
            assertEquals("Bearer edge", request.headers["Authorization"])
            assertNull(request.headers["X-Parcelio-Device-Token"])
        }
    }

    @Test
    fun olderServersWithoutDiscoveryCanStillUseTheOriginalPairingProtocol() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.reply("""{"errors":{"detail":"Not Found"}}""", 404)
            server.reply("""{"error":"device_unauthorized"}""", 401)
            val api = ParcelioApi(HttpTransport(), server.url("/"))
            assertNull(api.compatibility())
            api.checkPairingAccess()
            assertEquals("/api/compatibility", server.takeRequest().url.encodedPath)
            assertEquals("/api/v1/session", server.takeRequest().url.encodedPath)
        }
    }

    @Test
    fun malformedDiscoveryIsNotSilentlyTreatedAsAnOlderServer() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.reply("""{"server_version":"0.2.1","api_versions":[]}""")
            val api = ParcelioApi(HttpTransport(), server.url("/"))
            val error = runCatching { api.compatibility() }.exceptionOrNull() as ParcelioApiError
            assertEquals("invalid_response", error.code)
        }
    }

    @Test
    fun httpBodyLimitAppliesToTheDecodedResponseAndIncludesTheLastAllowedByte() = runTest {
        MockWebServer().use { server ->
            server.start()
            val request = Request.Builder().url(server.url("/fixture")).build()
            val limit = 2 * 1024 * 1024
            val transport = HttpTransport()
            server.reply("x".repeat(limit))
            assertEquals(limit, transport.send(request).body.length)

            val encoded = ByteArrayOutputStream()
            GZIPOutputStream(encoded).use { it.write(ByteArray(limit + 1)) }
            server.enqueue(MockResponse.Builder().addHeader("Content-Encoding", "gzip")
                .body(Buffer().write(encoded.toByteArray())).build())
            assertTrue(runCatching { transport.send(request) }.exceptionOrNull() is IOException)
        }
    }

    private fun MockWebServer.reply(body: String, status: Int = 200) {
        enqueue(MockResponse.Builder().code(status).body(body).build())
    }

    private val metadata = ServerCompatibility("0.2.1", setOf(1), mapOf("android_push" to 1))
}
