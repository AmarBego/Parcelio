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
    fun downloadsTheLatestPublishedAndroidAssetRatherThanTheLatestServerRelease() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(MockResponse.Builder().body(
                """[
                    {"tag_name":"v0.8.0","draft":true,"prerelease":false,"assets":[{"name":"parcelio-android-v0.8.0.apk","state":"uploaded"}]},
                    {"tag_name":"v0.7.0","draft":false,"prerelease":true,"assets":[{"name":"parcelio-android-v0.7.0.apk","state":"uploaded"}]},
                    {"tag_name":"v0.6.0","draft":false,"prerelease":false,"assets":[]},
                    {"tag_name":"v0.5.0","draft":false,"prerelease":false,"assets":[{"name":"parcelio-android-v0.5.0.apk","state":"starter"}]},
                    {"tag_name":"v0.4.0","draft":false,"prerelease":false,"assets":[{"name":"parcelio-android-v0.4.0.apk","state":"uploaded","browser_download_url":"https://other.example/not-parcelio.apk"}]},
                    {"tag_name":"v0.2.0","draft":false,"prerelease":false,"assets":[{"name":"parcelio-android-v0.2.0.apk","state":"uploaded"}]}
                ]""".trimIndent(),
            ).build())

            val releases = AndroidReleases(feed = server.url("/releases"))
            assertEquals(expectedApk, releases.latestApk())
            val request = server.takeRequest()
            assertEquals("1", request.url.queryParameter("page"))
            assertNull(request.headers["Authorization"])
            assertNull(request.headers["X-Parcelio-Device-Token"])
        }
    }

    @Test
    fun checksEarlierPagesWhenRecentReleasesHaveNoApk() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(MockResponse.Builder().body("[]")
                .addHeader("Link", """<https://other.example/anything>; rel="next"""").build())
            server.enqueue(MockResponse.Builder().body(
                """[{"tag_name":"v0.4.0","draft":false,"prerelease":false,"assets":[{"name":"parcelio-android-v0.4.0.apk","state":"uploaded"}]}]""",
            ).build())
            assertEquals(expectedApk, AndroidReleases(feed = server.url("/releases")).latestApk())
            assertEquals("/releases", server.takeRequest().url.encodedPath)
            val second = server.takeRequest().url
            assertEquals("/releases", second.encodedPath)
            assertEquals("2", second.queryParameter("page"))
        }
    }

    @Test
    fun distinguishesAMissingApkFromAnUnavailableReleaseFeed() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(MockResponse.Builder().body("[]").build())
            server.enqueue(MockResponse.Builder().code(403).build())
            val releases = AndroidReleases(feed = server.url("/releases"))
            assertNull(releases.latestApk())
            assertTrue(runCatching { releases.latestApk() }.exceptionOrNull() is IOException)
        }
    }

    private val expectedApk = "https://github.com/AmarBego/Parcelio/releases/download/v0.4.0/parcelio-android-v0.4.0.apk"
}
