package io.github.amarbego.parcelio.ui

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.notifications.PushPhase

@Composable
internal fun PushSettings(state: AppState, model: MainViewModel) {
    val context = LocalContext.current
    val preference by model.pushSettings.collectAsStateWithLifecycle(initialValue = null)
    val registered = preference?.phase == PushPhase.Enabled && state.account?.pushRegistered == true
    val notificationManager = context.getSystemService(NotificationManager::class.java)
    var distributors by remember { mutableStateOf(model.distributors()) }
    var pendingDistributor by rememberSaveable { mutableStateOf<String?>(null) }
    var permissionGranted by remember { mutableStateOf(notificationManager.areNotificationsEnabled()) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        permissionGranted = granted
        if (granted) pendingDistributor?.let(model::enableNotifications)
        pendingDistributor = null
    }

    LifecycleResumeEffect(Unit) {
        model.reloadAccount()
        distributors = model.distributors()
        permissionGranted = notificationManager.areNotificationsEnabled()
        onPauseOrDispose {}
    }

    LaunchedEffect(preference?.phase) {
        if (preference?.phase == PushPhase.Enabled) model.reloadAccount()
    }

    HorizontalDivider()
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Shipment notifications", style = MaterialTheme.typography.titleMedium)

        when {
            !state.serverSupportsPush -> Text("Update the Parcelio server to enable Android shipment notifications.")
            state.account == null -> Text("Notification availability is checked when Parcelio connects.")
            state.account.pushPublicKey == null -> Text("Enable Web Push on your Parcelio server to receive alerts.")
            !permissionGranted && preference != null -> Text("Android has blocked notifications for Parcelio.")
            preference?.phase == PushPhase.Connecting -> Text("Waiting for the UnifiedPush distributor.")
            registered -> Text("Notifications are enabled on this device.")
            preference?.phase == PushPhase.Enabled ->
                Text("Your server no longer has this device’s notification registration. Reconnect the distributor.")
            preference?.phase == PushPhase.DistributorUnavailable -> Text("The distributor couldn’t register. Try again.")
            preference?.phase == PushPhase.ServerRejected ->
                Text("Parcelio couldn’t register this distributor. Check the server’s allowed push hosts and try again.")
            preference?.phase == PushPhase.NeedsSignIn -> Text("Sign in to your access gateway, then retry registration.")
            distributors.isEmpty() -> Text("Install a UnifiedPush distributor such as ntfy or NextPush to receive alerts.")
        }

        if (state.serverSupportsPush && state.account?.pushPublicKey != null && !registered) {
            for (distributor in distributors) {
                OutlinedButton(
                    enabled = !state.busy,
                    onClick = {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            pendingDistributor = distributor.id
                            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                        } else {
                            model.enableNotifications(distributor.id)
                        }
                    },
                ) { Text("Use ${distributor.name}") }
            }
        }

        if (!permissionGranted && preference != null) {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
            }) { Text("Open Android notification settings") }
        }

        if (preference?.phase == PushPhase.NeedsSignIn) {
            TextButton(onClick = model::signInToGateway, enabled = !state.busy) { Text("Sign in to access gateway") }
        }

        if (preference != null) {
            TextButton(onClick = model::disableNotifications, enabled = !state.busy) { Text("Turn off notifications") }
        }
    }
    HorizontalDivider()
}
