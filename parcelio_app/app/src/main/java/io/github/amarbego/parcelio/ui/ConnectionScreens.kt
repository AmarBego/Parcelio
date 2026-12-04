package io.github.amarbego.parcelio.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.SetupStep
import io.github.amarbego.parcelio.BuildConfig
import io.github.amarbego.parcelio.api.InstanceUrl

@Composable
internal fun ConnectionLayout(content: @Composable ColumnScope.() -> Unit) {
    Box(Modifier.fillMaxSize().safeDrawingPadding().imePadding(), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 460.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Brand()
            content()
        }
    }
}

@Composable
internal fun ConnectionScreen(state: AppState, connect: (String) -> Unit, openPairing: () -> Unit) {
    var address by rememberSaveable { mutableStateOf(state.origin.orEmpty().trimEnd('/')) }
    var scanError by remember { mutableStateOf(false) }
    val scanner = androidx.activity.compose.rememberLauncherForActivityResult(com.journeyapps.barcodescanner.ScanContract()) { result ->
        val raw = result.contents
        if (raw != null) {
            val url = InstanceUrl.parse(raw, BuildConfig.DEBUG)
            scanError = url == null
            if (url != null) address = url.toString().trimEnd('/')
        }
    }
    LaunchedEffect(state.suggestedOrigin) { state.suggestedOrigin?.let { address = it.trimEnd('/') } }
    val focus = LocalFocusManager.current
    val enabled = address.isNotBlank() && !state.busy
    val sameServer = state.origin != null && InstanceUrl.parse(address, BuildConfig.DEBUG)?.toString() == state.origin
    val approve = sameServer && state.pairingCode != null && state.connectionError == null
    val pair = {
        if (enabled) {
            focus.clearFocus()
            if (approve) openPairing() else connect(address)
        }
    }
    ConnectionLayout {
        PageHeading("Connect to your server", "Use the address where you sign in to Parcelio.")
        GroupPanel {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                OutlinedTextField(address, { address = it }, Modifier.fillMaxWidth(), singleLine = true, enabled = !state.busy,
                    label = { Text("Server address") }, placeholder = { Text("parcelio.example.com") },
                    shape = MaterialTheme.shapes.small,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { pair() }))
                TextButton(onClick = { scanner.launch(com.journeyapps.barcodescanner.ScanOptions()
                    .setDesiredBarcodeFormats(com.journeyapps.barcodescanner.ScanOptions.QR_CODE)
                    .setPrompt("Scan the address shown in Parcelio Settings").setBeepEnabled(false)) }, enabled = !state.busy) { Text("Scan server address") }
                if (scanError) ErrorText("This code doesn’t contain a Parcelio server address.")
                val label = when {
                    state.busy -> "${state.setupStep.title}…"
                    sameServer && state.connectionError != null -> state.setupStep.retryLabel
                    approve -> "Continue to device approval"
                    sameServer && state.waitingForBrowser -> "Reopen Cloudflare sign-in"
                    else -> "Connect"
                }
                if (sameServer) state.pairingCode?.let { code ->
                    SupportingText("Device code: $code. Approve only if the browser shows this code and your Parcelio account.")
                }
                SuggestedButton(label, pair, Modifier.fillMaxWidth(), enabled = enabled)
            }
        }
        if (sameServer && state.waitingForBrowser) SupportingText(
            if (state.setupStep == SetupStep.Access) "Finish Cloudflare sign-in in your browser."
            else "Approve this device in your browser, then choose Open Parcelio for Android."
        )
        if (state.compatibilityStatus.blocking) {
            CompatibilityNotice(state.compatibilityStatus)
            VersionInfo(state)
        }
        ConnectionFeedback(state, showStep = true)
    }
}

@Composable
internal fun GatewaySignInScreen(state: AppState, signIn: () -> Unit, disconnect: () -> Unit, openPickups: () -> Unit) {
    ConnectionLayout {
        if (state.pickups.isNotEmpty()) androidx.compose.material3.TextButton(onClick = openPickups) { androidx.compose.material3.Text("Saved pickup codes") }
        PageHeading("Sign in to Cloudflare Access", "Your server needs a new access session.")
        SuggestedButton(if (state.connectionError != null) state.setupStep.retryLabel else "Continue in browser", signIn, Modifier.fillMaxWidth(), enabled = !state.busy, icon = R.drawable.ic_link)
        androidx.compose.material3.TextButton(onClick = disconnect, enabled = !state.busy) { androidx.compose.material3.Text("Sign out of this device") }
        ConnectionFeedback(state, showStep = true)
    }
}
