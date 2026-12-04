package io.github.amarbego.parcelio.data

import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.ShipmentDetail
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.TimeUnit
import kotlinx.serialization.Serializable

@Serializable
internal data class OfflinePickup(
    val id: Long, val number: String, val point: String?, val code: String,
    val updatedAt: String, val expiresAt: Long,
) {
    companion object {
        fun from(detail: ShipmentDetail, now: Long, zone: ZoneId = ZoneId.systemDefault()): OfflinePickup? {
            val parcel = detail.parcel
            val pickup = detail.pickup ?: return null
            val code = pickup.code?.takeIf { it.isNotBlank() && it.length <= 2048 } ?: return null
            if (!parcel.canSavePickup()) return null
            val carrierExpiry = pickup.deadline?.let {
                runCatching { LocalDate.parse(it).plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli() }.getOrNull()
            }
            val expiry = minOf(now + TimeUnit.DAYS.toMillis(7), carrierExpiry ?: Long.MAX_VALUE)
            if (expiry <= now) return null
            return OfflinePickup(parcel.id, parcel.trackingNumber, pickup.point?.take(1024), code,
                parcel.lastSyncedAt ?: Instant.ofEpochMilli(now).toString(), expiry)
        }
    }
}

internal fun Shipment.canSavePickup() =
    owned && archivedAt == null && status != "delivered" && (stage ?: status) == "ready_for_pickup"
