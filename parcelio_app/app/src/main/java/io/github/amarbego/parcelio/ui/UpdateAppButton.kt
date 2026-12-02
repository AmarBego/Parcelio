package io.github.amarbego.parcelio.ui

import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalUriHandler
import io.github.amarbego.parcelio.api.ANDROID_RELEASES_PAGE
import io.github.amarbego.parcelio.api.AndroidReleases
import java.io.IOException
import kotlinx.coroutines.launch

@Composable
internal fun UpdateAppButton() {
    val browser = LocalUriHandler.current
    val releases = remember { AndroidReleases() }
    val scope = rememberCoroutineScope()
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    TextButton(enabled = !loading, onClick = {
        loading = true
        error = null
        scope.launch {
            try {
                val apk = releases.latestApk()
                if (apk != null) browser.openUri(apk)
                else error = "No Android APK is available on GitHub."
            } catch (_: IOException) {
                error = "Couldn’t find the download. Try again or open GitHub Releases."
            } catch (_: IllegalArgumentException) {
                error = "No browser could open the download."
            } finally {
                loading = false
            }
        }
    }) { Text(if (loading) "Finding the APK…" else "Update app") }

    error?.let {
        ErrorText(it)
        TextButton(onClick = {
            try {
                browser.openUri(ANDROID_RELEASES_PAGE)
            } catch (_: IllegalArgumentException) {
                error = "No browser could open GitHub Releases."
            }
        }) { Text("Open GitHub Releases") }
    }
}
