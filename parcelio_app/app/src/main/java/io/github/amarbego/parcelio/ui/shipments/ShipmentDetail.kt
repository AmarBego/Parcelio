package io.github.amarbego.parcelio.ui.shipments

import android.content.ClipData
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.R
import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.Pickup
import io.github.amarbego.parcelio.api.TrackingEvent
import io.github.amarbego.parcelio.ui.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.time.*
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

internal val Shipment.stageKey get() = if (status == "delivered") status else stage ?: status
private val exceptions = setOf("exception", "failed_attempt", "returned", "cancelled", "canceled")
internal val Shipment.hasException get() = stageKey in exceptions

private val Shipment.stageLabel: String get() = when (stageKey) {
    "pending" -> "Waiting for pickup"
    "registered" -> "Label created"
    "accepted" -> "Accepted by carrier"
    "in_transit" -> "On its way"
    "customs" -> "In customs"
    "out_for_delivery" -> "Out for delivery"
    "ready_for_pickup" -> "Ready for pickup"
    "failed_attempt" -> "Delivery attempted"
    "exception" -> "Delivery exception"
    "returned" -> "Returned"
    "cancelled", "canceled" -> "Cancelled"
    "delivered" -> "Delivered"
    else -> statusText?.takeIf { it.isNotBlank() } ?: stageKey?.takeUnless { it == "unknown" }
        ?.replace('_', ' ')?.replaceFirstChar(Char::uppercase) ?: "Awaiting carrier update"
}

@Composable
internal fun ParcelStatus(parcel: Shipment, prominent: Boolean = false) {
    val stage = parcel.stageKey
    val ink = when {
        stage in exceptions -> if (isSystemInDarkTheme()) Color(0xFFFFB477) else Color(0xFF934418)
        stage in setOf("delivered", "out_for_delivery", "ready_for_pickup") ->
            if (isSystemInDarkTheme()) Color(0xFF8ED5A6) else Color(0xFF21633D)
        prominent -> MaterialTheme.colorScheme.onSurface
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    val icon = when (stage) {
        "delivered" -> R.drawable.ic_check_circle
        "ready_for_pickup" -> R.drawable.ic_map_pin
        "in_transit", "out_for_delivery" -> R.drawable.ic_truck
        in exceptions -> R.drawable.ic_exclamation_circle
        "registered", "accepted", "customs" -> R.drawable.ic_cube
        else -> R.drawable.ic_clock
    }
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Glyph(icon, if (prominent) 22.dp else 16.dp, ink)
        Text(parcel.stageLabel, color = ink,
            style = if (prominent) MaterialTheme.typography.titleLarge else MaterialTheme.typography.labelLarge)
    }
}

@Composable
internal fun ShipmentDetailRoute(id: Long, state: AppState, model: MainViewModel, notify: (String) -> Unit) {
    val detail = state.detail?.takeIf { it.parcel.id == id }
    val parcel = detail?.parcel ?: state.lists.values.firstNotNullOfOrNull { rows -> rows.find { it.id == id } }
    val error = state.detailError.takeIf { state.detailId == id }
    val lifecycle = LocalLifecycleOwner.current.lifecycle

    LifecycleResumeEffect(id, state.checkingServer) {
        if (!state.checkingServer) model.loadDetail(id)
        onPauseOrDispose {}
    }
    LaunchedEffect(id, lifecycle, parcel?.refreshPending, parcel?.refreshDueAt, error) {
        if (parcel?.refreshPending == true && error == null) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
                var interval = 8_000L
                while (isActive) {
                    val due = parcel.refreshDueAt?.let(::instantMillis) ?: 0
                    delay((due - System.currentTimeMillis()).coerceIn(interval, 300_000L))
                    model.loadDetail(id, quietly = true)
                    interval = (interval * 2).coerceAtMost(60_000L)
                }
            }
        }
    }

    ShipmentDetailScreen(
        parcel = parcel,
        events = detail?.events,
        pickup = detail?.pickup,
        carrierUrl = detail?.carrierUrl,
        legs = detail?.legs.orEmpty(),
        workflow = { if (detail != null && state.compatibility?.supports("household_follow_ups") == true) ParcelWorkPanel(detail, state, model) },
        offlinePickup = {
            if (detail?.pickup?.code != null && detail.parcel.owned) {
                SavePickupButton(detail, state.pickups.any { it.id == id }, model, notify)
            }
        },
        onMissing = if (state.compatibility?.supports("household_follow_ups") == true) { flag -> model.setMissing(id, flag) } else null,
        onClaim = { claim -> model.setPickupClaim(id, claim) },
        loading = state.loadingDetail || state.checkingServer,
        error = error,
        onLoad = { model.loadDetail(id) },
        onRefresh = {
            model.requestRefresh(id) {
                if (parcel?.refreshPending == null) notify("Tracking refresh queued")
            }
        },
        notify = notify,
    )
}

@Composable
private fun ShipmentDetailScreen(
    parcel: Shipment?,
    events: List<TrackingEvent>?,
    pickup: Pickup?,
    carrierUrl: String?,
    legs: List<io.github.amarbego.parcelio.api.CarrierLeg>,
    workflow: @Composable () -> Unit,
    offlinePickup: @Composable () -> Unit,
    onMissing: ((Boolean) -> Unit)?,
    onClaim: (Boolean) -> Unit,
    loading: Boolean,
    error: String?,
    onLoad: () -> Unit,
    onRefresh: () -> Unit,
    notify: (String) -> Unit,
) {
    val uriHandler = LocalUriHandler.current
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    val scans = remember(events, legs) { events.orEmpty().map { event ->
        Scan(if (legs.isEmpty()) event else event.copy(location = listOfNotNull(event.sourceCarrier, event.location).joinToString(" · ")))
    } }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 18.dp, vertical = 22.dp)) {
        if (parcel != null) {
            item("identity") {
                PageHeading(parcel.title)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val byline = listOfNotNull(
                        parcel.orderProgress,
                        parcel.carrierName ?: "Carrier pending",
                        parcel.trackingNumber.takeUnless { it == parcel.title },
                        "Shared with household".takeIf { parcel.visibility == "household" },
                    ).joinToString(" · ")
                    SupportingText(byline, Modifier.weight(1f, fill = false))
                    IconAction(R.drawable.ic_document_duplicate, "Copy tracking number") {
                        scope.launch {
                            clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("Tracking number", parcel.trackingNumber)))
                            if (Build.VERSION.SDK_INT < 33) notify("Tracking number copied")
                        }
                    }
                }
                Spacer(Modifier.height(10.dp))
                if (onMissing != null && parcel.status == "delivered" && parcel.archivedAt == null) {
                    TextButton(enabled = !loading, onClick = { onMissing(parcel.missingSince == null) }) {
                        Text(if (parcel.missingSince == null) "Can’t find this delivery" else "Found it")
                    }
                    if (parcel.missingSince != null) TextButton(onClick = {
                        val last = events?.firstOrNull()
                        val details = listOfNotNull(parcel.carrierName, parcel.trackingNumber, last?.description, last?.occurredAt ?: last?.carrierTime).joinToString("\n")
                        scope.launch { clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("Delivery details", details))) }
                    }) { Text("Copy details for support") }
                }
                legs.forEach { leg ->
                    SupportingText("${leg.carrier} · ${leg.number}")
                    leg.url?.takeIf { Uri.parse(it).scheme == "https" }?.let { url ->
                        TextButton(onClick = { runCatching { uriHandler.openUri(url) } }) { Text("Track with ${leg.carrier}") }
                    }
                }
                workflow()
                ShareDeliveryUpdate(parcel, events.orEmpty())
                if (carrierUrl != null && Uri.parse(carrierUrl).scheme == "https") {
                    TextButton(onClick = { runCatching { uriHandler.openUri(carrierUrl) }.onFailure { notify("Couldn’t open the carrier page.") } }) {
                        Text("Check with the carrier")
                    }
                }
                if (pickup != null) {
                    PickupPanel(parcel.id, pickup, loading, onClaim, notify)
                    offlinePickup()
                    Spacer(Modifier.height(12.dp))
                }
                DeliveryPanel(parcel, scans.firstOrNull(), pickup != null, loading, events?.isEmpty() == true || parcel.hasException, onRefresh)
            }
        }
        if (error != null) {
            item("error") {
                Column(Modifier.padding(top = 12.dp)) {
                    ErrorText(error)
                    TextButton(onClick = onLoad) { Text("Try again") }
                }
            }
        }
        if (parcel != null || error == null) {
            item("timeline") {
                Row(Modifier.fillMaxWidth().padding(top = if (parcel == null) 0.dp else 24.dp, bottom = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                    GroupTitle("Tracking timeline")
                    if (scans.isNotEmpty()) SupportingText(if (scans.size == 1) "1 scan" else "${scans.size} scans")
                }
                when {
                    events == null && error == null -> SupportingText("Loading carrier scans…")
                    events != null && events.isEmpty() -> SupportingText("No carrier scans yet.")
                }
            }
        }
        itemsIndexed(scans, key = { _, scan -> scan.event.id }) { index, scan ->
            val first = index == 0 || scans[index - 1].day != scan.day
            val last = index == scans.lastIndex || scans[index + 1].day != scan.day
            if (first) {
                Text(scan.day?.format(dateFormat) ?: "Date unavailable", Modifier.padding(top = 9.dp, bottom = 8.dp),
                    style = MaterialTheme.typography.titleSmall)
            }
            ScanRow(scan, latest = index == 0, first = first, last = last)
        }
    }
}

@Composable
private fun PickupPanel(id: Long, pickup: Pickup, loading: Boolean, onClaim: (Boolean) -> Unit, notify: (String) -> Unit) {
    var showCode by remember(id, pickup.code) { mutableStateOf(false) }
    val uriHandler = LocalUriHandler.current
    GroupPanel("Ready for pickup") {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            pickup.point?.let { point ->
                Text(point, style = MaterialTheme.typography.titleMedium)
                OutlinedButton(onClick = {
                    val directions = Uri.parse("https://www.google.com/maps/dir/").buildUpon()
                        .appendQueryParameter("api", "1").appendQueryParameter("destination", point).build()
                    try { uriHandler.openUri(directions.toString()) }
                    catch (_: IllegalArgumentException) { notify("Install a maps app or browser to open directions.") }
                }) { Text("Directions") }
            }
            pickup.code?.let { code ->
                OutlinedButton(onClick = { showCode = !showCode }) { Text(if (showCode) "Hide code" else "Show code") }
                if (showCode) Text(code, style = MaterialTheme.typography.headlineSmall)
            }
            if (pickup.shared) {
                when {
                    pickup.claimedByMe -> {
                        Text("You’re picking this up.")
                        TextButton(onClick = { onClaim(false) }, enabled = !loading) { Text("Release pickup") }
                    }
                    pickup.claimedBy != null -> Text("${pickup.claimedBy} is picking this up.")
                    else -> SuggestedButton("I’ll pick it up", { onClaim(true) }, enabled = !loading)
                }
            }
        }
    }
}

@Composable
private fun DeliveryPanel(parcel: Shipment, latestScan: Scan?, pickupMode: Boolean, loading: Boolean, showCarrierText: Boolean, onRefresh: () -> Unit) {
    val delivered = parcel.stageKey == "delivered"
    val showDate = parcel.deliveryLabel != null && (parcel.archivedAt == null || delivered)
    val expiry = parcel.deliveryNotice?.validUntil?.let(::instantMillis)
    var expired by remember(expiry) { mutableStateOf(expiry != null && expiry <= System.currentTimeMillis()) }
    LaunchedEffect(expiry) {
        if (expiry != null && !expired) {
            delay((expiry - System.currentTimeMillis()).coerceAtLeast(0))
            expired = true
        }
    }
    val notice = parcel.deliveryNotice.takeUnless { expired }
    GroupPanel {
        if (pickupMode) {
            if (showDate) SupportingText("Carrier estimate · ${parcel.deliveryLabel}", Modifier.padding(16.dp))
        } else Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            SupportingText(when {
                parcel.archivedAt != null && !delivered -> "Archived parcel"
                notice?.source == "assessment" -> "Parcelio assessment"
                showDate -> if (delivered) "Delivered on" else "Expected delivery"
                else -> "Shipment status"
            })
            if (notice != null) {
                Text(notice.label, style = MaterialTheme.typography.headlineSmall,
                    color = if (isSystemInDarkTheme()) Color(0xFFFFB477) else Color(0xFF934418))
                SupportingText(if (showDate) listOfNotNull("Carrier estimate", parcel.deliveryLabel, parcel.deliveryDetail).joinToString(" · ")
                    else "No carrier estimate available")
            } else if (showDate) {
                Text(parcel.deliveryLabel.orEmpty(), style = MaterialTheme.typography.headlineSmall)
                parcel.deliveryDetail?.let { SupportingText(it) }
            }
            ParcelStatus(parcel, prominent = !showDate && notice == null)
            parcel.statusText?.takeIf { showCarrierText && it.isNotBlank() && !it.equals(parcel.stageLabel, ignoreCase = true) }
                ?.let { SupportingText(it) }
        }
        if (latestScan != null && parcel.archivedAt == null && !delivered) {
            if (!pickupMode || showDate) RowDivider(0.dp)
            Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                SupportingText("Latest carrier scan")
                Text(latestScan.description, style = MaterialTheme.typography.bodyLarge)
                val placeAndTime = listOfNotNull(latestScan.event.location?.takeIf { it.isNotBlank() },
                    latestScan.day?.format(dateFormat), latestScan.time).joinToString(" · ")
                if (placeAndTime.isNotBlank()) SupportingText(placeAndTime)
            }
        }
        if (!pickupMode || showDate || latestScan != null) RowDivider(0.dp)
        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            val pending = parcel.refreshPending == true
            val due = parcel.refreshDueAt?.takeIf { pending && (instantMillis(it) ?: 0) > System.currentTimeMillis() + 60_000 }
            val checkTime = due?.let { "Refresh scheduled for ${displayTime(it)}" }
                ?: parcel.lastSyncedAt?.let { "Last checked ${displayTime(it)}" }
                ?: "Awaiting the first carrier check"
            SupportingText(checkTime)
            if (parcel.owned && parcel.archivedAt == null) {
                OutlinedButton(onClick = onRefresh, enabled = !loading && !pending, shape = MaterialTheme.shapes.small) {
                    Glyph(if (pending) R.drawable.ic_clock else R.drawable.ic_arrow_path, 16.dp)
                    Spacer(Modifier.width(7.dp))
                    Text(if (pending) "Refresh queued" else "Refresh tracking",
                        Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            } else if (pending && due == null) {
                SupportingText("Tracking refresh queued")
            }
        }
    }
}

private val dateFormat = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
private val timeFormat = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)
private val dateTimeFormat = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)

private fun offsetTime(value: String) = runCatching { OffsetDateTime.parse(value) }.getOrNull()
private fun instantMillis(value: String) = offsetTime(value)?.toInstant()?.toEpochMilli()
private fun localTime(value: String) = runCatching { LocalDateTime.parse(value.replace(' ', 'T')) }.getOrNull()
private fun displayTime(value: String) = offsetTime(value)?.atZoneSameInstant(ZoneId.systemDefault())?.format(dateTimeFormat)
    ?: localTime(value)?.format(dateTimeFormat) ?: value

private class Scan(val event: TrackingEvent) {
    val description = event.description?.takeIf { it.isNotBlank() } ?: "Carrier scan"
    private val instant = event.occurredAt?.let(::offsetTime) ?: event.carrierTime?.let(::offsetTime)
    private val raw = event.carrierTime ?: event.occurredAt
    private val local = instant?.atZoneSameInstant(ZoneId.systemDefault())?.toLocalDateTime() ?: raw?.let(::localTime)
    val day: LocalDate? = local?.toLocalDate() ?: raw?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
    val time: String? = when {
        local != null && instant == null -> "${local.format(timeFormat)} carrier time"
        local != null -> local.format(timeFormat)
        day == null -> raw
        else -> null
    }
}

@Composable
private fun ScanRow(scan: Scan, latest: Boolean, first: Boolean, last: Boolean) {
    val colors = MaterialTheme.colorScheme
    val mark = if (latest) colors.primary else colors.outline
    Column(
        Modifier.fillMaxWidth().drawBehind {
            val x = 6.dp.toPx()
            val y = 11.dp.toPx()
            if (!first) drawLine(colors.outlineVariant, Offset(x, 0f), Offset(x, y), 1.dp.toPx())
            if (!last) drawLine(colors.outlineVariant, Offset(x, y), Offset(x, size.height), 1.dp.toPx())
            drawCircle(mark, if (latest) 4.5.dp.toPx() else 3.dp.toPx(), Offset(x, y))
        }.padding(start = 24.dp, bottom = 14.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text(scan.description, style = MaterialTheme.typography.bodyLarge,
            fontWeight = if (latest) FontWeight.SemiBold else FontWeight.Normal)
        val byline = listOfNotNull(scan.time, scan.event.location?.takeIf { it.isNotBlank() }).joinToString(" · ")
        if (byline.isNotEmpty()) SupportingText(byline)
        scan.event.recipientAction?.let {
            Text(when (it) {
                "duties" -> "Pay import duties or taxes"
                "documents" -> "Send customs documents"
                "tax_id" -> "Provide your tax ID"
                else -> it
            }, style = MaterialTheme.typography.labelLarge)
        }
    }
}

@Composable
private fun ShareDeliveryUpdate(parcel: Shipment, events: List<TrackingEvent>) {
    var preview by remember { mutableStateOf(false) }
    var includeName by remember(parcel.id) { mutableStateOf(false) }
    val context = androidx.compose.ui.platform.LocalContext.current
    TextButton(onClick = { preview = true }) { Text("Share delivery update") }
    if (!preview) return
    val status = when (parcel.stageKey) {
        "ready_for_pickup" -> "Ready for pickup"
        "out_for_delivery" -> "Out for delivery"
        "delivered" -> "Delivered"
        "failed_attempt" -> "Delivery attempted"
        "returned" -> "Returned"
        "in_transit" -> "In transit"
        else -> "Tracking update"
    }
    val last = events.firstOrNull()
    val clock = last?.occurredAt?.let { runCatching { java.time.Instant.parse(it).toString() }.getOrNull() }
        ?: last?.carrierTime?.let { runCatching { java.time.LocalDateTime.parse(it).toString().replace('T', ' ') + " (carrier local time)" }.getOrNull() }
    val text = listOfNotNull(parcel.name?.takeIf { includeName }, status,
        parcel.deliveryDate?.let { if (parcel.status == "delivered") "Delivered $it" else "Expected $it" },
        clock?.let { "Last carrier scan $it" } ?: parcel.lastSyncedAt?.let { "Tracking last checked $it" },
        "Shared ${java.time.LocalDate.now()}").joinToString("\n")
    AlertDialog(onDismissRequest = { preview = false }, title = { Text("Share delivery update") },
        text = { Column {
            Text(text)
            if (parcel.name != null) Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(includeName, onCheckedChange = { includeName = it }); Text("Include parcel name")
            }
        } },
        dismissButton = { TextButton(onClick = { preview = false }) { Text("Cancel") } },
        confirmButton = { TextButton(onClick = {
            val send = android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain")
                .putExtra(android.content.Intent.EXTRA_TEXT, text)
            context.startActivity(android.content.Intent.createChooser(send, "Share delivery update"))
            preview = false
        }) { Text("Share") } })
}
