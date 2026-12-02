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
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.notifications.*

@Composable
internal fun PushSettings(state: AppState, model: MainViewModel) {
    val context = LocalContext.current
    val browser = LocalUriHandler.current
    val settings by model.notificationSettings.collectAsStateWithLifecycle()
    val push = settings?.push
    val background = settings?.background
    var expandPush by rememberSaveable { mutableStateOf(false) }
    var distributors by remember { mutableStateOf(model.distributors()) }
    var pendingDistributor by rememberSaveable { mutableStateOf<String?>(null) }
    var askedPermission by rememberSaveable { mutableStateOf(false) }
    var allowed by remember { mutableStateOf(context.canPostShipmentNotifications()) }
    val activity = context.getSystemService(ActivityManager::class.java)
    var restricted by remember { mutableStateOf(false) }

    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        allowed = context.canPostShipmentNotifications()
        if (granted) {
            val distributor = pendingDistributor
            if (distributor == null) model.enableBackgroundAlerts() else model.enableNotifications(distributor)
        }
        pendingDistributor = null
    }
    val enable: (String?) -> Unit = { distributor ->
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            pendingDistributor = distributor
            askedPermission = true
            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else if (distributor == null) model.enableBackgroundAlerts() else model.enableNotifications(distributor)
    }
    LifecycleResumeEffect(Unit) {
        model.reloadAccount()
        distributors = model.distributors()
        allowed = context.canPostShipmentNotifications()
        restricted = Build.VERSION.SDK_INT >= 28 && activity.isBackgroundRestricted
        onPauseOrDispose {}
    }
    LaunchedEffect(push?.phase) { if (push?.phase == PushPhase.Enabled) model.reloadAccount() }

    PageColumn {
        PageHeading("Shipment notifications")
        if (!allowed && (askedPermission || push != null || background != null)) {
            GroupPanel {
                PreferenceRow(R.drawable.ic_bell, "Allow Android notifications", "Android has blocked alerts for Parcelio.",
                    onClick = {
                        context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
                    }, endIcon = R.drawable.ic_arrow_top_right_on_square)
            }
        }
        when {
            settings == null -> SupportingText("Loading notification settings…")
            background != null -> {
                GroupPanel("Background checks") {
                    val scheduled = background.lastScheduledAt
                    val lastRun = if (scheduled == null) "Waiting for Android to run the first automatic check."
                        else "${relative(scheduled)} · ${checkLabel(background.scheduledCheck)}"
                    PreferenceRow(R.drawable.ic_clock, "Last automatic check", lastRun)
                    RowDivider()
                    val latest = when {
                        background.check == AlertCheck.Ready && background.lastCheckedAt > 0 ->
                            "Last successful check ${relative(background.lastCheckedAt)}"
                        background.check == AlertCheck.Ready -> "Waiting for the first successful check."
                        else -> checkLabel(background.check).replaceFirstChar(Char::uppercase)
                    }
                    PreferenceRow(R.drawable.ic_arrow_path, "Check now", latest, onClick = model::checkBackgroundAlerts,
                        enabled = !state.busy && allowed)
                    if (background.check == AlertCheck.SignIn || background.check == AlertCheck.Reconnect) {
                        RowDivider()
                        if (background.check == AlertCheck.SignIn) {
                            PreferenceRow(R.drawable.ic_link, "Sign in to access gateway", onClick = model::signInToGateway, enabled = !state.busy)
                        } else {
                            PreferenceRow(R.drawable.ic_link, "Check server connection", onClick = model::reloadShipments, enabled = !state.busy)
                        }
                    }
                    if (state.compatibility != null && !state.serverSupportsBackgroundAlerts && background.check != AlertCheck.ServerUpdate) {
                        SupportingText("Update your Parcelio server to use background checks.", Modifier.padding(16.dp))
                    }
                    if (restricted) {
                        RowDivider()
                        PreferenceRow(R.drawable.ic_cog_6_tooth, "Open Android app settings", "Android is restricting background activity.",
                            onClick = { context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.fromParts("package", context.packageName, null))) },
                            endIcon = R.drawable.ic_arrow_top_right_on_square)
                    }
                    RowDivider()
                    PreferenceRow(R.drawable.ic_bell, "Turn off background checks", onClick = model::disableBackgroundAlerts, enabled = !state.busy)
                }
            }
            push != null -> GroupPanel("UnifiedPush") {
                UnifiedPushOptions(state, push, distributors, model, enable)
            }
            else -> GroupPanel("Delivery method") {
                val available = state.serverSupportsBackgroundAlerts
                val detail = when {
                    available -> "Android checks for alerts about every 15 minutes. Checks may be delayed while idle."
                    state.checkingServer -> "Checking server support…"
                    else -> "Update your Parcelio server to use background checks."
                }
                PreferenceRow(R.drawable.ic_clock, if (available) "Enable background checks" else "Background checks", detail,
                    onClick = if (available) { { enable(null) } } else null, enabled = !state.busy && !state.checkingServer)
                RowDivider()
                PreferenceRow(R.drawable.ic_signal, "UnifiedPush", "Receive alerts through a distributor on this device.",
                    onClick = { expandPush = !expandPush }, endIcon = if (expandPush) R.drawable.ic_chevron_up else R.drawable.ic_chevron_down)
                if (expandPush) {
                    RowDivider()
                    UnifiedPushOptions(state, null, distributors, model, enable)
                }
            }
        }
        GroupPanel("Alert preferences") {
            PreferenceRow(R.drawable.ic_bell, "Choose which alerts to receive", "Manage delivery, delay and tracking alerts in your browser.",
                onClick = { state.origin?.let { browser.openUri(it + "settings/notifications") } },
                endIcon = R.drawable.ic_arrow_top_right_on_square)
        }
        ConnectionFeedback(state)
    }
}

private fun relative(millis: Long) = DateUtils.getRelativeTimeSpanString(millis).toString()

private fun checkLabel(check: AlertCheck?): String = when (check) {
    AlertCheck.Ready -> "successful"
    AlertCheck.SignIn -> "gateway sign-in needed"
    AlertCheck.Reconnect -> "device session ended"
    AlertCheck.ServerUpdate -> "server update needed"
    AlertCheck.Unreachable -> "server unreachable"
    else -> "check failed"
}

@Composable
private fun UnifiedPushOptions(
    state: AppState,
    push: PushPreference?,
    distributors: List<Distributor>,
    model: MainViewModel,
    enable: (String?) -> Unit,
) {
    val registered = push?.phase == PushPhase.Enabled && state.account?.pushRegistered == true
    val status = when {
        !state.serverSupportsPush -> "Update the Parcelio server to use UnifiedPush."
        state.account == null -> "Notification availability is checked when Parcelio connects."
        state.account.pushPublicKey == null -> "Enable Web Push on your Parcelio server to use a distributor."
        push?.phase == PushPhase.Connecting -> "Waiting for the UnifiedPush distributor."
        registered -> "Notifications are enabled on this device."
        push?.phase == PushPhase.Enabled -> "Your server no longer has this registration. Reconnect the distributor."
        push?.phase == PushPhase.DistributorUnavailable -> "The distributor couldn’t register. Try again."
        push?.phase == PushPhase.ServerRejected -> "The server rejected this distributor. Check the allowed push hosts."
        push?.phase == PushPhase.NeedsSignIn -> "Sign in to your access gateway, then retry registration."
        distributors.isEmpty() -> "Install a UnifiedPush distributor such as ntfy or NextPush to receive alerts."
        else -> "Choose a distributor."
    }
    SupportingText(status, Modifier.padding(16.dp))
    if (state.serverSupportsPush && state.account?.pushPublicKey != null && !registered) {
        distributors.forEach {
            RowDivider()
            PreferenceRow(R.drawable.ic_signal, "Use ${it.name}", onClick = { enable(it.id) }, enabled = !state.busy)
        }
    }
    if (push?.phase == PushPhase.NeedsSignIn) {
        RowDivider()
        PreferenceRow(R.drawable.ic_link, "Sign in to access gateway", onClick = model::signInToGateway, enabled = !state.busy)
    }
    if (push != null) {
        RowDivider()
        PreferenceRow(R.drawable.ic_bell, "Turn off UnifiedPush", onClick = model::disableNotifications, enabled = !state.busy)
    }
}
