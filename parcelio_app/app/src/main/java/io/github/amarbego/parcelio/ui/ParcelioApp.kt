package io.github.amarbego.parcelio.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.api.ShipmentSection
import io.github.amarbego.parcelio.ui.shipments.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
internal fun ParcelioApp(state: AppState, model: MainViewModel) {
    var offline by androidx.compose.runtime.saveable.rememberSaveable(state.connected) { mutableStateOf(false) }
    LaunchedEffect(state.pickups) {
        val expiry = state.pickups.minOfOrNull { it.expiresAt } ?: return@LaunchedEffect
        delay((expiry - System.currentTimeMillis()).coerceAtLeast(1))
        model.prunePickups()
    }
    state.receiptError?.let { error ->
        AlertDialog(onDismissRequest = model::clearReceiptError, text = { Text(error) },
            confirmButton = { TextButton(onClick = model::clearReceiptError) { Text("OK") } })
    }
    BackHandler(offline) { offline = false }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        when {
            state.starting -> Unit
            offline && state.connected -> SavedPickups(state.pickups, model::removePickup) { offline = false }
            state.gatewaySignInRequired -> GatewaySignInScreen(state, model::signInToGateway, model::disconnect) { offline = true }
            state.connected && state.compatibilityStatus.blocking ->
                CompatibilityProblemScreen(state, model::reloadShipments, model::forgetIncompatibleConnection)
            state.connected -> key(state.origin) { ConnectedApp(state, model) { offline = true } }
            else -> ConnectionScreen(state, model::connect, model::openPairingBrowser)
        }
    }
}

@Composable
private fun ConnectedApp(state: AppState, model: MainViewModel, openPickups: () -> Unit) {
    val nav = rememberNavController()
    val entry by nav.currentBackStackEntryAsState()
    val route = entry?.destination?.route ?: "shipments"
    val atInbox = route == "shipments"
    val atRoot = atInbox || route == "settings"
    val latest = rememberUpdatedState(state)
    LaunchedEffect(state.checkingServer, route) { if (!state.checkingServer) model.reloadWork() }
    val snackbar = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()

    LaunchedEffect(nav, model) {
        model.requestedShipments.collect { id -> nav.navigate(if (id == 0L) "follow-ups" else "shipment/$id") { launchSingleTop = true } }
    }
    LaunchedEffect(nav, model) {
        model.receiptDraft.collect { draft ->
            if (draft != null) nav.navigate("attach-receipt") { launchSingleTop = true }
        }
    }
    LaunchedEffect(nav, model) {
        model.sharedNumbers.collect { candidates ->
            if (candidates != null) {
                model.clearAddError()
                nav.navigate("add")
                nav.currentBackStackEntry?.savedStateHandle?.set("shared_numbers", candidates)
                model.sharedDraftOpened()
            }
        }
    }
    BackHandler(atInbox && state.section != ShipmentSection.Active) { model.selectSection(ShipmentSection.Active) }
    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            HeaderBar(backLabel = when {
                atRoot -> null
                route == "notifications" -> "Settings"
                else -> state.section.label
            }, hasInboxActions = atInbox, onBack = { nav.popBackStack() }) {
                if (atInbox) {
                    ReloadAction("Reload shipments", state.loadingShipments, model::reloadShipments)
                    SuggestedButton("Add parcel", {
                        model.clearAddError()
                        nav.navigate("add") { launchSingleTop = true }
                    }, icon = R.drawable.ic_plus)
                } else if (route == "shipment/{id}") {
                    val id = entry?.arguments?.getLong("id")
                    if (id != null) ReloadAction("Reload parcel details", state.loadingDetail || state.checkingServer) {
                        model.loadDetail(id)
                    }
                }
            }
        },
        bottomBar = {
            if (atRoot && WindowInsets.ime.getBottom(LocalDensity.current) == 0) TabBar(if (atInbox) state.section else null, onSection = {
                model.selectSection(it)
                if (!atInbox) nav.popBackStack("shipments", inclusive = false)
            }, onSettings = { if (atInbox) nav.navigate("settings") { launchSingleTop = true } })
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding(),
            contentAlignment = Alignment.TopCenter) {
            NavHost(
                nav, startDestination = "shipments", modifier = Modifier.widthIn(max = 640.dp).fillMaxSize(),
                enterTransition = { EnterTransition.None }, exitTransition = { ExitTransition.None },
                popEnterTransition = { EnterTransition.None }, popExitTransition = { ExitTransition.None },
            ) {
                composable("shipments") {
                    val current by latest
                    val sections = rememberSaveableStateHolder()
                    Column {
                        CompatibilityNotice(current.compatibilityStatus, Modifier.padding(18.dp), showUpdateButton = true)
                        val draft by model.receiptDraft.collectAsState()
                        if (draft != null) TextButton(onClick = { nav.navigate("attach-receipt") }) { Text("Attach shared receipt") }
                        if (current.pickups.isNotEmpty()) TextButton(onClick = openPickups) { Text("Saved pickup codes (${current.pickups.size})") }
                        if (current.section == ShipmentSection.Active && current.compatibility?.supports("household_follow_ups") == true) {
                            TextButton(onClick = { nav.navigate("follow-ups") }) {
                                Text(if (current.work.entries.isEmpty()) "Order follow-ups" else "Follow-ups (${current.work.entries.size})")
                            }
                        }
                        sections.SaveableStateProvider(current.section.name) {
                            ShipmentList(current, model::reloadShipments) { nav.navigate("shipment/$it") { launchSingleTop = true } }
                        }
                    }
                }
                composable("shipment/{id}", arguments = listOf(navArgument("id") { type = NavType.LongType })) { destination ->
                    val id = requireNotNull(destination.arguments).getLong("id")
                    ShipmentDetailRoute(id, latest.value, model) { message ->
                        if (nav.currentBackStackEntry == destination) {
                            scope.launch {
                                snackbar.currentSnackbarData?.dismiss()
                                snackbar.showSnackbar(message)
                            }
                        }
                    }
                }
                composable("add") { destination ->
                    val current by latest
                    val shared = destination.savedStateHandle.get<ArrayList<String>>("shared_numbers")
                    ShipmentForm(current.busy, !current.checkingServer, current.addError, model::clearAddError, shared,
                        if (current.compatibility?.supports("parcel_lookup") == true) model::lookupShared else null,
                        { id -> nav.navigate("shipment/$id") }, current.compatibility?.supports("split_orders") == true) { draft ->
                        model.addShipment(draft) { id ->
                            if (nav.currentBackStackEntry == destination) {
                                nav.navigate("shipment/$id") { popUpTo("add") { inclusive = true } }
                            }
                        }
                    }
                }
                composable("attach-receipt") {
                    val draft by model.receiptDraft.collectAsState()
                    ReceiptForm(latest.value, model, draft, back = { nav.popBackStack() },
                        open = { id -> nav.navigate("shipment/$id") { popUpTo("attach-receipt") { inclusive = true }; launchSingleTop = true } },
                        notify = { message -> scope.launch { snackbar.showSnackbar(message) } })
                }
                composable("follow-ups") { FollowUpPage(latest.value, model) { id -> nav.navigate("shipment/$id") } }
                composable("settings") {
                    SettingsScreen(latest.value, model) { nav.navigate("notifications") { launchSingleTop = true } }
                }
                composable("notifications") { PushSettings(latest.value, model) }
            }
        }
    }
}

@Composable
private fun HeaderBar(
    backLabel: String?,
    hasInboxActions: Boolean,
    onBack: () -> Unit,
    actions: @Composable RowScope.() -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val sides = WindowInsetsSides.Top + WindowInsetsSides.Horizontal
    Column(Modifier.fillMaxWidth().background(colors.surfaceContainerLow).windowInsetsPadding(WindowInsets.safeDrawing.only(sides))) {
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val compact = hasInboxActions && maxWidth < 278.dp * LocalDensity.current.fontScale
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = if (backLabel == null) 16.dp else 6.dp, end = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (backLabel == null) {
                    Brand(showName = !compact)
                } else {
                    Row(
                        Modifier.clickable(role = Role.Button, onClickLabel = "Go back", onClick = onBack)
                            .heightIn(min = 48.dp).padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Glyph(R.drawable.ic_arrow_left, 20.dp)
                        Text(backLabel, style = MaterialTheme.typography.titleMedium)
                    }
                }
                Spacer(Modifier.weight(1f))
                actions()
            }
        }
        HorizontalDivider(thickness = Dp.Hairline, color = colors.outlineVariant)
    }
}

@Composable
private fun ReloadAction(label: String, loading: Boolean, onClick: () -> Unit) {
    var showProgress by remember(loading) { mutableStateOf(false) }
    LaunchedEffect(loading) {
        if (loading) {
            delay(350)
            showProgress = true
        }
    }
    if (showProgress) {
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    } else IconAction(R.drawable.ic_arrow_path, label, enabled = !loading, onClick = onClick)
}

private val tabs = listOf(
    ShipmentSection.Active to R.drawable.ic_inbox,
    ShipmentSection.Delivered to R.drawable.ic_check_circle,
    ShipmentSection.Archived to R.drawable.ic_archive_box,
    null to R.drawable.ic_cog_6_tooth,
)

@Composable
private fun TabBar(section: ShipmentSection?, onSection: (ShipmentSection) -> Unit, onSettings: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val sides = WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal
    Column(Modifier.fillMaxWidth().background(colors.surfaceContainerLow)) {
        HorizontalDivider(thickness = Dp.Hairline, color = colors.outlineVariant)
        BoxWithConstraints(Modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.safeDrawing.only(sides))) {
            val twoRows = maxWidth < 250.dp * LocalDensity.current.fontScale
            Column(Modifier.selectableGroup()) {
                val groups = if (twoRows) tabs.chunked(2) else listOf(tabs)
                for (group in groups) {
                    Row(Modifier.fillMaxWidth()) {
                        for ((tab, icon) in group) {
                            Tab(tab?.label ?: "Settings", icon, section == tab, inline = twoRows) {
                                if (tab == null) onSettings() else onSection(tab)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun RowScope.Tab(label: String, icon: Int, selected: Boolean, inline: Boolean, onClick: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val ink = if (selected) colors.primary else colors.onSurfaceVariant
    val weight = if (selected) FontWeight.Bold else FontWeight.Medium
    val modifier = Modifier.weight(1f).selectable(selected, role = Role.Tab, onClick = onClick)
    if (inline) {
        Row(
            modifier.heightIn(min = 48.dp).padding(horizontal = 5.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
        ) {
            Glyph(icon, 20.dp, ink)
            Text(label, color = ink, style = MaterialTheme.typography.labelMedium, fontWeight = weight)
        }
    } else {
        Box(modifier, contentAlignment = Alignment.TopCenter) {
            if (selected) Spacer(Modifier.width(32.dp).height(3.dp)
                .background(ink, RoundedCornerShape(bottomStart = 2.dp, bottomEnd = 2.dp)))
            Column(
                Modifier.heightIn(min = 62.dp).padding(horizontal = 2.dp, vertical = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
            ) {
                Glyph(icon, 22.dp, ink)
                Text(label, color = ink, style = MaterialTheme.typography.labelMedium, textAlign = TextAlign.Center, fontWeight = weight)
            }
        }
    }
}
