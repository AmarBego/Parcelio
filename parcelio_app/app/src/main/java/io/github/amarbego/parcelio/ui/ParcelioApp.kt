package io.github.amarbego.parcelio.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.ui.shipments.ShipmentDetailScreen
import io.github.amarbego.parcelio.ui.shipments.ShipmentForm
import io.github.amarbego.parcelio.ui.shipments.ShipmentList
import kotlinx.coroutines.launch

@Composable
internal fun ParcelioApp(state: AppState, model: MainViewModel) {
    when {
        state.starting -> Scaffold { padding ->
            Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }
        }
        state.gatewaySignInRequired -> GatewaySignInScreen(state, model::signInToGateway)
        state.connected && state.compatibilityStatus.blocking ->
            CompatibilityProblemScreen(state, model::reloadShipments, model::forgetIncompatibleConnection)
        state.connected -> key(state.origin) { ConnectedApp(state, model) }
        else -> ConnectionScreen(state, model::connect)
    }
}

@Composable
private fun GatewaySignInScreen(state: AppState, signIn: () -> Unit) {
    Scaffold { padding ->
        Column(Modifier.padding(padding).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            Brand()
            Text("Sign in to Cloudflare Access", style = MaterialTheme.typography.headlineSmall)
            Text("Your server requires a new access session.")
            Button(onClick = signIn, enabled = !state.busy) { Text("Continue in browser") }
            ConnectionFeedback(state)
        }
    }
}

@Composable
private fun ConnectionScreen(state: AppState, connect: (String) -> Unit) {
    var address by rememberSaveable { mutableStateOf(state.origin.orEmpty().trimEnd('/')) }
    Scaffold { padding ->
        Box(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(24.dp),
            contentAlignment = Alignment.TopCenter,
        ) {
            Column(
                Modifier.widthIn(max = 440.dp).fillMaxWidth().padding(top = 42.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                Brand()
                Text("Connect to your server", style = MaterialTheme.typography.headlineMedium)
                Text(
                    "Enter the HTTPS address of your Parcelio instance.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedTextField(
                    value = address,
                    onValueChange = { address = it },
                    label = { Text("Server address") },
                    placeholder = { Text("parcelio.example.com") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
                if (state.compatibilityStatus.blocking) {
                    CompatibilityNotice(state.compatibilityStatus)
                    VersionInfo(state)
                }
                ConnectionFeedback(state)
                Button(
                    onClick = { connect(address) },
                    enabled = address.isNotBlank() && !state.busy,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(if (state.waitingForBrowser) "Open a new pairing request" else "Continue in browser")
                }
                if (state.waitingForBrowser) Text("Approve the connection in your browser, then open the app from that page.")
                if (state.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ConnectedApp(state: AppState, model: MainViewModel) {
    val nav = rememberNavController()
    val snackbar = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()

    LaunchedEffect(nav, model) {
        model.requestedShipments.collect { id -> nav.navigate("shipment/$id") { launchSingleTop = true } }
    }

    NavHost(nav, startDestination = "shipments") {
        composable("shipments") {
            Scaffold(
                topBar = {
                    TopAppBar(
                        title = { Brand() },
                        actions = { TextButton(onClick = { nav.navigate("settings") }) { Text("Settings") } },
                    )
                },
            ) { padding ->
                Column(Modifier.padding(padding)) {
                    CompatibilityNotice(
                        state.compatibilityStatus, Modifier.padding(horizontal = 20.dp), showUpdateButton = true,
                    )
                    ShipmentList(state, model::selectSection, model::reloadShipments, { nav.navigate("add") },
                        { nav.navigate("shipment/$it") })
                }
            }
        }
        composable("shipment/{id}", arguments = listOf(navArgument("id") { type = NavType.LongType })) { route ->
            val id = requireNotNull(route.arguments).getLong("id")
            LaunchedEffect(id, state.checkingServer) {
                if (!state.checkingServer) model.loadDetail(id)
            }
            Scaffold(topBar = { ScreenBar("Shipment") { nav.popBackStack() } },
                snackbarHost = { SnackbarHost(snackbar) }) { padding ->
                ShipmentDetailScreen(
                    state.detail?.takeIf { it.parcel.id == id },
                    state.loadingDetail,
                    state.detailError,
                    onLoad = { model.loadDetail(id) },
                    onRefresh = {
                        model.requestRefresh(id) { scope.launch { snackbar.showSnackbar("Tracking refresh queued") } }
                    },
                    modifier = Modifier.padding(padding),
                )
            }
        }
        composable("add") {
            Scaffold(topBar = { ScreenBar("Add shipment") { nav.popBackStack() } }) { padding ->
                ShipmentForm(state.busy, state.addError, Modifier.padding(padding)) { draft ->
                    model.addShipment(draft) { id ->
                        nav.popBackStack()
                        nav.navigate("shipment/$id")
                    }
                }
            }
        }
        composable("settings") {
            Scaffold(topBar = { ScreenBar("Settings") { nav.popBackStack() } }) { padding ->
                val uriHandler = LocalUriHandler.current
                Column(
                    Modifier.fillMaxWidth().padding(padding).verticalScroll(rememberScrollState()).padding(24.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Text("Connected account", style = MaterialTheme.typography.titleLarge)
                    state.account?.displayName?.let { Text(it, fontWeight = FontWeight.Medium) }
                    state.origin?.let { Text(it.trimEnd('/'), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    VersionInfo(state)
                    CompatibilityNotice(state.compatibilityStatus)
                    TextButton(onClick = { state.origin?.let { uriHandler.openUri(it + "settings/devices") } }) {
                        Text("Manage devices in browser")
                    }
                    PushSettings(state, model)
                    Button(onClick = model::disconnect, enabled = !state.busy) { Text("Disconnect this device") }
                    state.connectionError?.let { ErrorText(it) }
                }
            }
        }
    }
}

@Composable
private fun Brand() {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
        Image(painterResource(R.drawable.parcelio), contentDescription = null, modifier = Modifier.size(36.dp))
        Text("Parcelio", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ScreenBar(title: String, goBack: () -> Unit) {
    TopAppBar(title = { Text(title) }, navigationIcon = { TextButton(onClick = goBack) { Text("Back") } })
}

@Composable
internal fun ErrorText(message: String) {
    Text(message, color = MaterialTheme.colorScheme.error)
}
