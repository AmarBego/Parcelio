package io.github.amarbego.parcelio.ui

import android.Manifest
import android.app.ActivityManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.text.format.DateUtils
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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.notifications.AlertCheck
import io.github.amarbego.parcelio.notifications.Distributor
import io.github.amarbego.parcelio.notifications.PushPhase
import io.github.amarbego.parcelio.notifications.PushPreference
import io.github.amarbego.parcelio.notifications.canPostShipmentNotifications

@Composable
internal fun PushSettings(state: AppState, model: MainViewModel) {
    val context = LocalContext.current
    val browser = LocalUriHandler.current
    val preference by model.pushSettings.collectAsStateWithLifecycle(initialValue = null)
    val background by model.backgroundAlertSettings.collectAsStateWithLifecycle(initialValue = null)
    val registered = preference?.phase == PushPhase.Enabled && state.account?.pushRegistered == true
    var distributors by remember { mutableStateOf(model.distributors()) }
    var pendingDistributor by rememberSaveable { mutableStateOf<String?>(null) }
    var pendingBackground by rememberSaveable { mutableStateOf(false) }
    var permissionGranted by remember { mutableStateOf(context.canPostShipmentNotifications()) }
    val activity = context.getSystemService(ActivityManager::class.java)
    var backgroundRestricted by remember {
        mutableStateOf(Build.VERSION.SDK_INT >= 28 && activity.isBackgroundRestricted)
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        permissionGranted = context.canPostShipmentNotifications()
        if (granted) {
            if (pendingBackground) model.enableBackgroundAlerts()
            else pendingDistributor?.let(model::enableNotifications)
        }
        pendingBackground = false
        pendingDistributor = null
    }

    LifecycleResumeEffect(Unit) {
        model.reloadAccount()
        distributors = model.distributors()
        permissionGranted = context.canPostShipmentNotifications()
        backgroundRestricted = Build.VERSION.SDK_INT >= 28 && activity.isBackgroundRestricted
        onPauseOrDispose {}
    }

    LaunchedEffect(preference?.phase) {
        if (preference?.phase == PushPhase.Enabled) model.reloadAccount()
    }

    HorizontalDivider()
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Shipment notifications", style = MaterialTheme.typography.titleMedium)
        TextButton(onClick = { state.origin?.let { browser.openUri(it + "settings/notifications") } }) {
            Text("Choose which alerts to receive")
        }

        if (preference == null) {
            Text("Background checks", style = MaterialTheme.typography.titleSmall)
            Text("Checks for alerts even when Parcelio isn’t open. Android may delay checks beyond 15 minutes.")
            val active = background
            if (active != null) {
                when {
                    !permissionGranted -> Text("Android has blocked notifications for Parcelio.")
                    active.check == AlertCheck.ServerUpdate ||
                        (state.compatibility != null && !state.serverSupportsBackgroundAlerts) ->
                        Text("Update your Parcelio server to use background checks.")
                    active.check == AlertCheck.SignIn -> {
                        Text("Your access gateway is blocking background checks.")
                        TextButton(onClick = model::signInToGateway, enabled = !state.busy) {
                            Text("Sign in to access gateway")
                        }
                    }
                    active.check == AlertCheck.Reconnect -> {
                        Text("This device’s Parcelio session ended.")
                        TextButton(onClick = model::reloadShipments, enabled = !state.busy) {
                            Text("Check server connection")
                        }
                    }
                    active.check == AlertCheck.Unreachable -> Text("The last check couldn’t reach your server.")
                    active.check == AlertCheck.Failed -> Text("The last check couldn’t read alerts.")
                    active.lastCheckedAt > 0 ->
                        Text("Last successful check ${DateUtils.getRelativeTimeSpanString(active.lastCheckedAt)}")
                }
                if (backgroundRestricted) {
                    Text("Android has restricted background activity for Parcelio.")
                    TextButton(onClick = {
                        context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                            .setData(Uri.fromParts("package", context.packageName, null)))
                    }) { Text("Open Android app settings") }
                }
                val lastAutomatic = active.lastScheduledAt
                if (lastAutomatic == null) {
                    Text("Waiting for Android to run the first automatic check.")
                } else {
                    val result = when (active.scheduledCheck) {
                        AlertCheck.Ready -> "successful"
                        AlertCheck.SignIn -> "gateway sign-in needed"
                        AlertCheck.Reconnect -> "device session ended"
                        AlertCheck.ServerUpdate -> "server update needed"
                        AlertCheck.Unreachable -> "server unavailable"
                        else -> "failed"
                    }
                    Text("Last automatic check ${DateUtils.getRelativeTimeSpanString(lastAutomatic)} · $result")
                }
                TextButton(onClick = model::checkBackgroundAlerts, enabled = !state.busy && permissionGranted) {
                    Text("Check now")
                }
                TextButton(onClick = model::disableBackgroundAlerts, enabled = !state.busy) {
                    Text("Turn off background checks")
                }
            } else if (state.serverSupportsBackgroundAlerts) {
                OutlinedButton(
                    enabled = !state.busy && !state.checkingServer,
                    onClick = {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            pendingBackground = true
                            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                        } else {
                            model.enableBackgroundAlerts()
                        }
                    },
                ) { Text("Enable background checks") }
            } else if (!state.checkingServer) {
                Text("Update your Parcelio server to use background checks.")
            }
        }

        if (background == null) {
            UnifiedPushSettings(state, preference, registered, permissionGranted, distributors, model, onSelect = { distributor ->
                if (Build.VERSION.SDK_INT >= 33 &&
                    context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) {
                    pendingDistributor = distributor
                    permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else {
                    model.enableNotifications(distributor)
                }
            })
        }

        if (!permissionGranted && (preference != null || background != null)) {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
            }) { Text("Open Android notification settings") }
        }
    }
    HorizontalDivider()
}

@Composable
private fun UnifiedPushSettings(
    state: AppState,
    preference: PushPreference?,
    registered: Boolean,
    permissionGranted: Boolean,
    distributors: List<Distributor>,
    model: MainViewModel,
    onSelect: (String) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("UnifiedPush", style = MaterialTheme.typography.titleSmall)
        when {
            !state.serverSupportsPush -> Text("Update the Parcelio server to use UnifiedPush.")
            state.account == null -> Text("Notification availability is checked when Parcelio connects.")
            state.account.pushPublicKey == null -> Text("UnifiedPush requires Web Push on your Parcelio server.")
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
                    onClick = { onSelect(distributor.id) },
                ) { Text("Use ${distributor.name}") }
            }
        }

        if (preference?.phase == PushPhase.NeedsSignIn) {
            TextButton(onClick = model::signInToGateway, enabled = !state.busy) { Text("Sign in to access gateway") }
        }

        if (preference != null) {
            TextButton(onClick = model::disableNotifications, enabled = !state.busy) { Text("Turn off UnifiedPush") }
        }
    }
}
