package io.github.amarbego.parcelio.auth

import io.github.amarbego.parcelio.api.HttpTransport
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.json
import java.io.IOException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import okhttp3.FormBody
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

internal const val ACCESS_CALLBACK = "$APP_SCHEME:/access"
private val mediaType = "application/json".toMediaType()

internal class AccessSetupException : Exception()
internal class AccessRegistrationUnavailable(val callback: String) : Exception()
internal class AccessSignInRequired : Exception()

@Serializable
internal data class AccessClientRegistration(
    val authorizationUrl: String,
    val tokenUrl: String,
    val clientId: String,
    val resource: String,
    val issuer: String? = null,
    val requiresIssuer: Boolean = false,
) {
    val callback: String get() = accessCallback(requireNotNull(issuer), requiresIssuer)
}

private fun accessCallback(issuer: String, requiresIssuer: Boolean): String =
    if (requiresIssuer) ACCESS_CALLBACK else ACCESS_CALLBACK + "/" + challenge(issuer)

@Serializable
internal data class AccessAuthorization(
    val origin: String,
    val registration: AccessClientRegistration,
    val state: String,
    val verifier: String,
    val startedAt: Long,
) {
    fun browserUrl(): HttpUrl = requireNotNull(registration.authorizationUrl.toHttpUrlOrNull()).newBuilder()
        .addQueryParameter("response_type", "code")
        .addQueryParameter("client_id", registration.clientId)
        .addQueryParameter("redirect_uri", registration.callback)
        .addQueryParameter("resource", registration.resource)
        .addQueryParameter("state", state)
        .addQueryParameter("code_challenge", challenge(verifier))
        .addQueryParameter("code_challenge_method", "S256")
        .build()

    fun acceptsCallback(path: String, issuers: List<String>): Boolean {
        val issuer = registration.issuer ?: return false
        return path == registration.callback.substringAfter(':') &&
            (if (issuers.isEmpty()) !registration.requiresIssuer else issuers.singleOrNull() == issuer)
    }

    fun current(now: Long) = now - startedAt in 0..600_000L
}

@Serializable
internal data class AccessGrant(
    val registration: AccessClientRegistration,
    val token: String,
    val refreshToken: String? = null,
    val expiresAt: Long,
) {
    fun expiring(now: Long) = expiresAt - now <= 30_000L
}

internal class CloudflareAccess(
    private val transport: HttpTransport,
    private val now: () -> Long = System::currentTimeMillis,
) {
    fun isManagedChallenge(error: ParcelioApiError): Boolean =
        (error.code == null || error.code == "invalid_token") && metadataUrl(error) != null

    fun isBrowserOnlyChallenge(error: ParcelioApiError): Boolean {
        if (error.code != null || error.status !in listOf(302, 303, 307, 308) || metadataUrl(error) != null) return false
        val location = error.headers["Location"]?.toHttpUrlOrNull() ?: return false
        return location.isHttps && location.port == 443 &&
            location.host.endsWith(".cloudflareaccess.com") &&
            location.encodedPath.startsWith("/cdn-cgi/access/login/")
    }

    private fun metadataUrl(error: ParcelioApiError): String? =
        error.headers.values("WWW-Authenticate").firstNotNullOfOrNull { header ->
            val scheme = header.substringBefore(' ')
            val isChallenge = when (error.status) {
                401 -> scheme.equals("Bearer", true) || scheme.equals("Cloudflare-Access", true)
                302, 303, 307, 308 -> scheme.equals("Cloudflare-Access", true)
                else -> false
            }
            if (isChallenge) resourceMetadata.find(header)?.groupValues?.get(1) else null
        }

    suspend fun begin(
        origin: HttpUrl,
        existing: AccessClientRegistration? = null,
        challenge: ParcelioApiError? = null,
    ): AccessAuthorization {
        if (!origin.isHttps) throw AccessSetupException()
        val registration = existing?.takeIf { it.issuer != null && challenge == null } ?: register(origin, challenge)
        return AccessAuthorization(origin.toString(), registration, nonce(), nonce(), now())
    }

    suspend fun exchange(pending: AccessAuthorization, code: String, path: String, issuers: List<String>): AccessGrant {
        val registration = pending.registration
        if (!pending.acceptsCallback(path, issuers)) throw AccessSignInRequired()
        return token(pending.registration, FormBody.Builder()
            .add("grant_type", "authorization_code")
            .add("code", code)
            .add("redirect_uri", registration.callback)
            .add("code_verifier", pending.verifier))
    }

    suspend fun refresh(grant: AccessGrant): AccessGrant =
        token(grant.registration, FormBody.Builder()
            .add("grant_type", "refresh_token")
            .add("refresh_token", grant.refreshToken ?: throw AccessSignInRequired()), grant.refreshToken)

    private suspend fun register(origin: HttpUrl, challenge: ParcelioApiError?): AccessClientRegistration {
        val protectedResource = challenge?.let { error ->
            val location = metadataUrl(error) ?: throw AccessSetupException()
            val endpoint = approvedEndpoint(location, origin)
            if (!sameOrigin(endpoint, origin) || !endpoint.encodedPath.startsWith("/.well-known/")) {
                throw AccessSetupException()
            }
            fetch<ResourceMetadata>(endpoint)
        }
        val resource = protectedResource?.let {
            val url = approvedEndpoint(it.resource, origin)
            if (!sameOrigin(url, origin) || it.resource != challenge?.requestUrl?.toString()) throw AccessSetupException()
            it.resource
        } ?: origin.toString().trimEnd('/')
        val advertisedIssuer = protectedResource?.let {
            val url = approvedEndpoint(it.authorizationServers.singleOrNull(), origin)
            if (url.encodedPath != "/" || url.query != null) throw AccessSetupException()
            url
        }
        val discovery = (advertisedIssuer ?: origin).newBuilder()
            .addPathSegments(".well-known/oauth-authorization-server").build()
        val config = fetch<Metadata>(discovery)
        val issuer = approvedEndpoint(config.issuer, origin)
        if (protectedResource != null && protectedResource.authorizationServers.single() != config.issuer) {
            throw AccessSetupException()
        }
        val callback = accessCallback(config.issuer, config.requiresIssuer)
        val authorization = approvedEndpoint(config.authorizationEndpoint, origin, issuer)
        val token = approvedEndpoint(config.tokenEndpoint, origin, issuer)
        val registration = approvedEndpoint(
            config.registrationEndpoint ?: throw AccessRegistrationUnavailable(callback), origin, issuer,
        )
        val clientMetadata = PublicClient(
            "Parcelio for Android", listOf(callback), "none", listOf("code"),
            listOf("authorization_code", "refresh_token"),
        )
        val request = Request.Builder().url(registration).header("Accept", "application/json")
            .post(json.encodeToString(clientMetadata).toRequestBody(mediaType)).build()
        val response = transport.send(request)
        if (response.status in listOf(400, 401, 403, 404, 405)) throw AccessRegistrationUnavailable(callback)
        if (!response.successful) throw AccessSetupException()
        val client = parse<ClientRegistration>(response.body)
        if (client.clientId.isBlank()) throw AccessSetupException()
        return AccessClientRegistration(
            authorization.toString(), token.toString(), client.clientId, resource, config.issuer, config.requiresIssuer,
        )
    }

    private suspend inline fun <reified T> fetch(endpoint: HttpUrl): T {
        val response = transport.send(Request.Builder().url(endpoint).header("Accept", "application/json").build())
        if (!response.successful) throw AccessSetupException()
        return parse(response.body)
    }

    private suspend fun token(
        registration: AccessClientRegistration,
        form: FormBody.Builder,
        previousRefresh: String? = null,
    ): AccessGrant {
        if (registration.issuer == null) throw AccessSignInRequired()
        val request = Request.Builder().url(registration.tokenUrl).header("Accept", "application/json")
            .post(form.add("client_id", registration.clientId).add("resource", registration.resource).build())
            .build()
        val response = transport.send(request)
        if (!response.successful) {
            if (response.status == 429 || response.status >= 500) throw IOException("Access token endpoint unavailable")
            if (response.status in 400..499) throw AccessSignInRequired()
            throw AccessSetupException()
        }
        val reply = parse<GrantReply>(response.body)
        if (!reply.type.equals("Bearer", ignoreCase = true) || reply.token.isBlank() ||
            reply.lifetimeSeconds !in 1..86_400
        ) throw AccessSetupException()
        return AccessGrant(registration, reply.token, reply.refreshToken ?: previousRefresh,
            now() + reply.lifetimeSeconds * 1_000)
    }

    private fun approvedEndpoint(raw: String?, origin: HttpUrl, issuer: HttpUrl? = null): HttpUrl {
        val endpoint = raw?.toHttpUrlOrNull() ?: throw AccessSetupException()
        val publisher = endpoint.host.endsWith(".cloudflareaccess.com") && endpoint.port == 443
        val local = sameOrigin(endpoint, origin)
        if (!endpoint.isHttps || endpoint.username.isNotEmpty() || endpoint.password.isNotEmpty() ||
            endpoint.fragment != null || !(local || (publisher && (issuer == null || endpoint.host == issuer.host)))
        ) throw AccessSetupException()
        return endpoint
    }

    private fun sameOrigin(left: HttpUrl, right: HttpUrl) =
        left.host == right.host && left.port == right.port && left.scheme == right.scheme

    private inline fun <reified T> parse(body: String): T {
        try {
            return json.decodeFromString(body)
        } catch (_: SerializationException) {
            throw AccessSetupException()
        }
    }
}

private val resourceMetadata = Regex("""(?:^|[\s,])resource_metadata\s*=\s*"([^"]+)"""", RegexOption.IGNORE_CASE)

@Serializable
private data class ResourceMetadata(
    val resource: String,
    @SerialName("authorization_servers") val authorizationServers: List<String>,
)

@Serializable
private data class Metadata(
    val issuer: String,
    @SerialName("authorization_response_iss_parameter_supported") val requiresIssuer: Boolean = false,
    @SerialName("authorization_endpoint") val authorizationEndpoint: String,
    @SerialName("token_endpoint") val tokenEndpoint: String,
    @SerialName("registration_endpoint") val registrationEndpoint: String? = null,
)

@Serializable
private data class PublicClient(
    @SerialName("client_name") val name: String,
    @SerialName("redirect_uris") val redirects: List<String>,
    @SerialName("token_endpoint_auth_method") val auth: String,
    @SerialName("response_types") val responses: List<String>,
    @SerialName("grant_types") val grants: List<String>,
)

@Serializable private data class ClientRegistration(@SerialName("client_id") val clientId: String)

@Serializable
private data class GrantReply(
    @SerialName("access_token") val token: String,
    @SerialName("token_type") val type: String,
    @SerialName("expires_in") val lifetimeSeconds: Long,
    @SerialName("refresh_token") val refreshToken: String? = null,
)
