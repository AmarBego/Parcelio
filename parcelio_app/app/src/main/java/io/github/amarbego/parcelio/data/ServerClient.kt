package io.github.amarbego.parcelio.data

import io.github.amarbego.parcelio.BuildConfig
import io.github.amarbego.parcelio.api.HttpTransport
import io.github.amarbego.parcelio.api.InstanceUrl
import io.github.amarbego.parcelio.api.ParcelioApi
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.auth.AccessGrant
import io.github.amarbego.parcelio.auth.AccessSignInRequired
import io.github.amarbego.parcelio.auth.CloudflareAccess
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal class ServerClient(
    private val transport: HttpTransport,
    private val store: ConnectionStore,
    private val gateway: CloudflareAccess,
) {
    private val accessLock = Mutex()

    suspend fun acceptGrant(connection: Connection, grant: AccessGrant) = accessLock.withLock {
        store.updateAccess(connection.token, grant)
    }

    suspend fun <T> call(connection: Connection, action: suspend (ParcelioApi) -> T): T {
        val origin = checkNotNull(InstanceUrl.parse(connection.origin, BuildConfig.DEBUG))
        val grant = activeGrant(connection)
        try {
            return action(ParcelioApi(transport, origin, gateToken = grant?.token, deviceToken = connection.token))
        } catch (error: ParcelioApiError) {
            if (!gateway.isManagedChallenge(error)) throw error
            val fresh = activeGrant(connection, rejected = grant?.token ?: throw AccessSignInRequired())
                ?: throw AccessSignInRequired()
            return action(ParcelioApi(transport, origin, gateToken = fresh.token, deviceToken = connection.token))
        }
    }

    private suspend fun activeGrant(connection: Connection, rejected: String? = null): AccessGrant? =
        accessLock.withLock {
            val current = store.readConnection()?.takeIf { it.token == connection.token }
                ?: throw ParcelioApiError(401, "device_unauthorized", emptyMap())
            val grant = current.access ?: return@withLock null
            if (!grant.expiring(System.currentTimeMillis()) && grant.token != rejected) return@withLock grant
            gateway.refresh(grant).also { store.updateAccess(connection.token, it) }
        }
}
