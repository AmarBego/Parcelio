package io.github.amarbego.parcelio.ui.shipments

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.api.NewShipment
import io.github.amarbego.parcelio.ui.*

@Composable
internal fun ShipmentForm(
    busy: Boolean,
    serverReady: Boolean,
    error: String?,
    clearError: () -> Unit,
    sharedNumbers: List<String>?,
    lookup: (suspend (List<String>) -> List<io.github.amarbego.parcelio.api.Shipment>)?,
    openMatch: (Long) -> Unit,
    splitOrders: Boolean,
    submit: (NewShipment) -> Unit,
) {
    var number by rememberSaveable { mutableStateOf(sharedNumbers?.firstOrNull().orEmpty()) }
    var handoff by rememberSaveable { mutableStateOf(false) }
    var original by rememberSaveable { mutableStateOf("") }
    var additional by rememberSaveable { mutableStateOf(arrayListOf<String>()) }
    var name by rememberSaveable { mutableStateOf("") }
    var shared by rememberSaveable { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val numberLength = number.trim().length
    val canAdd = serverReady && !busy && numberLength in 4..100 && (!handoff || original.trim().length in 4..100)
    val add = {
        if (canAdd) {
            focus.clearFocus()
            submit(NewShipment(number.trim(), name.trim().ifBlank { null }, if (shared) "household" else "private", if (handoff) emptyList() else additional.filter { it != number.trim() }, original.trim().takeIf { handoff && it.isNotEmpty() }))
        }
    }

    PageColumn {
        PageHeading("Add parcel")
        if (sharedNumbers != null && lookup != null) {
            var matches by remember(sharedNumbers) { mutableStateOf<List<io.github.amarbego.parcelio.api.Shipment>?>(null) }
            var failed by remember(sharedNumbers) { mutableStateOf(false) }
            var attempt by remember { mutableIntStateOf(0) }
            LaunchedEffect(sharedNumbers, serverReady, attempt) {
                if (serverReady) try {
                    failed = false
                    matches = if (sharedNumbers.isEmpty()) emptyList() else lookup(sharedNumbers)
                } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                catch (_: Exception) { failed = true }
            }
            GroupPanel("Check delivery message") {
                Column(Modifier.padding(16.dp)) {
                    SupportingText(when {
                        failed -> "Couldn’t check your saved parcels."
                        sharedNumbers.isEmpty() -> "No tracking number found in the shared text."
                        matches == null -> "Checking your saved parcels…"
                        matches!!.isEmpty() -> "No matching parcel."
                        else -> "Open a matching parcel to check the latest scan. A number alone cannot verify who sent the message."
                    })
                    if (failed) TextButton(onClick = { attempt++ }) { Text("Retry check") }
                    matches.orEmpty().forEach { match ->
                        TextButton(onClick = { openMatch(match.id) }) { Text("Open " + match.title) }
                    }
                }
            }
        }
        GroupPanel {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(number, {
                    number = it
                    if (error != null) clearError()
                }, Modifier.fillMaxWidth(),
                    enabled = !busy, singleLine = true, label = { Text("Tracking number") },
                    supportingText = {
                        Text(when {
                            numberLength in 1..3 -> "Use at least 4 characters."
                            numberLength > 100 -> "Use 100 characters or fewer."
                            sharedNumbers?.isEmpty() == true -> "Enter the tracking number from the shared message."
                            !sharedNumbers.isNullOrEmpty() -> "Check the shared number before adding this parcel."
                            else -> "From your order confirmation or shipping label."
                        })
                    },
                    isError = numberLength > 100, shape = MaterialTheme.shapes.small,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters,
                        autoCorrectEnabled = false, imeAction = ImeAction.Next))
                if (sharedNumbers != null && sharedNumbers.size > 1) {
                    var expanded by remember { mutableStateOf(false) }
                    Box {
                        TextButton(onClick = { expanded = true }, enabled = !busy) { Text("Choose another shared number") }
                        DropdownMenu(expanded, onDismissRequest = { expanded = false }) {
                            sharedNumbers.forEach { candidate ->
                                DropdownMenuItem(text = { Text(candidate) }, onClick = {
                                    number = candidate
                                    clearError()
                                    expanded = false
                                })
                            }
                        }
                    }
                }
                if (splitOrders && !handoff && sharedNumbers.orEmpty().size > 1) {
                    Text("Other boxes in this order")
                    sharedNumbers.orEmpty().filter { it != number }.forEach { item ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(item in additional, onCheckedChange = { checked ->
                                additional = ArrayList(if (checked) additional + item else additional - item)
                            })
                            Text(item)
                        }
                    }
                }
                if (splitOrders) {
                    TextButton(onClick = { handoff = !handoff }) { Text(if (handoff) "Track separately" else "Same parcel as…") }
                    if (handoff) OutlinedTextField(original, { original = it }, Modifier.fillMaxWidth(),
                        singleLine = true, label = { Text("Original tracking number") })
                }
                if (!handoff) OutlinedTextField(name, {
                    name = it
                    if (error != null) clearError()
                }, Modifier.fillMaxWidth(),
                    enabled = !busy, singleLine = true, label = { Text("Parcel name (optional)") },
                    placeholder = { Text("e.g. Desk lamp") },
                    shape = MaterialTheme.shapes.small,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { focus.clearFocus() }))
            }
        }
        if (!handoff) GroupPanel("Visibility") {
            Row(Modifier.fillMaxWidth().toggleable(value = shared, enabled = !busy, role = Role.Switch,
                onValueChange = { shared = it }).padding(16.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Glyph(R.drawable.ic_user_group, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text("Share with household", style = MaterialTheme.typography.titleMedium)
                    SupportingText(if (shared) "Visible to everyone in your household." else "Only you can see this parcel.")
                }
                Switch(checked = shared, onCheckedChange = null, enabled = !busy)
            }
        }
        error?.let { ErrorText(it) }
        SuggestedButton(if (busy) "Adding parcel…" else "Add parcel", add, Modifier.fillMaxWidth(), enabled = canAdd,
            icon = R.drawable.ic_plus)
    }
}
