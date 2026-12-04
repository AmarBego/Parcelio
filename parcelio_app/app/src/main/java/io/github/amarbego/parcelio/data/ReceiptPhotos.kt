package io.github.amarbego.parcelio.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import androidx.exifinterface.media.ExifInterface
import android.net.Uri
import android.os.Process
import io.github.amarbego.parcelio.api.json
import io.github.amarbego.parcelio.auth.challenge
import io.github.amarbego.parcelio.auth.nonce
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

@Serializable internal data class ReceiptPhoto(val image: String, val date: String? = null)

internal class ReceiptPhotos(private val context: Context, private val store: ConnectionStore) {
    private val cipher = LocalCipher()
    private val cache = File(context.cacheDir, "draft-receipts")
    private val saved = File(context.noBackupFilesDir, "return-receipts")
    private val lock = Mutex()

    suspend fun import(uri: Uri): String = withContext(Dispatchers.IO) {
        require(uri.scheme == "content")
        val authority = requireNotNull(uri.authority)
        val provider = context.packageManager.resolveContentProvider(authority, 0)
        require(authority.substringAfterLast('@') !in context.packageManager
            .getPackageInfo(context.packageName, android.content.pm.PackageManager.GET_PROVIDERS)
            .providers.orEmpty().flatMap { it.authority.split(';') } && provider?.applicationInfo?.uid != Process.myUid())
        val resolver = context.contentResolver
        require(resolver.getType(uri)?.startsWith("image/") == true)
        val raw = requireNotNull(resolver.openInputStream(uri)).use { input ->
            val buffer = ByteArray(16 * 1024)
            val out = ByteArrayOutputStream()
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                require(out.size() + count <= 16 * 1024 * 1024)
                out.write(buffer, 0, count)
            }
            out.toByteArray()
        }
        val photo = ReceiptPhoto(Base64.getEncoder().encodeToString(normalize(raw)))
        val id = nonce()
        lock.withLock {
            expireDrafts()
            write(File(cache, id), id, photo)
        }
        id
    }

    private fun normalize(raw: ByteArray): ByteArray {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(raw, 0, raw.size, opts)
        require(opts.outWidth in 1..32768 && opts.outHeight in 1..32768)
        opts.inJustDecodeBounds = false
        opts.inSampleSize = 1
        while (maxOf(opts.outWidth, opts.outHeight) / opts.inSampleSize > 2048) opts.inSampleSize *= 2
        val decoded = requireNotNull(BitmapFactory.decodeByteArray(raw, 0, raw.size, opts))
        val orientation = runCatching { ExifInterface(raw.inputStream()).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) }.getOrDefault(1)
        val rotation = when (orientation) { 3, 4 -> 180f; 5, 6 -> 90f; 7, 8 -> 270f; else -> 0f }
        val transform = Matrix().apply {
            setRotate(rotation)
            if (orientation in setOf(2, 4, 5, 7)) postScale(-1f, 1f)
        }
        val bitmap = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, transform, true)
        if (bitmap !== decoded) decoded.recycle()
        try {
            for (quality in listOf(88, 72, 52, 32)) {
                val out = ByteArrayOutputStream()
                if (bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out) && out.size() <= 1_048_576) return out.toByteArray()
            }
            error("Image is too large")
        } finally { bitmap.recycle() }
    }

    private fun expireDrafts() {
        cache.listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 86_400_000L }?.forEach { it.delete() }
    }

    suspend fun draft(id: String): ReceiptPhoto? = withContext(Dispatchers.IO) {
        lock.withLock { expireDrafts(); if (validId(id)) read(File(cache, id), id) else null }
    }

    suspend fun discard(id: String) = withContext(Dispatchers.IO) {
        lock.withLock { if (validId(id)) File(cache, id).delete() }
    }
    private fun validId(id: String) = Regex("[A-Za-z0-9_-]{43}").matches(id)

    suspend fun local(connection: Connection, parcel: Long): ReceiptPhoto? = withContext(Dispatchers.IO) {
        lock.withLock {
            if (store.readConnection()?.token != connection.token) return@withLock null
            val file = file(connection, parcel)
            read(file, file.parentFile!!.name + "/" + parcel)
        }
    }

    suspend fun save(connection: Connection, parcel: Long, photo: ReceiptPhoto) = withContext(Dispatchers.IO) {
        lock.withLock {
            check(store.readConnection()?.token == connection.token)
            val file = file(connection, parcel)
            write(file, file.parentFile!!.name + "/" + parcel, photo)
        }
    }

    suspend fun forget(connection: Connection) = withContext(Dispatchers.IO) {
        lock.withLock { File(saved, challenge(connection.token)).deleteRecursively() }
    }

    private fun file(connection: Connection, parcel: Long) = File(File(saved, challenge(connection.token)), parcel.toString())

    private fun read(file: File, tag: String): ReceiptPhoto? =
        if (file.isFile) json.decodeFromString(cipher.decrypt(file.readText(), tag)) else null

    private fun write(file: File, tag: String, photo: ReceiptPhoto) {
        file.parentFile!!.mkdirs()
        val temp = File.createTempFile("receipt-", ".tmp", file.parentFile)
        try {
            temp.writeText(cipher.encrypt(json.encodeToString(photo), tag))
            Files.move(temp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } finally { temp.delete() }
    }
}
