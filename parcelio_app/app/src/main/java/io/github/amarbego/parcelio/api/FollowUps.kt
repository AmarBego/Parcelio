package io.github.amarbego.parcelio.api

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable internal data class WorkChoice(val id: Long, val name: String)
@Serializable internal data class FollowUpList(val entries: List<FollowUp> = emptyList(), val members: List<WorkChoice> = emptyList())
@Serializable internal data class FollowUp(val id: Long, val kind: String, val title: String, val state: String,
    @SerialName("due_on") val dueOn: String? = null, val owner: Boolean, val recipient: Boolean,
    val person: String, @SerialName("parcel_id") val parcelId: Long? = null, val due: Boolean = false,
    @SerialName("receive_window") val receiveWindow: String? = null)
@Serializable internal data class WorkResult(@SerialName("parcel_id") val parcelId: Long? = null)
@Serializable internal data class ReminderFeed(val cursor: Long, val alerts: List<ReminderMessage>) {
    fun validAfter(after: Long?): Boolean {
        if (cursor < (after ?: 0) || alerts.size > 100 || (after == null && alerts.isNotEmpty())) return false
        var previous = after ?: 0
        return alerts.all { alert ->
            (alert.id > previous && alert.id <= cursor && alert.body.isNotBlank() && alert.body.length <= 512)
                .also { previous = alert.id }
        }
    }
}
@Serializable internal data class ReminderMessage(val id: Long, val body: String)

@Serializable internal data class ReturnChoices(val returns: List<WorkChoice>)
