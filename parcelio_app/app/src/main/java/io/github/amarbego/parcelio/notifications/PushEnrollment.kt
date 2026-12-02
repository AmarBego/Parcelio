package io.github.amarbego.parcelio.notifications

import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.PushSubscription
import io.github.amarbego.parcelio.api.json
import io.github.amarbego.parcelio.auth.AccessSignInRequired
import io.github.amarbego.parcelio.auth.nonce
import io.github.amarbego.parcelio.data.Connection
import io.github.amarbego.parcelio.data.ConnectionStore
import io.github.amarbego.parcelio.data.ServerClient
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import org.unifiedpush.android.connector.UnifiedPush

@Serializable
internal data class PushPreference(val instance: String, val phase: PushPhase)

internal enum class PushPhase { Connecting, Enabled, DistributorUnavailable, ServerRejected, NeedsSignIn }

internal data class Distributor(val id: String, val name: String)

private val Context.pushData by preferencesDataStore("parcelio_push")

internal class PushEnrollment(
    private val context: Context,
    private val connections: ConnectionStore,
    private val server: ServerClient,
) {
    private val mutex = Mutex()
    private val key = stringPreferencesKey("enrollment")
    val settings = context.pushData.data.map { stored ->
        stored[key]?.let { runCatching { json.decodeFromString<PushPreference>(it) }.getOrNull() }
    }.catch { if (it is IOException) emit(null) else throw it }

    @Suppress("DEPRECATION")
    fun distributors(): List<Distributor> = UnifiedPush.getDistributors(context).map { id ->
        val name = try {
            val info = context.packageManager.getApplicationInfo(id, 0)
            context.packageManager.getApplicationLabel(info).toString()
        } catch (_: PackageManager.NameNotFoundException) {
            id
        }
        Distributor(id, name)
    }.sortedBy { it.name }

    suspend fun enroll(distributor: String, vapid: String) = mutex.withLock {
        withContext(Dispatchers.IO) {
            require(distributors().any { it.id == distributor })
            val previous = settings.first()
            val instance = nonce()
            save(PushPreference(instance, PushPhase.Connecting))
            if (previous != null) UnifiedPush.unregister(context, previous.instance)
            UnifiedPush.saveDistributor(context, distributor)
            UnifiedPush.register(context, instance = instance, vapid = vapid)
        }
    }

    suspend fun disable(connection: Connection) = mutex.withLock {
        server.call(connection) { it.removePush() }
        clearLocal()
    }

    suspend fun forgetLocal() = mutex.withLock { clearLocal() }

    suspend fun receive(instance: String, subscription: PushSubscription?, removed: Boolean): Boolean =
        mutex.withLock {
            val preference = settings.first()?.takeIf { it.instance == instance } ?: return@withLock true
            val connection = connections.readConnection() ?: return@withLock true
            val phase = try {
                when {
                    subscription != null -> {
                        server.call(connection) { it.registerPush(subscription) }
                        PushPhase.Enabled
                    }
                    removed -> {
                        server.call(connection) { it.removePush() }
                        PushPhase.DistributorUnavailable
                    }
                    else -> PushPhase.DistributorUnavailable
                }
            } catch (_: AccessSignInRequired) {
                PushPhase.NeedsSignIn
            } catch (error: ParcelioApiError) {
                if (error.status >= 500 && error.code != "push_unavailable") return@withLock false
                if (error.status == 401 && error.code != "device_unauthorized") PushPhase.NeedsSignIn
                else PushPhase.ServerRejected
            } catch (_: IOException) {
                return@withLock false
            }
            save(preference.copy(phase = phase))
            true
        }

    suspend fun retryExhausted(instance: String) = mutex.withLock {
        val old = settings.first()?.takeIf { it.instance == instance } ?: return@withLock
        save(old.copy(phase = PushPhase.ServerRejected))
    }

    suspend fun canNotify(instance: String): Boolean = mutex.withLock {
        settings.first()?.let { it.instance == instance && it.phase == PushPhase.Enabled } == true &&
            connections.readConnection() != null
    }

    private suspend fun clearLocal() {
        val previous = settings.first()
        save(null)
        if (previous != null) withContext(Dispatchers.IO) { UnifiedPush.unregister(context, previous.instance) }
        context.getSystemService(NotificationManager::class.java).cancelAll()
    }

    private suspend fun save(value: PushPreference?) {
        context.pushData.edit {
            if (value == null) it.remove(key) else it[key] = json.encodeToString(value)
        }
    }
}
