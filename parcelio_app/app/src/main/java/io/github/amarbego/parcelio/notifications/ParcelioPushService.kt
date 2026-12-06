package io.github.amarbego.parcelio.notifications

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import io.github.amarbego.parcelio.ParcelioApplication
import io.github.amarbego.parcelio.api.PushKeys
import io.github.amarbego.parcelio.api.PushSubscription
import io.github.amarbego.parcelio.api.json
import io.github.amarbego.parcelio.data.LocalCipher
import kotlinx.serialization.Serializable
import org.unifiedpush.android.connector.FailedReason
import org.unifiedpush.android.connector.PushService
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage

class ParcelioPushService : PushService() {
    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) {
        val key = endpoint.pubKeySet
        if (key == null || endpoint.url.length > 2048 || key.pubKey.length != 87 || key.auth.length != 22) {
            enqueue(instance, "failed")
            return
        }
        val subscription = PushSubscription(endpoint.url, PushKeys(key.pubKey, key.auth))
        enqueue(instance, "subscribe", json.encodeToString(subscription))
    }

    override fun onUnregistered(instance: String) = enqueue(instance, "remove")

    override fun onRegistrationFailed(reason: FailedReason, instance: String) = enqueue(instance, "failed")

    override fun onMessage(message: PushMessage, instance: String) {
        if (message.decrypted && message.content.size in 1..4096) {
            enqueue(instance, "display", message.content.toString(Charsets.UTF_8))
        }
    }

    private fun enqueue(instance: String, operation: String, payload: String? = null) {
        val sealed = if (payload == null) null else {
            runCatching { LocalCipher().encrypt(payload, "$operation:$instance") }.getOrNull() ?: return
        }
        val work = OneTimeWorkRequestBuilder<PushWorker>()
            .setInputData(workDataOf("instance" to instance, "operation" to operation, "payload" to sealed))
            .apply {
                if (operation == "subscribe" || operation == "remove") {
                    setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                }
            }.build()
        val manager = WorkManager.getInstance(applicationContext)
        if (operation == "display") manager.enqueue(work)
        else manager.enqueueUniqueWork("push-enrollment-$instance", ExistingWorkPolicy.APPEND_OR_REPLACE, work)
    }
}

class PushWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val instance = inputData.getString("instance") ?: return Result.success()
        val operation = inputData.getString("operation") ?: return Result.success()
        val application = applicationContext as ParcelioApplication
        val value = inputData.getString("payload")?.let {
            runCatching { LocalCipher().decrypt(it, "$operation:$instance") }.getOrNull()
                ?: return Result.success()
        }

        if (operation == "display") {
            val alert = value?.let(PushAlert::parse) ?: return Result.success()
            if (application.push.canNotify(instance)) applicationContext.showShipmentNotification(alert, instance)
            return Result.success()
        }

        val subscription = if (operation == "subscribe") {
            runCatching { json.decodeFromString<PushSubscription>(requireNotNull(value)) }.getOrNull()
                ?: return Result.success()
        } else null
        if (application.push.receive(instance, subscription, operation == "remove")) return Result.success()
        if (runAttemptCount < 4) return Result.retry()
        application.push.retryExhausted(instance)
        return Result.success()
    }

}

internal data class PushAlert(val shipment: Long, val body: String, val tag: String, val title: String? = null) {
    val displayTitle: String get() = title?.takeIf { it.isNotBlank() && it.length <= 120 } ?: "Parcelio"

    companion object {
        private val shipmentPath = Regex("/parcels/([1-9][0-9]{0,18})")
        private val notificationTag = Regex("parcelio-[0-9]{1,19}")

        fun parse(payload: String): PushAlert? {
            val data = runCatching { json.decodeFromString<WireAlert>(payload) }.getOrNull() ?: return null
            if (data.url == "/" && Regex("parcelio-reminder-[1-9][0-9]{0,18}").matches(data.tag) &&
                data.body.isNotBlank() && data.body.length <= 512
            ) return PushAlert(0, data.body, data.tag)
            val id = shipmentPath.matchEntire(data.url)?.groupValues?.get(1)?.toLongOrNull() ?: return null
            if (!notificationTag.matches(data.tag) || data.body.isBlank() || data.body.length > 255) return null
            val title = data.title?.takeIf { it.isNotBlank() && it.length <= 120 } ?: return null
            return PushAlert(id, data.body, data.tag, title)
        }
    }
}

@Serializable private data class WireAlert(val url: String, val tag: String, val body: String, val title: String? = null)
