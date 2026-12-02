package io.github.amarbego.parcelio.api

import java.io.IOException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request

private const val REPOSITORY = "AmarBego/Parcelio"
internal const val ANDROID_RELEASES_PAGE = "https://github.com/$REPOSITORY/releases"

internal class AndroidReleases(
    private val transport: HttpTransport = HttpTransport(),
    private val feed: HttpUrl = "https://api.github.com/repos/$REPOSITORY/releases".toHttpUrl(),
) {
    suspend fun latestApk(): String? {
        var page = 1
        while (true) {
            val url = feed.newBuilder().addQueryParameter("per_page", "100")
                .addQueryParameter("page", page.toString()).build()
            val response = transport.send(
                Request.Builder().url(url).header("Accept", "application/vnd.github+json").build(),
            )
            if (!response.successful) throw IOException("GitHub release lookup failed")
            val releases = try {
                json.decodeFromString<List<GitHubRelease>>(response.body)
            } catch (error: SerializationException) {
                throw IOException("Could not read GitHub releases", error)
            }
            releases.firstNotNullOfOrNull { it.apkUrl() }?.let { return it }
            if (response.headers.values("Link").none { "rel=\"next\"" in it }) return null
            page++
        }
    }
}

private val stableTag = Regex("""v[0-9]+\.[0-9]+\.[0-9]+""")

@Serializable
private data class GitHubRelease(
    @SerialName("tag_name") val tag: String,
    val draft: Boolean,
    val prerelease: Boolean,
    val assets: List<GitHubAsset>,
) {
    fun apkUrl(): String? {
        if (draft || prerelease || !stableTag.matches(tag)) return null
        val apk = "parcelio-android-$tag.apk"
        if (assets.none { it.name == apk && it.state == "uploaded" }) return null
        return "$ANDROID_RELEASES_PAGE/download/$tag/$apk"
    }
}

@Serializable
private data class GitHubAsset(val name: String, val state: String)
