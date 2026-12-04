package io.github.amarbego.parcelio.api

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

private const val MAX_BODY = 2L * 1024 * 1024

internal class HttpTransport(
    private val client: OkHttpClient = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .callTimeout(20, TimeUnit.SECONDS)
        .build(),
) {
    suspend fun send(request: Request): HttpResult = suspendCancellableCoroutine { continuation ->
        val call = client.newCall(request)
        continuation.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                continuation.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                response.use {
                    try {
                        // OkHttp's source contains decoded bytes, including for compressed responses.
                        val body = it.body
                        if (body.contentLength() > MAX_BODY || body.source().request(MAX_BODY + 1)) {
                            throw IOException("Response exceeds the size limit")
                        }
                        continuation.resume(HttpResult(it.code, it.headers, body.string()))
                    } catch (e: IOException) {
                        continuation.resumeWithException(e)
                    }
                }
            }
        })
    }
}

internal data class HttpResult(val status: Int, val headers: Headers, val body: String) {
    val successful: Boolean get() = status in 200..299
}
