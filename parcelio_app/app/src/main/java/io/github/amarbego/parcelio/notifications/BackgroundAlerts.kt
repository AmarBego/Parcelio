package io.github.amarbego.parcelio.notifications

import android.app.NotificationManager
import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import io.github.amarbego.parcelio.ParcelioApplication
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.json
import io.github.amarbego.parcelio.auth.AccessSignInRequired
import io.github.amarbego.parcelio.auth.AccessSetupException
import io.github.amarbego.parcelio.auth.challenge
import io.github.amarbego.parcelio.auth.nonce
import io.github.amarbego.parcelio.data.Connection
import io.github.amarbego.parcelio.data.ConnectionStore
import io.github.amarbego.parcelio.data.ServerClient
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable

private const val INTERVAL_MINUTES = 15L
private const val PERIODIC_WORK = "parcelio-shipment-alerts"
private const val IMMEDIATE_WORK = "parcelio-shipment-alerts-now"
private val network = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
private val Context.pollingData by preferencesDataStore("parcelio_background_alerts")

internal enum class AlertCheck { Ready, SignIn, Reconnect, ServerUpdate, Unreachable, Failed }

@Serializable
internal data class BackgroundAlertPreference(
    val instance: String,
    val connectionKey: String,
    val cursor: Long,
    val lastCheckedAt: Long,
    val check: AlertCheck = AlertCheck.Ready,
    val lastScheduledAt: Long? = null,
    val scheduledCheck: AlertCheck? = null,
    val reminderCursor: Long? = null,
) {
    fun belongsTo(connection: Connection?) = connection != null && connectionKey == challenge(connection.token)
}

internal class BackgroundAlerts(
    private val context: Context,
    private val connections: ConnectionStore,
    private val server: ServerClient,
) {
    private val stateLock = Mutex()
    private val checkLock = Mutex()
    private val key = stringPreferencesKey("enrollment")
    val settings = context.pollingData.data.map { preference ->
        preference[key]?.let { runCatching { json.decodeFromString<BackgroundAlertPreference>(it) }.getOrNull() }
    }.catch { if (it is IOException) emit(null) else throw it }

    suspend fun enable(connection: Connection) {
        val start = server.call(connection) { it.alertFeed() }.cursor
        val reminders = reminderPage(connection, null)
        stateLock.withLock {
            if (connections.readConnection()?.token != connection.token || settings.first() != null) return
            save(BackgroundAlertPreference(nonce(), challenge(connection.token), start, lastCheckedAt = 0, reminderCursor = reminders?.cursor))
            schedule()
        }
    }

    suspend fun disable() = stateLock.withLock {
        val old = settings.first() ?: return@withLock
        save(null)
        WorkManager.getInstance(context).cancelUniqueWork(PERIODIC_WORK).await()
        WorkManager.getInstance(context).cancelUniqueWork(IMMEDIATE_WORK).await()
        val connection = connections.readConnection()
        if (connection == null || old.belongsTo(connection)) {
            context.getSystemService(NotificationManager::class.java).cancelAll()
        }
    }

    suspend fun checkSoon(force: Boolean = false) = stateLock.withLock {
        val preference = settings.first() ?: return@withLock
        if (!preference.belongsTo(connections.readConnection())) return@withLock
        schedule()
        if (force || System.currentTimeMillis() - preference.lastCheckedAt >= TimeUnit.MINUTES.toMillis(1)) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                IMMEDIATE_WORK,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<BackgroundAlertWorker>().setConstraints(network).build(),
            ).await()
        }
    }

    suspend fun canNotify(instance: String): Boolean = stateLock.withLock {
        settings.first()?.let { it.instance == instance && it.belongsTo(connections.readConnection()) } == true
    }

    private suspend fun reminderPage(connection: Connection, after: Long?) = try {
        server.call(connection) { it.reminders(after) }
    } catch (error: ParcelioApiError) {
        if (error.status == 404) null else throw error
    }

    // Serialize scheduled and on-open checks so both can't read the same cursors.
    suspend fun check(scheduled: Boolean): Boolean = checkLock.withLock {
        val preference = settings.first() ?: return@withLock true
        val connection = connections.readConnection() ?: return@withLock true
        if (!preference.belongsTo(connection) || !context.canPostShipmentNotifications()) return@withLock true

        val (page, reminders) = try {
            server.call(connection) { it.alertFeed(preference.cursor) } to reminderPage(connection, preference.reminderCursor)
        } catch (_: IOException) {
            recordFailure(preference, scheduled, AlertCheck.Unreachable)
            return@withLock false
        } catch (_: AccessSignInRequired) {
            recordFailure(preference, scheduled, AlertCheck.SignIn)
            return@withLock true
        } catch (_: AccessSetupException) {
            recordFailure(preference, scheduled, AlertCheck.Failed)
            return@withLock true
        } catch (error: ParcelioApiError) {
            val state = when {
                error.status >= 500 || error.status == 429 -> AlertCheck.Unreachable
                error.code == "device_unauthorized" -> AlertCheck.Reconnect
                error.status in listOf(401, 403, 302, 303, 307, 308) -> AlertCheck.SignIn
                error.status == 404 -> AlertCheck.ServerUpdate
                else -> AlertCheck.Failed
            }
            recordFailure(preference, scheduled, state)
            return@withLock state != AlertCheck.Unreachable
        }

        stateLock.withLock applyResult@{
            if (settings.first()?.instance != preference.instance ||
                !preference.belongsTo(connections.readConnection())
            ) return@applyResult
            if (!context.canPostShipmentNotifications()) return@applyResult
            for (alert in page.alerts) {
                val displayed = context.showShipmentNotification(
                    PushAlert(alert.parcelId, alert.body, "parcelio-${alert.id}", alert.title), preference.instance,
                )
                if (!displayed) return@applyResult
            }
            for (reminder in reminders?.alerts.orEmpty()) {
                if (!context.showShipmentNotification(PushAlert(0, reminder.body, "parcelio-reminder-${reminder.id}"), preference.instance)) return@applyResult
            }
            val now = System.currentTimeMillis()
            save(preference.record(scheduled, AlertCheck.Ready, now).copy(cursor = page.cursor, reminderCursor = reminders?.cursor ?: preference.reminderCursor, lastCheckedAt = now))
        }
        true
    }

    private suspend fun recordFailure(
        preference: BackgroundAlertPreference, scheduled: Boolean, state: AlertCheck,
    ) = stateLock.withLock {
        if (settings.first()?.instance == preference.instance && preference.belongsTo(connections.readConnection())) {
            save(preference.record(scheduled, state, System.currentTimeMillis()))
        }
    }

    private suspend fun schedule() {
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            PERIODIC_WORK,
            // Adopt the current job spec without resetting the interval for existing enrollments.
            ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<BackgroundAlertWorker>(INTERVAL_MINUTES, TimeUnit.MINUTES)
                .addTag(PERIODIC_WORK)
                .setConstraints(network)
                .build(),
        ).await()
    }

    private suspend fun save(value: BackgroundAlertPreference?) {
        context.pollingData.edit {
            if (value == null) it.remove(key) else it[key] = json.encodeToString(value)
        }
    }
}

internal fun BackgroundAlertPreference.record(scheduled: Boolean, result: AlertCheck, now: Long) =
    if (scheduled) copy(check = result, lastScheduledAt = now, scheduledCheck = result) else copy(check = result)

class BackgroundAlertWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val application = applicationContext as ParcelioApplication
        val completed = try {
            application.backgroundAlerts.check(scheduled = PERIODIC_WORK in tags)
        } catch (_: IOException) {
            false
        }
        return if (!completed && runAttemptCount < 3) Result.retry() else Result.success()
    }
}
