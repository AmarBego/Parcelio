package io.github.amarbego.parcelio.api

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody

internal val json = Json { ignoreUnknownKeys = true }
private val jsonType = "application/json".toMediaType()

internal object InstanceUrl {
    fun parse(raw: String, allowEmulatorHttp: Boolean): HttpUrl? {
        val address = raw.trim().let { if ("://" in it) it else "https://$it" }
        val url = address.toHttpUrlOrNull() ?: return null
        if (!url.isHttps && !(allowEmulatorHttp && url.host in setOf("10.0.2.2", "localhost"))) return null
        if (url.username.isNotEmpty() || url.password.isNotEmpty() || url.encodedPath != "/" ||
            url.query != null || url.fragment != null
        ) return null
        return url
    }
}

internal class ParcelioApi(
    private val transport: HttpTransport,
    private val origin: HttpUrl,
    private val gateToken: String? = null,
    private val deviceToken: String? = null,
) {
    suspend fun compatibility(): ServerCompatibility? {
        val url = origin.newBuilder().encodedPath(COMPATIBILITY_PATH).build()
        return try {
            decode<ServerCompatibility>(send("GET", url, null, includeDeviceToken = false)).also {
                if (!it.valid()) throw ParcelioApiError(0, "invalid_response", emptyMap())
            }
        } catch (error: ParcelioApiError) {
            if (error.status == 404) null else throw error
        }
    }

    suspend fun checkPairingAccess() {
        try {
            session()
        } catch (error: ParcelioApiError) {
            if (error.status == 401 && error.code == "device_unauthorized") return
            throw error
        }
        throw ParcelioApiError(0, "invalid_response", emptyMap())
    }

    suspend fun exchange(code: String, verifier: String): String =
        decode<TokenReply>(request("POST", "session/exchange", Exchange(code, verifier).body())).token

    suspend fun session(): DeviceAccount = decode(request("GET", "session"))

    suspend fun disconnect() {
        request("DELETE", "session")
    }

    suspend fun registerPush(subscription: PushSubscription) {
        request("PUT", "notifications/subscription", subscription.body())
    }

    suspend fun removePush() {
        request("DELETE", "notifications/subscription")
    }

    suspend fun startDeliveryAlerts() {
        request("POST", "notifications/start", "{}".toRequestBody(jsonType))
    }

    suspend fun alertFeed(after: Long? = null): AlertFeed =
        decode<AlertFeed>(request("GET", "notifications", query = after?.let { "after" to it.toString() })).also {
            if (!it.validAfter(after)) throw ParcelioApiError(0, "invalid_response", emptyMap())
        }

    suspend fun parcels(section: ShipmentSection): List<Shipment> =
        decode<ShipmentList>(request("GET", "parcels", query = "section" to section.wireValue)).parcels

    suspend fun lookup(numbers: List<String>): List<Shipment> =
        decode<ShipmentList>(request("POST", "parcels/lookup", mapOf("numbers" to numbers).body())).parcels

    suspend fun parcel(id: Long): ShipmentDetail = decode(request("GET", "parcels/$id"))

    suspend fun create(parcel: NewShipment): Shipment =
        decode<CreatedShipment>(request("POST", "parcels", CreateShipment(parcel).body())).parcel

    suspend fun followUps(): FollowUpList = decode(request("GET", "follow-ups"))
    suspend fun work(operation: String, values: Map<String, String>): WorkResult =
        decode(request("POST", "follow-ups/$operation", mapOf("work" to values).body()))
    suspend fun reminders(after: Long?): ReminderFeed =
        decode<ReminderFeed>(request("GET", "reminders", query = after?.let { "after" to it.toString() })).also {
            if (!it.validAfter(after)) throw ParcelioApiError(0, "invalid_response", emptyMap())
        }

    suspend fun returnChoices(): List<WorkChoice> = decode<ReturnChoices>(request("GET", "returns")).returns
    suspend fun receipt(id: Long): io.github.amarbego.parcelio.data.ReceiptPhoto =
        decode(request("GET", "parcels/$id/receipt"))
    suspend fun saveReceipt(id: Long, image: String, date: String) {
        request("PUT", "parcels/$id/receipt", mapOf("image" to image, "date" to date).body())
    }

    suspend fun setMissing(id: Long, missing: Boolean) {
        request("PUT", "parcels/$id/missing", mapOf("missing" to missing).body())
    }

    suspend fun setPickupClaim(id: Long, claim: Boolean) {
        if (claim) request("PUT", "parcels/$id/pickup-claim", "{}".toRequestBody(jsonType))
        else request("DELETE", "parcels/$id/pickup-claim")
    }

    suspend fun refresh(id: Long) {
        request("POST", "parcels/$id/refresh", "{}".toRequestBody(jsonType))
    }

    private suspend fun request(
        method: String,
        path: String,
        body: RequestBody? = null,
        query: Pair<String, String>? = null,
    ): String {
        val url = origin.newBuilder().addPathSegments("api/v$MOBILE_API_VERSION/$path").apply {
            query?.let { addQueryParameter(it.first, it.second) }
        }.build()
        return send(method, url, body, includeDeviceToken = true)
    }

    private suspend fun send(method: String, url: HttpUrl, body: RequestBody?, includeDeviceToken: Boolean): String {
        val request = Request.Builder().url(url).method(method, body)
            .header("Accept", "application/json")
            .apply {
                if (includeDeviceToken) deviceToken?.let { header("X-Parcelio-Device-Token", it) }
                gateToken?.let { header("Authorization", "Bearer $it") }
            }
            .build()
        val result = transport.send(request)
        if (!result.successful) {
            val error = runCatching { json.decodeFromString<ApiError>(result.body) }.getOrNull()
            val code = if (result.status == 503 &&
                result.body.trim() == "Parcelio could not verify its HTTPS proxy. The server owner can check Parcelio's logs."
            ) "https_proxy_unverified" else error?.error
            throw ParcelioApiError(result.status, code, error?.fields.orEmpty(), result.headers, url)
        }
        return result.body
    }

    private inline fun <reified T> decode(body: String): T {
        try {
            return json.decodeFromString(body)
        } catch (e: SerializationException) {
            throw ParcelioApiError(0, "invalid_response", emptyMap())
        }
    }
}

private inline fun <reified T> T.body() = json.encodeToString(this).toRequestBody(jsonType)

internal enum class ShipmentSection(val wireValue: String, val label: String) {
    Active("active", "Overview"), Delivered("delivered", "Delivered"), Archived("archived", "Archive"),
}

@Serializable
internal data class DeviceAccount(
    @SerialName("display_name") val displayName: String? = null,
    @SerialName("accent_color") val accentColor: String? = null,
    @SerialName("push_public_key") val pushPublicKey: String? = null,
    @SerialName("push_registered") val pushRegistered: Boolean = false,
)

@Serializable
internal data class PushSubscription(val endpoint: String, val keys: PushKeys)

@Serializable
internal data class PushKeys(val p256dh: String, val auth: String)

@Serializable
internal data class Shipment(
    val id: Long,
    @SerialName("tracking_number") val trackingNumber: String,
    val name: String? = null,
    @SerialName("carrier_name") val carrierName: String? = null,
    val status: String? = null,
    @SerialName("status_text") val statusText: String? = null,
    val stage: String? = null,
    val visibility: String,
    val owned: Boolean,
    @SerialName("archived_at") val archivedAt: String? = null,
    @SerialName("last_synced_at") val lastSyncedAt: String? = null,
    @SerialName("order_progress") val orderProgress: String? = null,
    val merchant: String? = null,
    @SerialName("missing_since") val missingSince: String? = null,
    @SerialName("delivery_label") val deliveryLabel: String? = null,
    @SerialName("delivery_detail") val deliveryDetail: String? = null,
    @SerialName("delivery_date") val deliveryDate: String? = null,
    @SerialName("delivery_window") val deliveryWindow: String? = null,
    @SerialName("delivery_notice") val deliveryNotice: DeliveryNotice? = null,
    @SerialName("overview_group") val overviewGroup: String? = null,
    @SerialName("overview_alerts") val overviewAlerts: List<String> = emptyList(),
    @SerialName("refresh_pending") val refreshPending: Boolean? = null,
    @SerialName("refresh_due_at") val refreshDueAt: String? = null,
) {
    val title get() = name ?: merchant ?: trackingNumber
}

@Serializable
internal data class DeliveryNotice(
    val label: String,
    val source: String,
    @SerialName("valid_until") val validUntil: String? = null,
)

@Serializable
internal data class ShipmentDetail(val parcel: Shipment, val events: List<TrackingEvent>, val pickup: Pickup? = null, @SerialName("carrier_url") val carrierUrl: String? = null, val legs: List<CarrierLeg> = emptyList(),
    @SerialName("follow_ups") val followUps: List<FollowUp> = emptyList(),
    @SerialName("return_of_id") val returnOfId: Long? = null, @SerialName("handed_over_on") val handedOverOn: String? = null,
    val returns: List<WorkChoice> = emptyList(), @SerialName("has_receipt") val hasReceipt: Boolean = false)

@Serializable internal data class CarrierLeg(val number: String, val carrier: String, val url: String? = null)

@Serializable
internal data class Pickup(
    val point: String? = null,
    val deadline: String? = null,
    val code: String? = null,
    val shared: Boolean = false,
    @SerialName("claimed_by") val claimedBy: String? = null,
    @SerialName("claimed_by_me") val claimedByMe: Boolean = false,
)

@Serializable
internal data class TrackingEvent(
    val id: Long,
    @SerialName("source_carrier") val sourceCarrier: String? = null,
    val description: String? = null,
    val location: String? = null,
    @SerialName("occurred_at") val occurredAt: String? = null,
    @SerialName("carrier_time") val carrierTime: String? = null,
    @SerialName("recipient_action") val recipientAction: String? = null,
)

@Serializable
internal data class NewShipment(
    @SerialName("tracking_number") val trackingNumber: String,
    val name: String? = null,
    val visibility: String = "private",
    @SerialName("extra_numbers") val extraNumbers: List<String> = emptyList(),
    @SerialName("same_as") val sameAs: String? = null,
)

@Serializable private data class ShipmentList(val parcels: List<Shipment>)
@Serializable private data class CreatedShipment(val parcel: Shipment)
@Serializable private data class CreateShipment(val parcel: NewShipment)
@Serializable private data class Exchange(val code: String, val verifier: String)
@Serializable private data class TokenReply(val token: String)
@Serializable private data class ApiError(val error: String, val fields: Map<String, List<String>> = emptyMap())

internal class ParcelioApiError(
    val status: Int,
    val code: String?,
    val fields: Map<String, List<String>>,
    val headers: okhttp3.Headers = okhttp3.Headers.headersOf(),
    val requestUrl: HttpUrl? = null,
) : Exception() {
    fun transportMessage(): String? {
        if (code == "https_proxy_unverified") return "Parcelio could not verify its HTTPS proxy. Check the tunnel or reverse proxy, then retry."
        if (status in setOf(301, 302, 303, 307, 308)) {
            val location = headers.values("Location").singleOrNull()
            if (requestUrl?.isHttps == true && location != null &&
                requestUrl.resolve(location)?.newBuilder()?.fragment(null)?.build() == requestUrl
            ) return "The server redirects to the same HTTPS address. Check the tunnel connection, then retry."
        }
        return when (status) {
            429 -> "Too many requests. Wait a moment before retrying."
            in 500..599 -> "The server returned an error (HTTP $status). Retry once it is available."
            301 -> "The server redirected this request. Check the Parcelio server address."
            else -> null
        }
    }
}
