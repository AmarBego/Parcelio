package io.github.amarbego.parcelio.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import io.github.amarbego.parcelio.BuildConfig
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.api.ANDROID_RELEASES_PAGE
import io.github.amarbego.parcelio.api.AndroidApk
import io.github.amarbego.parcelio.api.AndroidReleases
import java.io.IOException
import kotlinx.coroutines.launch

private sealed interface UpdateCheck {
    data object Idle : UpdateCheck
    data object Checking : UpdateCheck
    data class Complete(val newerApk: AndroidApk?) : UpdateCheck
    data class Failed(val message: String) : UpdateCheck
}

@Composable
internal fun UpdateAppButton() {
    val browser = LocalUriHandler.current
    val releases = remember { AndroidReleases() }
    val scope = rememberCoroutineScope()
    var check by remember { mutableStateOf<UpdateCheck>(UpdateCheck.Idle) }
    val result = check
    val installedVersion = BuildConfig.VERSION_NAME

    Column(Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
        PreferenceRow(
            R.drawable.ic_cube,
            if (result == UpdateCheck.Checking) "Checking for updates…" else "Check for updates",
            if (result is UpdateCheck.Complete && result.newerApk == null) {
                "Version $installedVersion is up to date."
            } else {
                "Android app $installedVersion"
            },
            endIcon = R.drawable.ic_arrow_path,
            enabled = result != UpdateCheck.Checking,
            onClick = {
                if (check != UpdateCheck.Checking) {
                    check = UpdateCheck.Checking
                    scope.launch {
                        check = try {
                            UpdateCheck.Complete(releases.newerApk(installedVersion))
                        } catch (_: IOException) {
                            UpdateCheck.Failed("Couldn’t check GitHub for updates. Try again.")
                        }
                    }
                }
            },
        )

        if (result is UpdateCheck.Complete && result.newerApk != null) {
            val apk = result.newerApk
            RowDivider()
            PreferenceRow(
                R.drawable.ic_arrow_down_tray, "Download v${apk.versionName}",
                endIcon = R.drawable.ic_arrow_top_right_on_square,
                onClick = {
                    check = try {
                        browser.openUri(apk.downloadUrl)
                        UpdateCheck.Idle
                    } catch (_: IllegalArgumentException) {
                        UpdateCheck.Failed("No browser could open the download.")
                    }
                },
            )
        }

        if (result is UpdateCheck.Failed) {
            ErrorText(result.message)
            TextButton(onClick = {
                try {
                    browser.openUri(ANDROID_RELEASES_PAGE)
                } catch (_: IllegalArgumentException) {
                    check = UpdateCheck.Failed("No browser could open GitHub Releases.")
                }
            }) { Text("Open GitHub Releases") }
        }
    }
}
