package io.github.amarbego.parcelio.api

import java.io.IOException
import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidReleasesTest {
    @Test
    fun offersOnlyUploadedApksFromNewerStableReleases() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(page(
                release("v0.8.0", draft = true),
                release("v0.7.0", prerelease = true),
                release("v0.7.0-rc.1"),
                release("0.7.0"),
                release("v0.6.0", asset = null),
                release("v0.5.1", asset = "parcelio-android-v0.2.0.apk"),
                release("v0.5.0", state = "starter"),
                release("v0.4.0"),
                release("v0.2.0"),
            ))

            val releases = AndroidReleases(feed = server.url("/releases"))
            val apk = releases.newerApk("0.3.0")
            assertEquals("0.4.0", apk?.versionName)
            assertEquals(
                "https://github.com/AmarBego/Parcelio/releases/download/v0.4.0/parcelio-android-v0.4.0.apk",
                apk?.downloadUrl,
            )
            val request = server.takeRequest()
            assertEquals("1", request.url.queryParameter("page"))
            assertNull(request.headers["Authorization"])
            assertNull(request.headers["X-Parcelio-Device-Token"])
        }
    }

    @Test
    fun neverOffersTheInstalledVersionOrADowngradeAfterAServerOnlyRelease() = runTest {
        MockWebServer().use { server ->
            server.start()
            val releases = AndroidReleases(feed = server.url("/releases"))
            for (installed in listOf("0.10.0", "0.10.1", "1.0.0")) {
                server.enqueue(page(
                    release("v1.1.0", asset = null),
                    release("v0.10.0"),
                    release("v0.9.99"),
                ))
                assertNull(releases.newerApk(installed))
            }
        }
    }

    @Test
    fun comparesVersionsNumericallyAcrossPagesEvenWhenABackportWasPublishedLater() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(page(release("v1.9.11"), next = true))
            server.enqueue(page(release("v1.10.2"), release("v1.10.10"), release("v1.10.9")))

            val releases = AndroidReleases(feed = server.url("/releases"))
            assertEquals("1.10.10", releases.newerApk("1.9.10")?.versionName)
            assertEquals("/releases", server.takeRequest().url.encodedPath)
            val second = server.takeRequest().url
            assertEquals("/releases", second.encodedPath)
            assertEquals("2", second.queryParameter("page"))
        }
    }

    @Test
    fun findsANewerMajorVersionBehindServerOnlyReleases() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(page(release("v2.1.0", asset = null), next = true))
            server.enqueue(page(release("v2.0.0")))
            val releases = AndroidReleases(feed = server.url("/releases"))
            assertEquals("2.0.0", releases.newerApk("1.99.99")?.versionName)
        }
    }

    @Test
    fun distinguishesNoPublishedApkFromAFailedCheck() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(page())
            server.enqueue(MockResponse.Builder().code(403).build())
            server.enqueue(MockResponse.Builder().body("invalid feed").build())
            val releases = AndroidReleases(feed = server.url("/releases"))
            assertNull(releases.newerApk("0.5.0"))
            repeat(2) {
                assertTrue(runCatching { releases.newerApk("0.5.0") }.exceptionOrNull() is IOException)
            }
            assertTrue(runCatching { releases.newerApk("custom-build") }.exceptionOrNull() is IOException)
            assertEquals(3, server.requestCount)
        }
    }

    private fun page(vararg releases: String, next: Boolean = false): MockResponse {
        val response = MockResponse.Builder().body(releases.joinToString(prefix = "[", postfix = "]"))
        if (next) response.addHeader("Link", """<https://other.example/anything>; rel="next"""")
        return response.build()
    }

    private fun release(
        tag: String,
        asset: String? = "parcelio-android-$tag.apk",
        state: String = "uploaded",
        draft: Boolean = false,
        prerelease: Boolean = false,
    ): String {
        val assets = if (asset == null) "[]" else
            """[{"name":"$asset","state":"$state","browser_download_url":"https://other.example/other.apk"}]"""
        return """{"tag_name":"$tag","draft":$draft,"prerelease":$prerelease,"assets":$assets}"""
    }
}
