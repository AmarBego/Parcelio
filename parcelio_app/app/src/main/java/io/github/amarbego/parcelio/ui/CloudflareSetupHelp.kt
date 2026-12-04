package io.github.amarbego.parcelio.ui

import android.content.ClipData
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import kotlinx.coroutines.launch

@Composable
internal fun ConnectionFeedback(state: AppState, showStep: Boolean = false) {
    state.connectionError?.let {
        if (showStep) Text(state.setupStep.title, style = MaterialTheme.typography.titleMedium)
        ErrorText(it)
    }
    if (!state.cloudflareSetupHelp) return

    var open by rememberSaveable { mutableStateOf(false) }
    TextButton(onClick = { open = true }) { Text("Cloudflare setup help") }
    if (open) CloudflareSetupDialog(state.accessCallback, onClose = { open = false })
}

@Composable
private fun CloudflareSetupDialog(callback: String, onClose: () -> Unit) {
    val clipboard = LocalClipboard.current
    val browser = LocalUriHandler.current
    val scope = rememberCoroutineScope()
    var copied by rememberSaveable { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text("Cloudflare Access setup") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Dashboard steps updated 2 December 2026.", style = MaterialTheme.typography.labelMedium)
                Text("1. In Cloudflare Zero Trust, open Access controls → Applications. Edit the application that protects your Parcelio hostname.")
                Text("2. Open Additional settings and select OAuth to jump to Managed OAuth. Turn it on, enable dynamic client registration, and add this exact value under Allowed redirect URIs.")
                Text(callback, fontFamily = FontFamily.Monospace)
                Row {
                    TextButton(onClick = {
                        scope.launch {
                            clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("Parcelio callback", callback)))
                            copied = true
                        }
                    }) { Text(if (copied) "Copied" else "Copy callback") }
                }
                Text("3. Save and try connecting again. Keep your existing Access policy and identity provider settings.")
            }
        },
        dismissButton = {
            TextButton(onClick = {
                browser.openUri("https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/managed-oauth/#managed-oauth-settings")
            }) { Text("Cloudflare guide") }
        },
        confirmButton = { TextButton(onClick = onClose) { Text("Done") } },
    )
}
