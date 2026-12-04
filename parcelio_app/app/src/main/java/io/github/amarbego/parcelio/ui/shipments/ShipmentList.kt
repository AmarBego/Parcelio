package io.github.amarbego.parcelio.ui.shipments

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.ShipmentSection
import io.github.amarbego.parcelio.ui.*

internal enum class OverviewGroup(val key: String, val title: String) {
    Pickup("pickup", "Ready for pickup"),
    Action("action", "Action required"),
    Attention("attention", "Needs attention"),
    Today("today", "Expected today"),
    Upcoming("upcoming", "Coming up"),
    Waiting("waiting", "Awaiting delivery information");
}

internal val Shipment.group: OverviewGroup
    get() = OverviewGroup.entries.firstOrNull { it.key == overviewGroup } ?: when {
        stageKey == "ready_for_pickup" -> OverviewGroup.Pickup
        hasException -> OverviewGroup.Attention
        deliveryLabel?.split(" – ")?.contains("Today") == true -> OverviewGroup.Today
        !deliveryLabel.isNullOrBlank() -> OverviewGroup.Upcoming
        else -> OverviewGroup.Waiting
    }

@Composable
internal fun ShipmentList(state: AppState, onReload: () -> Unit, onOpen: (Long) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    val shipments = state.shipments
    val results = remember(shipments, query) {
        val term = query.trim()
        shipments.orEmpty().filter { parcel ->
            term.isEmpty() || listOfNotNull(parcel.title, parcel.trackingNumber, parcel.carrierName, parcel.merchant)
                .any { it.contains(term, ignoreCase = true) }
        }
    }
    val focus = LocalFocusManager.current
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 22.dp, bottom = 28.dp),
    ) {
        item("heading") {
            val subtitle = when {
                shipments == null && state.listError != null -> null
                shipments == null -> "Loading shipments…"
                else -> {
                    val noun = if (shipments.size == 1) "shipment" else "shipments"
                    val section = when (state.section) {
                        ShipmentSection.Active -> "active"
                        ShipmentSection.Delivered -> "delivered"
                        ShipmentSection.Archived -> "archived"
                    }
                    "${shipments.size} $section $noun"
                }
            }
            PageHeading(state.section.label, subtitle)
        }
        if (!shipments.isNullOrEmpty() || query.isNotEmpty()) {
            item("search") {
                OutlinedTextField(
                    value = query, onValueChange = { query = it }, singleLine = true,
                    modifier = Modifier.fillMaxWidth().padding(top = 16.dp).semantics { contentDescription = "Search shipments" },
                    placeholder = { Text("Search shipments") },
                    leadingIcon = { Glyph(R.drawable.ic_magnifying_glass, 19.dp) },
                    trailingIcon = if (query.isNotEmpty()) {
                        { IconAction(R.drawable.ic_x_mark, "Clear search") { query = "" } }
                    } else null,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }),
                    shape = MaterialTheme.shapes.small,
                    colors = OutlinedTextFieldDefaults.colors(
                        unfocusedContainerColor = MaterialTheme.colorScheme.surface,
                        focusedContainerColor = MaterialTheme.colorScheme.surface,
                        unfocusedBorderColor = MaterialTheme.colorScheme.outlineVariant,
                    ),
                )
            }
        }
        if (state.listError != null) {
            item("error") {
                Column(Modifier.padding(top = 16.dp)) {
                    ErrorText(state.listError)
                    TextButton(onClick = onReload, enabled = !state.loadingShipments) { Text("Try again") }
                }
            }
        }
        if (shipments != null && results.isEmpty() && (query.isNotBlank() || state.listError == null)) {
            item("empty") {
                val (icon, title, message) = when {
                    query.isNotBlank() -> Triple(R.drawable.ic_magnifying_glass, "No matches", "Try another name, carrier or tracking number.")
                    state.section == ShipmentSection.Delivered ->
                        Triple(R.drawable.ic_check_circle, "No deliveries yet", "Parcels appear here when the carrier confirms delivery.")
                    state.section == ShipmentSection.Archived ->
                        Triple(R.drawable.ic_archive_box, "Your archive is empty", "Parcels you archive in Parcelio appear here.")
                    else -> Triple(R.drawable.ic_inbox, "No active shipments", "Add a parcel with its tracking number to follow its journey.")
                }
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 54.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    Glyph(icon, 44.dp, MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(title, style = MaterialTheme.typography.titleLarge)
                    Text(message, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center)
                    if (query.isNotBlank()) TextButton(onClick = { query = "" }) { Text("Clear search") }
                }
            }
        }
        if (state.section == ShipmentSection.Active) {
            val groups = results.groupBy { it.group }
            for (group in OverviewGroup.entries) {
                val rows = groups[group] ?: continue
                val heading = group.title.takeIf { groups.size > 1 || group in setOf(OverviewGroup.Pickup, OverviewGroup.Action, OverviewGroup.Attention) }
                parcelRows(rows.sortedBy { it.deliveryDate ?: "9999-12-31" }, heading, onOpen)
            }
        } else {
            parcelRows(results, null, onOpen)
        }
    }
}

private fun LazyListScope.parcelRows(rows: List<Shipment>, heading: String?, onOpen: (Long) -> Unit) {
    if (rows.isEmpty()) return
    item {
        Spacer(Modifier.height(20.dp))
        if (heading != null) {
            GroupTitle(heading)
            Spacer(Modifier.height(8.dp))
        }
    }
    itemsIndexed(rows, key = { _, parcel -> parcel.id }) { index, parcel ->
        val showParcelIcon = LocalDensity.current.fontScale < 1.35f
        val top = if (index == 0) 12.dp else 0.dp
        val bottom = if (index == rows.lastIndex) 12.dp else 0.dp
        Column(Modifier.clip(RoundedCornerShape(topStart = top, topEnd = top, bottomStart = bottom, bottomEnd = bottom))
            .background(MaterialTheme.colorScheme.surface)) {
            Row(
                Modifier.fillMaxWidth().clickable(role = Role.Button) { onOpen(parcel.id) }.padding(14.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
            ) {
                if (showParcelIcon) {
                    Box(Modifier.size(38.dp).background(MaterialTheme.colorScheme.surfaceContainerHigh, MaterialTheme.shapes.small),
                        contentAlignment = Alignment.Center) { Glyph(R.drawable.ic_cube, 22.dp, MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(parcel.title, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.titleMedium,
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                        if (parcel.visibility == "household") Glyph(R.drawable.ic_user_group, 15.dp,
                            MaterialTheme.colorScheme.onSurfaceVariant, "Shared with household")
                    }
                    Text(listOfNotNull(parcel.orderProgress, parcel.carrierName, parcel.trackingNumber.takeIf { it != parcel.title })
                        .joinToString(" · ").ifBlank { "Carrier pending" },
                        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        ParcelStatus(parcel)
                        if (parcel.deliveryLabel != null && parcel.archivedAt == null && parcel.stageKey !in setOf("delivered", "ready_for_pickup")) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                Glyph(R.drawable.ic_calendar_days, 15.dp, MaterialTheme.colorScheme.onSurfaceVariant, "Expected delivery")
                                SupportingText(parcel.deliveryLabel)
                            }
                        }
                    }
                    if (parcel.overviewAlerts.isNotEmpty()) SupportingText(parcel.overviewAlerts.joinToString(" · "))
                }
                Glyph(R.drawable.ic_chevron_right, 16.dp, MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (index != rows.lastIndex) RowDivider(if (showParcelIcon) 64.dp else 14.dp)
        }
    }
}
