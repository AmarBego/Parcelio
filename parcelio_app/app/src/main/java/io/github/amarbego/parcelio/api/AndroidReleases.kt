package io.github.amarbego.parcelio.api

import java.io.IOException
import java.math.BigInteger
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request

private const val REPOSITORY = "AmarBego/Parcelio"
internal const val ANDROID_RELEASES_PAGE = "https://github.com/$REPOSITORY/releases"

internal data class AndroidApk(val versionName: String) {
    val downloadUrl: String
        get() = "$ANDROID_RELEASES_PAGE/download/v$versionName/parcelio-android-v$versionName.apk"
}

internal class AndroidReleases(
    private val transport: HttpTransport = HttpTransport(),
    private val feed: HttpUrl = "https://api.github.com/repos/$REPOSITORY/releases".toHttpUrl(),
) {
    suspend fun newerApk(installedVersion: String): AndroidApk? {
        var newestVersion = ReleaseVersion.parse(installedVersion)
            ?: throw IOException("Could not compare the installed Android version")
        var update: AndroidApk? = null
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
            for (release in releases) {
                val apk = release.uploadedApk() ?: continue
                val version = ReleaseVersion.parse(apk.versionName) ?: continue
                if (version > newestVersion) {
                    newestVersion = version
                    update = apk
                }
            }
            if (response.headers.values("Link").none { "rel=\"next\"" in it }) return update
            page++
        }
    }
}

private data class ReleaseVersion(val major: BigInteger, val minor: BigInteger, val patch: BigInteger) :
    Comparable<ReleaseVersion> {
    override fun compareTo(other: ReleaseVersion) =
        compareValuesBy(this, other, ReleaseVersion::major, ReleaseVersion::minor, ReleaseVersion::patch)

    companion object {
        private val format = Regex("""([0-9]+)\.([0-9]+)\.([0-9]+)""")

        fun parse(name: String): ReleaseVersion? {
            val (major, minor, patch) = format.matchEntire(name)?.destructured ?: return null
            return ReleaseVersion(major.toBigInteger(), minor.toBigInteger(), patch.toBigInteger())
        }
    }
}

@Serializable
private data class GitHubRelease(
    @SerialName("tag_name") val tag: String,
    val draft: Boolean,
    val prerelease: Boolean,
    val assets: List<GitHubAsset>,
) {
    fun uploadedApk(): AndroidApk? {
        if (draft || prerelease || !tag.startsWith('v')) return null
        val filename = "parcelio-android-$tag.apk"
        if (assets.none { it.name == filename && it.state == "uploaded" }) return null
        return AndroidApk(tag.drop(1))
    }
}

@Serializable
private data class GitHubAsset(val name: String, val state: String)
