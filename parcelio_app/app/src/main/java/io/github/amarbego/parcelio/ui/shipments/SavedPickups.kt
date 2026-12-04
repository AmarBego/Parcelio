package io.github.amarbego.parcelio.ui.shipments

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.api.ShipmentDetail
import io.github.amarbego.parcelio.data.OfflinePickup
import io.github.amarbego.parcelio.ui.*
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun SavePickupButton(detail: ShipmentDetail, saved: Boolean, model: MainViewModel, notify: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    TextButton(onClick = {
        if (saved) model.removePickup(detail.parcel.id)
        else scope.launch {
            try { model.savePickup(detail); notify("Pickup code saved on this phone.") }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { notify("Couldn’t save this code. Check the collection deadline.") }
        }
    }) { Text(if (saved) "Remove offline pickup code" else "Save for offline pickup") }
}

@Composable
internal fun SavedPickups(cards: List<OfflinePickup>, remove: (Long) -> Unit, back: () -> Unit) {
    Box(Modifier.fillMaxSize().safeDrawingPadding()) {
        PageColumn {
            TextButton(onClick = back) { Text("Back to Parcelio") }
            PageHeading("Saved pickup codes")
            if (cards.isEmpty()) SupportingText("Your saved codes have expired or been removed.")
            val format = remember { DateTimeFormatter.ofLocalizedDateTime(FormatStyle.SHORT).withZone(ZoneId.systemDefault()) }
            cards.filter { it.expiresAt > System.currentTimeMillis() }.forEach { card -> key(card.id) {
                var revealed by remember(card.code) { mutableStateOf(false) }
                GroupPanel(card.number) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        card.point?.let { Text(it) }
                        val updated = runCatching { format.format(Instant.parse(card.updatedAt)) }.getOrDefault(card.updatedAt)
                        SupportingText("Last updated $updated · Expires ${format.format(Instant.ofEpochMilli(card.expiresAt))}")
                        if (revealed) Text(card.code, style = MaterialTheme.typography.headlineSmall)
                        TextButton(onClick = { revealed = !revealed }) { Text(if (revealed) "Hide pickup code" else "Show pickup code") }
                        TextButton(onClick = { remove(card.id) }) { Text("Remove from this phone") }
                    }
                }
            } }
        }
    }
}
