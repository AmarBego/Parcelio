package io.github.amarbego.parcelio.ui.shipments

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.api.*
import io.github.amarbego.parcelio.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun FollowUpPage(state: AppState, model: MainViewModel, open: (Long) -> Unit) {
    PageColumn {
        PageHeading("Order follow-ups")
        WorkAction("Waiting for a tracking number?", "wait", model, fields = mapOf("name" to "Order name", "date" to "Shop promised to ship by"))
        state.work.entries.forEach { item -> key(item.id) {
            GroupPanel(item.title) { Column(Modifier.padding(16.dp)) {
                EntryActions(item, model, open)
                item.parcelId?.let { TextButton(onClick = { open(it) }) { Text("Open parcel") } }
            } }
        } }
    }
}

@Composable
internal fun ParcelWorkPanel(detail: ShipmentDetail, state: AppState, model: MainViewModel) {
    val p = detail.parcel
    if (!p.owned) return
    var expanded by rememberSaveable(p.id) { mutableStateOf(false) }
    TextButton(onClick = { expanded = !expanded }) { Text(if (expanded) "Close parcel actions" else "Delivery and return actions") }
    if (!expanded) return
    Column {
        detail.followUps.forEach { item -> key(item.id) { EntryActions(item, model, model::showParcel) } }
        detail.pickup?.let {
            WorkAction("Set collection deadline", "pickup", model, p.id, mapOf("date" to "Collect by"))
        }
        if (p.visibility == "private" && p.status != "delivered" && p.archivedAt == null && state.work.members.isNotEmpty())
            WorkAction("Ask someone to receive it", "receive", model, p.id,
                mapOf("date" to "Expected date (optional)"), state.work.members)
        if (detail.returnOfId == null) {
            WorkAction("Track a return", "return", model, p.id, mapOf("number" to "Return tracking number",
                "handover" to "Date handed over (optional)", "date" to "Check refund on (optional)"), onSaved = model::showParcel)
            detail.returns.forEach { item -> TextButton(onClick = { model.showParcel(item.id) }) { Text("Return · ${item.name}") } }
        } else {
            TextButton(onClick = { model.showParcel(detail.returnOfId) }) { Text("Original purchase") }
            if (state.compatibility?.supports("return_receipts") == true) ReceiptPanel(detail, model)
            detail.handedOverOn?.let { SupportingText("Handed over $it") }
            WorkAction("Save drop-off date", "handover", model, p.id, mapOf("date" to "Date handed over"))
        }
    }
}

@Composable
private fun EntryActions(item: FollowUp, model: MainViewModel, open: (Long) -> Unit) {
    val status = when (item.kind) {
        "dispatch" -> if (item.due) "Follow up with the shop" else "Waiting for dispatch"
        "receive" -> when (item.state) { "received" -> "${item.person} received it"; "home" -> "${item.person} will be home"; else -> "Asked ${item.person} to receive it" }
        "refund" -> when (item.state) { "pending" -> "Check your refund"; "refunded" -> "Refund received"; else -> "Return in transit" }
        else -> "Collect by"
    }
    SupportingText(listOfNotNull(status, item.dueOn).joinToString(" · "))
    if (item.kind == "dispatch" && item.owner) WorkAction("Attach tracking number", "attach", model, item.id,
        mapOf("number" to "Tracking number"), onSaved = open)
    if (item.kind == "receive" && item.recipient && item.state != "received") {
        if (item.state == "open") WorkAction("I’ll be home", "respond", model, item.id, values = mapOf("state" to "home"))
        WorkAction("I’ve got it", "respond", model, item.id, values = mapOf("state" to "received"))
    }
    if (item.kind == "refund" && item.owner && item.state == "pending")
        WorkAction("Set refund reminder", "refund", model, item.id, mapOf("date" to "Check my refund on"))
    if (item.owner && item.kind in setOf("dispatch","receive","refund") && item.state != "refunded")
        WorkAction(if (item.kind == "refund") "Refund received" else "Dismiss", "close", model, item.id)
}

@Composable
private fun WorkAction(label: String, action: String, model: MainViewModel, id: Long? = null,
    fields: Map<String,String> = emptyMap(), members: List<WorkChoice> = emptyList(),
    values: Map<String,String> = emptyMap(), onSaved: (Long) -> Unit = {}) {
    var dialog by rememberSaveable { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf(false) }
    val input = remember { mutableStateMapOf<String,String>() }
    val scope = rememberCoroutineScope()
    val submit = {
        if (!busy) scope.launch {
            busy = true
            try {
                val data = values + input + (id?.let { mapOf("id" to it.toString()) } ?: emptyMap())
                val parcelId = model.performWork(action, data)
                dialog = false; input.clear(); error = false
                if (parcelId != null) onSaved(parcelId)
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { error = true }
            finally { busy = false }
        }
        Unit
    }
    TextButton(enabled = !busy, onClick = { if (fields.isEmpty() && members.isEmpty()) submit() else dialog = true }) { Text(label) }
    if (error && !dialog) ErrorText("Couldn’t save. Check the connection and try again.")
    if (dialog) AlertDialog(onDismissRequest = { if (!busy) dialog = false }, title = { Text(label) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            members.forEach { member -> FilterChip(selected = input["member"] == member.id.toString(),
                onClick = { input["member"] = member.id.toString() }, label = { Text(member.name) }) }
            fields.forEach { (key, hint) -> OutlinedTextField(input[key].orEmpty(), { input[key] = it }, singleLine = true,
                label = { Text(hint) }, placeholder = { if (key in setOf("date","handover")) Text("YYYY-MM-DD") }) }
            if (error) ErrorText("Check the details and try again.")
        }
    }, confirmButton = { TextButton(enabled = !busy, onClick = submit) { Text("Save") } },
        dismissButton = { TextButton(enabled = !busy, onClick = { dialog = false }) { Text("Cancel") } })
}
