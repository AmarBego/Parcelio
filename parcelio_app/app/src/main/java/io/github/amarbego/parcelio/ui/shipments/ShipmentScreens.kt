package io.github.amarbego.parcelio.ui.shipments

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.api.NewShipment
import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.ShipmentDetail
import io.github.amarbego.parcelio.api.ShipmentSection
import io.github.amarbego.parcelio.api.TrackingEvent
import io.github.amarbego.parcelio.ui.ErrorText
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.FormatStyle

@Composable
internal fun ShipmentList(
    state: AppState,
    onSection: (ShipmentSection) -> Unit,
    onReload: () -> Unit,
    onAdd: () -> Unit,
    onOpen: (Long) -> Unit,
    modifier: Modifier = Modifier,
) {
    LazyColumn(
        modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Shipments", Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium)
                Button(onClick = onAdd) { Text("Add shipment") }
            }
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                ShipmentSection.entries.forEach { section ->
                    FilterChip(section == state.section, { onSection(section) }, label = { Text(section.label) })
                }
            }
        }
        item {
            TextButton(onClick = onReload, enabled = !state.loadingShipments) { Text("Reload shipments") }
            if (state.loadingShipments) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (state.listError != null) ErrorText(state.listError)
        }
        if (state.shipments.isEmpty() && !state.loadingShipments && state.listError == null) {
            item {
                Text(
                    when (state.section) {
                        ShipmentSection.Active -> "No shipments in progress."
                        ShipmentSection.Delivered -> "No delivered shipments."
                        ShipmentSection.Archived -> "No archived shipments."
                    },
                    modifier = Modifier.padding(top = 12.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        items(state.shipments, key = { it.id }) { shipment ->
            ElevatedCard(
                onClick = { onOpen(shipment.id) },
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
            ) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    ShipmentHeader(shipment)
                    Text(shipment.statusLabel, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}

@Composable
internal fun ShipmentDetailScreen(
    detail: ShipmentDetail?,
    loading: Boolean,
    error: String?,
    onLoad: () -> Unit,
    onRefresh: () -> Unit,
    modifier: Modifier = Modifier,
) {
    LazyColumn(
        modifier.fillMaxSize(),
        contentPadding = PaddingValues(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (detail != null) {
            val parcel = detail.parcel
            item {
                ElevatedCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
                        ShipmentHeader(parcel)
                        Text(parcel.statusLabel, style = MaterialTheme.typography.titleMedium,
                            color = MaterialTheme.colorScheme.primary)
                        displayTime(parcel.lastSyncedAt)?.let { Text("Last checked $it") }
                        if (parcel.owned && parcel.archivedAt == null) {
                            Button(onClick = onRefresh, enabled = !loading) { Text("Refresh tracking") }
                        }
                    }
                }
            }
        }
        if (loading || error != null) {
            item {
                if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (error != null) {
                    ErrorText(error)
                    TextButton(onClick = onLoad) { Text("Retry") }
                }
            }
        }
        if (detail != null) {
            item {
                Text("Tracking history", style = MaterialTheme.typography.titleLarge)
                if (detail.events.isEmpty()) {
                    Text("No carrier scans yet.", modifier = Modifier.padding(top = 8.dp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            items(detail.events, key = { it.id }) { event ->
                TrackingRow(event)
            }
        }
    }
}

@Composable
internal fun ShipmentForm(
    busy: Boolean,
    error: String?,
    modifier: Modifier = Modifier,
    submit: (NewShipment) -> Unit,
) {
    var number by rememberSaveable { mutableStateOf("") }
    var name by rememberSaveable { mutableStateOf("") }
    var shared by rememberSaveable { mutableStateOf(false) }
    Column(
        modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        OutlinedTextField(number, { number = it }, modifier = Modifier.fillMaxWidth(),
            label = { Text("Tracking number") }, singleLine = true)
        OutlinedTextField(name, { name = it }, modifier = Modifier.fillMaxWidth(),
            label = { Text("Name (optional)") }, singleLine = true)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("Share with household", Modifier.weight(1f))
            Switch(checked = shared, onCheckedChange = { shared = it })
        }
        error?.let { ErrorText(it) }
        Button(
            onClick = {
                submit(NewShipment(number.trim(), name.trim().ifEmpty { null }, if (shared) "household" else "private"))
            },
            enabled = !busy && number.trim().length >= 4,
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Add shipment") }
    }
}

@Composable
private fun ShipmentHeader(shipment: Shipment) {
    Text(shipment.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
    val identity = listOfNotNull(
        shipment.carrierName,
        shipment.trackingNumber.takeIf { shipment.name != null },
        "Household shipment".takeIf { shipment.visibility == "household" },
    ).joinToString(" · ")
    if (identity.isNotBlank()) Text(identity, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun TrackingRow(event: TrackingEvent) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Text(event.description ?: "Carrier scan", fontWeight = FontWeight.Medium)
        val whereAndWhen = listOfNotNull(event.location, displayTime(event.occurredAt ?: event.carrierTime))
            .joinToString(" · ")
        if (whereAndWhen.isNotBlank()) Text(whereAndWhen, color = MaterialTheme.colorScheme.onSurfaceVariant)
        event.recipientAction?.let { Text(it) }
        HorizontalDivider(Modifier.padding(top = 8.dp))
    }
}

private fun displayTime(value: String?): String? {
    if (value == null) return null
    val format = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
    return try {
        OffsetDateTime.parse(value).atZoneSameInstant(ZoneId.systemDefault()).format(format)
    } catch (_: DateTimeParseException) {
        try {
            LocalDateTime.parse(value).format(format)
        } catch (_: DateTimeParseException) {
            value
        }
    }
}
