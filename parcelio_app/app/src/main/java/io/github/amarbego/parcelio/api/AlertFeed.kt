package io.github.amarbego.parcelio.api

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
internal data class AlertFeed(val cursor: Long, val alerts: List<ShipmentAlert>) {
    fun validAfter(after: Long?): Boolean {
        if (cursor < (after ?: 0) || alerts.size > 100) return false
        if (after == null) return alerts.isEmpty()
        return alerts.all {
            it.id > after && it.id <= cursor && it.parcelId > 0 && it.body.isNotBlank() && it.body.length <= 255
        } && alerts.zipWithNext().all { (before, next) -> before.id < next.id } &&
            alerts.map { it.parcelId }.toSet().size == alerts.size
    }
}

@Serializable
internal data class ShipmentAlert(
    val id: Long,
    @SerialName("parcel_id") val parcelId: Long,
    val body: String,
    val title: String? = null,
)
