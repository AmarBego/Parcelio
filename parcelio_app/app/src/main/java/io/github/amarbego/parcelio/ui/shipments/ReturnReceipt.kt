package io.github.amarbego.parcelio.ui.shipments

import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.dp
import io.github.amarbego.parcelio.AppState
import io.github.amarbego.parcelio.MainViewModel
import io.github.amarbego.parcelio.api.ShipmentDetail
import io.github.amarbego.parcelio.api.WorkChoice
import io.github.amarbego.parcelio.data.ReceiptPhoto
import io.github.amarbego.parcelio.ui.*
import java.time.LocalDate
import java.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
private fun ReceiptImage(photo: ReceiptPhoto) {
    val bitmap by produceState<android.graphics.Bitmap?>(null, photo.image) {
        value = withContext(Dispatchers.Default) {
            if (photo.image.length > 1_398_104) return@withContext null
            val bytes = runCatching { Base64.getDecoder().decode(photo.image) }.getOrNull() ?: return@withContext null
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            if (opts.outWidth !in 1..4096 || opts.outHeight !in 1..4096) return@withContext null
            opts.inJustDecodeBounds = false
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        }
    }
    bitmap?.let { Image(it.asImageBitmap(), "Drop-off receipt", Modifier.fillMaxWidth().heightIn(max = 370.dp)) }
}

@Composable
internal fun ReceiptPanel(detail: ShipmentDetail, model: MainViewModel) {
    val id = detail.parcel.id
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) model.receiveReceipt(uri, id)
    }
    var local by remember(id) { mutableStateOf<ReceiptPhoto?>(null) }
    var displayed by remember(id) { mutableStateOf<ReceiptPhoto?>(null) }
    var error by remember(id) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(id, detail) {
        try { local = model.readReceipt(id, true) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { error = true }
    }
    TextButton(onClick = { picker.launch("image/*") }) { Text("Attach drop-off receipt") }
    local?.let { photo -> TextButton(onClick = { displayed = photo }) { Text("View phone copy · ${photo.date}") } }
    if (detail.hasReceipt) TextButton(onClick = { scope.launch {
        try { displayed = model.readReceipt(id, false); error = false }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { error = true }
    } }) { Text("View saved receipt") }
    if (error) ErrorText("Couldn’t open the receipt.")
    displayed?.let { photo ->
        AlertDialog(onDismissRequest = { displayed = null }, title = { Text("Drop-off receipt") },
            text = { ReceiptImage(photo) }, confirmButton = { TextButton(onClick = { displayed = null }) { Text("Close") } })
    }
}

@Composable
internal fun ReceiptForm(state: AppState, model: MainViewModel, draft: String?, back: () -> Unit,
    open: (Long) -> Unit, notify: (String) -> Unit) {
    var photo by remember(draft) { mutableStateOf<ReceiptPhoto?>(null) }
    var choices by remember(draft) { mutableStateOf<List<WorkChoice>?>(null) }
    var selected by rememberSaveable(draft) { mutableStateOf(model.receiptTarget) }
    var date by rememberSaveable(draft) { mutableStateOf(LocalDate.now().toString()) }
    var error by remember(draft) { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var attempt by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    val supports = state.compatibility?.supports("return_receipts")
    LaunchedEffect(draft, state.checkingServer, supports, attempt) {
        if (draft == null || state.checkingServer) return@LaunchedEffect
        try {
            error = null
            photo = model.draftPhoto(draft)
            if (photo == null) { error = "This shared photo expired. Share it again."; return@LaunchedEffect }
            if (supports == false) { error = "Update your Parcelio server to attach receipts."; return@LaunchedEffect }
            choices = model.receiptChoices()
            if (choices.orEmpty().none { it.id == selected }) selected = choices?.singleOrNull()?.id
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { error = "Couldn’t load your returns. Check your connection and try again." }
    }
    fun save(phoneOnly: Boolean) {
        val id = selected ?: return
        val handle = draft ?: return
        if (busy) return
        busy = true
        scope.launch {
            try { val message = model.storeReceipt(handle, id, date, phoneOnly); notify(message); open(id) }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { error = "Couldn’t save this receipt. Check the date and try again." }
            finally { busy = false }
        }
    }
    PageColumn {
        PageHeading("Attach drop-off receipt")
        photo?.let { ReceiptImage(it) }
        choices?.forEach { choice ->
            FilterChip(selected == choice.id, { selected = choice.id }, label = { Text(choice.name) })
        }
        if (choices?.isEmpty() == true) {
            SupportingText("Open the purchase, then choose Track a return. Your photo will be waiting in the overview.")
            TextButton(onClick = back) { Text("Choose a purchase") }
        }
        if (selected != null && choices.orEmpty().any { it.id == selected }) {
            OutlinedTextField(date, { date = it }, label = { Text("Date handed over") }, placeholder = { Text("YYYY-MM-DD") }, singleLine = true)
            Button(onClick = { save(true) }, enabled = !busy) { Text("Keep photo only on this phone") }
            OutlinedButton(onClick = { save(false) }, enabled = !busy) { Text("Save photo with return on server") }
        }
        error?.let { ErrorText(it); TextButton(onClick = { attempt++ }) { Text("Try again") } }
        TextButton(onClick = { scope.launch { if (draft != null) model.discardReceipt(draft); back() } }, enabled = !busy) { Text("Discard shared photo") }
    }
}
