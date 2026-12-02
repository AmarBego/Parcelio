package io.github.amarbego.parcelio.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.BuildConfig
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.api.CompatibilityStatus

@Composable
internal fun CompatibilityNotice(
    status: CompatibilityStatus,
    modifier: Modifier = Modifier,
    showUpdateButton: Boolean = false,
) {
    val message = when (status) {
        CompatibilityStatus.Compatible -> return
        CompatibilityStatus.UpdateRecommended -> "Update the Android app to use the latest features from this server."
        CompatibilityStatus.UpdateAndroid -> "Update the Parcelio Android app to connect to this server."
        CompatibilityStatus.UpdateServer -> "Ask your server administrator to update Parcelio, then try again."
        CompatibilityStatus.NoSharedApi -> "The app and server don’t share a compatible API. Check for updates on both."
    }

    Column(modifier) {
        if (status.blocking) ErrorText(message)
        else GroupPanel {
            SupportingText(message, Modifier.padding(14.dp))
            if (showUpdateButton) {
                RowDivider(0.dp)
                UpdateAppButton()
            }
        }
    }
}

@Composable
internal fun VersionInfo(state: AppState) {
    GroupPanel("App & server") {
        UpdateAppButton("Android app ${BuildConfig.VERSION_NAME}")
        RowDivider()
        PreferenceRow(R.drawable.ic_server_stack, "Parcelio server", state.compatibility?.serverVersion ?: "Version not reported")
    }
}

@Composable
internal fun CompatibilityProblemScreen(state: AppState, retry: () -> Unit, forget: () -> Unit) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    ConnectionLayout {
        PageHeading("Connection needs an update", "Your connection is still saved.")
        CompatibilityNotice(state.compatibilityStatus)
        VersionInfo(state)
        state.connectionError?.let { ErrorText(it) }
        SuggestedButton("Check again", retry, enabled = !state.checkingServer && !state.busy)
        TextButton(onClick = { confirming = true }, enabled = !state.checkingServer && !state.busy) {
            Text("Forget this connection")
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
