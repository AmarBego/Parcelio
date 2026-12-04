package io.github.amarbego.parcelio.auth

import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import kotlinx.serialization.Serializable
import okhttp3.HttpUrl

internal const val APP_SCHEME = "io.github.amarbego.parcelio"
private const val PAIRING_WINDOW_MS = 10 * 60 * 1000L

@Serializable
internal data class PendingPairing(
    val origin: String,
    val state: String,
    val verifier: String,
    val startedAt: Long,
    val access: AccessGrant? = null,
) {
    val comparisonCode: String get() = challenge(verifier).take(8)

    fun approvalUrl(instance: HttpUrl): HttpUrl = instance.newBuilder()
        .addPathSegments("mobile/authorize")
        .addQueryParameter("challenge", challenge(verifier))
        .addQueryParameter("state", state)
        .build()

    fun current(now: Long) = now - startedAt in 0..PAIRING_WINDOW_MS

    companion object {
        fun start(origin: HttpUrl, now: Long, access: AccessGrant? = null) =
            PendingPairing(origin.toString(), nonce(), nonce(), now, access)
    }
}

internal fun nonce(): String = base64.encodeToString(ByteArray(32).also(SecureRandom()::nextBytes))

internal fun challenge(verifier: String): String =
    base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.US_ASCII)))

internal fun validNonce(value: String?): Boolean {
    if (value == null || value.length != 43) return false
    return try {
        base64.encodeToString(Base64.getUrlDecoder().decode(value)) == value
    } catch (_: IllegalArgumentException) {
        false
    }
}

private val base64 = Base64.getUrlEncoder().withoutPadding()
