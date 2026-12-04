package io.github.amarbego.parcelio.ui

import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalUriHandler
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.notifications.PushPhase

@Composable
internal fun SettingsScreen(state: AppState, model: MainViewModel, openNotifications: () -> Unit) {
    val browser = LocalUriHandler.current
    val notifications by model.notificationSettings.collectAsStateWithLifecycle()
    var confirmDisconnect by rememberSaveable { mutableStateOf(false) }
    LifecycleResumeEffect(Unit) {
        model.reloadAccount()
        onPauseOrDispose {}
    }
    PageColumn {
        PageHeading("Settings")
        GroupPanel("Account") {
            PreferenceRow(R.drawable.ic_link, state.account?.displayName?.takeIf { it.isNotBlank() } ?: "Connected account",
                state.origin?.trimEnd('/'))
            RowDivider()
            PreferenceRow(R.drawable.ic_shield_check, "Manage devices", "View or revoke paired devices in your browser",
                onClick = { state.origin?.let { browser.openUri(it + "settings/devices") } }, endIcon = R.drawable.ic_arrow_top_right_on_square)
        }
        GroupPanel("Preferences") {
            val mode = notifications?.let {
                when {
                    it.background != null -> "Background checks"
                    it.push?.phase == PushPhase.Enabled -> "UnifiedPush"
                    it.push != null -> "UnifiedPush setup"
                    else -> "Off on this device"
                }
            }
            PreferenceRow(R.drawable.ic_bell, "Shipment notifications", mode, onClick = openNotifications)
            if (state.account?.accentColor != null) {
                RowDivider()
                PreferenceRow(R.drawable.ic_swatch, "Accent color", "Change your account accent in Parcelio.",
                    onClick = { state.origin?.let { browser.openUri(it + "settings/appearance") } },
                    endIcon = R.drawable.ic_arrow_top_right_on_square)
            }
        }
        VersionInfo(state)
        CompatibilityNotice(state.compatibilityStatus)
        GroupPanel {
            PreferenceRow(R.drawable.ic_arrow_right_on_rectangle, "Disconnect this device", onClick = { confirmDisconnect = true },
                enabled = !state.busy, destructive = true)
        }
        ConnectionFeedback(state)
    }
    if (confirmDisconnect) {
        AlertDialog(
            onDismissRequest = { confirmDisconnect = false },
            title = { Text("Disconnect this device?") },
            text = { Text("This removes the account from this device. If the server is reachable, it also revokes the device session.") },
            dismissButton = { TextButton(onClick = { confirmDisconnect = false }) { Text("Cancel") } },
            confirmButton = { TextButton(onClick = {
                confirmDisconnect = false
                model.disconnect()
            }) { Text("Disconnect", color = MaterialTheme.colorScheme.error) } },
        )
    }
}
