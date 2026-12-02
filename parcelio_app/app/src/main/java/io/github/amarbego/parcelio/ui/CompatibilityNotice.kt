package io.github.amarbego.parcelio.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.BuildConfig
import io.github.amarbego.parcelio.api.CompatibilityStatus

private const val ANDROID_RELEASES = "https://github.com/AmarBego/Parcelio/releases/latest"

@Composable
internal fun CompatibilityNotice(status: CompatibilityStatus, modifier: Modifier = Modifier) {
    val message = when (status) {
        CompatibilityStatus.Compatible -> return
        CompatibilityStatus.UpdateRecommended -> "Update the Android app to use the latest features from this server."
        CompatibilityStatus.UpdateAndroid -> "Update the Parcelio Android app to connect to this server."
        CompatibilityStatus.UpdateServer -> "Ask your server administrator to update Parcelio, then try again."
        CompatibilityStatus.NoSharedApi -> "The app and server don’t share a compatible API. Check for updates on both."
    }

    val browser = LocalUriHandler.current
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(
            message,
            color = if (status.blocking) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (status in setOf(CompatibilityStatus.UpdateRecommended, CompatibilityStatus.UpdateAndroid, CompatibilityStatus.NoSharedApi)) {
            TextButton(onClick = { browser.openUri(ANDROID_RELEASES) }) { Text("Get the Android update") }
        }
    }
}

@Composable
internal fun VersionInfo(state: AppState) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("Android app ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.bodyMedium)
        Text(
            state.compatibility?.let { "Parcelio server ${it.serverVersion}" } ?: "Server version not reported",
            style = MaterialTheme.typography.bodyMedium,
        )
    }
}

@Composable
internal fun CompatibilityProblemScreen(state: AppState, retry: () -> Unit, forget: () -> Unit) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    Scaffold { padding ->
        Column(
            Modifier.fillMaxWidth().padding(padding).verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text("Connection needs an update", style = MaterialTheme.typography.headlineSmall)
            CompatibilityNotice(state.compatibilityStatus)
            VersionInfo(state)
            Text("Your connection is still saved.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            state.connectionError?.let { ErrorText(it) }
            Button(onClick = retry, enabled = !state.checkingServer && !state.busy) { Text("Check again") }
            TextButton(onClick = { confirming = true }, enabled = !state.checkingServer && !state.busy) {
                Text("Forget this connection")
            }
        }
    }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Forget this connection?") },
            text = { Text("This clears the connection on this phone. To revoke the device session on the server, use Parcelio’s web settings.") },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
            confirmButton = {
                TextButton(onClick = {
                    confirming = false
                    forget()
                }) { Text("Forget") }
            },
        )
    }
}
