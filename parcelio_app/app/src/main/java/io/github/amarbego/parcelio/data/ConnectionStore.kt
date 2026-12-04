package io.github.amarbego.parcelio.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import io.github.amarbego.parcelio.api.json
import io.github.amarbego.parcelio.auth.AccessAuthorization
import io.github.amarbego.parcelio.auth.AccessGrant
import io.github.amarbego.parcelio.auth.PendingPairing
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

@Serializable
internal data class Connection(
    val origin: String,
    val token: String,
    val access: AccessGrant? = null,
    val accentColor: String? = null,
)

internal data class ConnectionSaved(
    val lastOrigin: String?,
    val connection: Connection?,
    val pending: PendingPairing?,
    val accessRequest: AccessAuthorization?,
)

private val Context.parcelioData by preferencesDataStore("parcelio")

internal class ConnectionStore(context: Context) {
    private val preferences = context.applicationContext.parcelioData
    private val cipher = LocalCipher()
    private val originKey = stringPreferencesKey("last_origin")
    private val sessionKey = stringPreferencesKey("session_v1")
    private val pendingKey = stringPreferencesKey("pending_v1")
    private val accessKey = stringPreferencesKey("access_request_v1")

    private val pickupsKey = stringPreferencesKey("offline_pickups_v1")

    suspend fun pickups(connection: Connection, transform: (List<OfflinePickup>) -> List<OfflinePickup> = { it }): List<OfflinePickup> =
        withContext(Dispatchers.IO) {
            var cards = emptyList<OfflinePickup>()
            preferences.edit { values ->
                if (decode<Connection>(values[sessionKey], sessionKey.name)?.token != connection.token) return@edit
                val stored = decode<List<OfflinePickup>>(values[pickupsKey], pickupsKey.name).orEmpty()
                val now = System.currentTimeMillis()
                cards = transform(stored.filter { it.expiresAt > now }).distinctBy { it.id }.filter { it.expiresAt > now }
                if (cards.isEmpty()) values.remove(pickupsKey)
                else if (cards != stored) values[pickupsKey] = cipher.encrypt(json.encodeToString(cards), pickupsKey.name)
            }
            cards
        }

    suspend fun read(): ConnectionSaved = withContext(Dispatchers.IO) {
        val saved = preferences.data.first()
        ConnectionSaved(
            saved[originKey],
            decode<Connection>(saved[sessionKey], sessionKey.name),
            decode<PendingPairing>(saved[pendingKey], pendingKey.name),
            decode<AccessAuthorization>(saved[accessKey], accessKey.name),
        )
    }

    suspend fun startSetup(origin: String) {
        preferences.edit {
            it[originKey] = origin
            it.remove(pendingKey)
            it.remove(accessKey)
        }
    }

    suspend fun savePending(pending: PendingPairing?) = withContext(Dispatchers.IO) {
        val encrypted = pending?.let { cipher.encrypt(json.encodeToString(it), pendingKey.name) }
        preferences.edit {
            it.remove(accessKey)
            if (pending != null && encrypted != null) {
                it[originKey] = pending.origin
                it[pendingKey] = encrypted
            } else {
                it.remove(pendingKey)
            }
        }
        Unit
    }

    suspend fun readConnection(): Connection? = withContext(Dispatchers.IO) {
        decode(preferences.data.first()[sessionKey], sessionKey.name)
    }

    suspend fun saveAccessRequest(pending: AccessAuthorization) = withContext(Dispatchers.IO) {
        val encrypted = cipher.encrypt(json.encodeToString(pending), accessKey.name)
        preferences.edit {
            it.remove(pendingKey)
            it[originKey] = pending.origin
            it[accessKey] = encrypted
        }
        Unit
    }

    suspend fun updateAccess(token: String, grant: AccessGrant) = withContext(Dispatchers.IO) {
        preferences.edit {
            val current = decode<Connection>(it[sessionKey], sessionKey.name)
            if (current?.token == token) {
                it[sessionKey] = cipher.encrypt(json.encodeToString(current.copy(access = grant)), sessionKey.name)
                it.remove(accessKey)
            }
        }
        Unit
    }

    suspend fun saveAccent(token: String, color: String?) = withContext(Dispatchers.IO) {
        preferences.edit {
            val current = decode<Connection>(it[sessionKey], sessionKey.name)
            if (current?.token == token && current.accentColor != color) {
                it[sessionKey] = cipher.encrypt(json.encodeToString(current.copy(accentColor = color)), sessionKey.name)
            }
        }
        Unit
    }

    suspend fun saveConnection(connection: Connection?) = withContext(Dispatchers.IO) {
        val encrypted = connection?.let { cipher.encrypt(json.encodeToString(it), sessionKey.name) }
        preferences.edit {
            it.remove(pendingKey)
            it.remove(accessKey)
            if (connection == null || decode<Connection>(it[sessionKey], sessionKey.name)?.token != connection.token) {
                it.remove(pickupsKey)
            }
            if (connection != null && encrypted != null) {
                it[originKey] = connection.origin
                it[sessionKey] = encrypted
            } else {
                it.remove(sessionKey)
            }
        }
        Unit
    }

    private inline fun <reified T> decode(value: String?, tag: String): T? {
        if (value == null) return null
        return try {
            json.decodeFromString(cipher.decrypt(value, tag))
        } catch (_: GeneralSecurityException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
    }
}

internal class LocalCipher {
    fun encrypt(value: String, tag: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(tag.toByteArray())
        return Base64.getEncoder().encodeToString(cipher.iv + cipher.doFinal(value.toByteArray()))
    }

    fun decrypt(value: String, tag: String): String {
        val bytes = Base64.getDecoder().decode(value)
        require(bytes.size > 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        cipher.updateAAD(tag.toByteArray())
        return cipher.doFinal(bytes, 12, bytes.size - 12).toString(Charsets.UTF_8)
    }

    private fun key(): SecretKey = synchronized(keyLock) {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val alias = "parcelio-local-v1"
        (store.getKey(alias, null) as? SecretKey)?.let { return@synchronized it }
        val config = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(config)
        }.generateKey()
    }

    private companion object {
        val keyLock = Any()
    }
}
