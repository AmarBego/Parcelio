package io.github.amarbego.parcelio

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.github.amarbego.parcelio.api.DeviceAccount
import io.github.amarbego.parcelio.api.HttpTransport
import io.github.amarbego.parcelio.api.InstanceUrl
import io.github.amarbego.parcelio.api.NewShipment
import io.github.amarbego.parcelio.api.ParcelioApi
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.ShipmentDetail
import io.github.amarbego.parcelio.api.ShipmentSection
import io.github.amarbego.parcelio.auth.APP_SCHEME
import io.github.amarbego.parcelio.auth.PendingPairing
import io.github.amarbego.parcelio.auth.validNonce
import io.github.amarbego.parcelio.data.Connection
import io.github.amarbego.parcelio.data.ConnectionStore
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

internal data class AppState(
    val starting: Boolean = true,
    val origin: String? = null,
    val connected: Boolean = false,
    val waitingForBrowser: Boolean = false,
    val busy: Boolean = false,
    val account: DeviceAccount? = null,
    val connectionError: String? = null,
    val section: ShipmentSection = ShipmentSection.Active,
    val shipments: List<Shipment> = emptyList(),
    val loadingShipments: Boolean = false,
    val listError: String? = null,
    val detail: ShipmentDetail? = null,
    val loadingDetail: Boolean = false,
    val detailError: String? = null,
    val addError: String? = null,
)

internal class MainViewModel(application: Application) : AndroidViewModel(application) {
    private val transport = HttpTransport()
    private val store = ConnectionStore(application)
    private val mutableState = MutableStateFlow(AppState())
    val state = mutableState.asStateFlow()

    private val browserRequests = Channel<Uri>(Channel.BUFFERED)
    val browserUrls = browserRequests.receiveAsFlow()

    private var connection: Connection? = null
    private var accountJob: Job? = null
    private var listJob: Job? = null
    private var detailJob: Job? = null

    private val startup = viewModelScope.launch {
        try {
            val saved = store.read()
            connection = saved.connection
            mutableState.update {
                it.copy(
                    starting = false,
                    origin = saved.lastOrigin,
                    connected = connection != null,
                    waitingForBrowser = saved.pending?.current(System.currentTimeMillis()) == true,
                )
            }
            if (connection != null) loadHome()
        } catch (e: Exception) {
            mutableState.update { it.copy(starting = false, connectionError = message(e)) }
        }
    }

    fun connect(address: String) = connectionAction {
        val origin = InstanceUrl.parse(address, BuildConfig.DEBUG)
        if (origin == null) {
            mutableState.update { it.copy(connectionError = "Enter your server’s HTTPS address.") }
            return@connectionAction
        }

        val pending = PendingPairing.start(origin, System.currentTimeMillis())
        store.savePending(pending)
        mutableState.update { it.copy(origin = pending.origin, waitingForBrowser = true) }
        browserRequests.send(Uri.parse(pending.approvalUrl(origin).toString()))
    }

    fun receiveCallback(uri: Uri?) {
        if (uri == null || uri.scheme != APP_SCHEME || uri.authority != null || uri.path != "/pair" ||
            uri.fragment != null
        ) return
        val code = uri.getQueryParameters("code").singleOrNull() ?: return
        val state = uri.getQueryParameters("state").singleOrNull() ?: return
        if (!validNonce(code) || !validNonce(state)) return

        connectionAction {
            if (connection != null) return@connectionAction
            val pending = store.read().pending ?: return@connectionAction
            if (pending.state != state) return@connectionAction
            if (!pending.current(System.currentTimeMillis())) {
                store.savePending(null)
                mutableState.update { it.copy(waitingForBrowser = false, connectionError = "Start a new pairing request.") }
                return@connectionAction
            }
            val origin = InstanceUrl.parse(pending.origin, BuildConfig.DEBUG) ?: return@connectionAction
            val token = ParcelioApi(transport, origin).exchange(code, pending.verifier)
            val connected = Connection(origin.toString(), token)
            store.saveConnection(connected)
            connection = connected
            mutableState.update { it.copy(connected = true, waitingForBrowser = false) }
            loadHome()
        }
    }

    fun browserUnavailable() {
        mutableState.update { it.copy(connectionError = "Install a browser to approve this connection.") }
    }

    fun selectSection(section: ShipmentSection) {
        if (state.value.section == section && state.value.loadingShipments) return
        val current = connection ?: return
        listJob?.cancel()
        mutableState.update {
            it.copy(
                section = section,
                shipments = if (it.section == section) it.shipments else emptyList(),
                loadingShipments = true,
                listError = null,
            )
        }
        listJob = viewModelScope.launch {
            try {
                val shipments = api(current).parcels(section)
                if (current == connection) mutableState.update { it.copy(shipments = shipments, loadingShipments = false) }
            } catch (e: Exception) {
                if (checkFailure(current, e)) {
                    mutableState.update { it.copy(listError = message(e), loadingShipments = false) }
                }
            }
        }
    }

    fun reloadShipments() = selectSection(state.value.section)

    fun loadDetail(id: Long) {
        val current = connection ?: return
        detailJob?.cancel()
        mutableState.update {
            it.copy(detail = it.detail?.takeIf { detail -> detail.parcel.id == id }, loadingDetail = true, detailError = null)
        }
        detailJob = viewModelScope.launch {
            try {
                val detail = api(current).parcel(id)
                if (current == connection) mutableState.update { it.copy(detail = detail, loadingDetail = false) }
            } catch (e: Exception) {
                if (checkFailure(current, e)) {
                    mutableState.update { it.copy(detailError = message(e), loadingDetail = false) }
                }
            }
        }
    }

    fun requestRefresh(id: Long, onQueued: () -> Unit) {
        val current = connection ?: return
        detailJob?.cancel()
        mutableState.update { it.copy(loadingDetail = true, detailError = null) }
        detailJob = viewModelScope.launch {
            try {
                api(current).refresh(id)
                if (current == connection) {
                    mutableState.update { it.copy(loadingDetail = false) }
                    onQueued()
                }
            } catch (e: Exception) {
                if (checkFailure(current, e)) {
                    mutableState.update { it.copy(detailError = message(e), loadingDetail = false) }
                }
            }
        }
    }

    fun addShipment(parcel: NewShipment, onAdded: (Long) -> Unit) = connectionAction {
        val current = connection ?: return@connectionAction
        mutableState.update { it.copy(addError = null) }
        try {
            val created = api(current).create(parcel)
            if (current == connection) {
                selectSection(ShipmentSection.Active)
                onAdded(created.id)
            }
        } catch (e: Exception) {
            if (checkFailure(current, e)) mutableState.update { it.copy(addError = message(e)) }
        }
    }

    fun disconnect() = connectionAction {
        val current = connection ?: return@connectionAction
        try {
            api(current).disconnect()
        } catch (e: ParcelioApiError) {
            if (e.code != "device_unauthorized") throw e
        }
        clearConnection()
    }

    private fun loadHome() {
        val current = connection ?: return
        accountJob?.cancel()
        accountJob = viewModelScope.launch {
            try {
                val account = api(current).session()
                if (current == connection) mutableState.update { it.copy(account = account) }
            } catch (e: Exception) {
                checkFailure(current, e)
            }
        }
        reloadShipments()
    }

    private suspend fun checkFailure(current: Connection, error: Exception): Boolean {
        if (error is CancellationException) throw error
        if (current != connection) return false
        if (error is ParcelioApiError && error.code == "device_unauthorized") {
            clearConnection("This device’s session ended. Connect again.")
            return false
        }
        return true
    }

    private suspend fun clearConnection(error: String? = null) {
        connection = null
        val current = mutableState.value
        mutableState.value = AppState(starting = false, origin = current.origin, connectionError = error)
        store.saveConnection(null)
    }

    private fun api(current: Connection): ParcelioApi {
        val origin = checkNotNull(InstanceUrl.parse(current.origin, BuildConfig.DEBUG))
        return ParcelioApi(transport, origin, deviceToken = current.token)
    }

    private fun connectionAction(block: suspend () -> Unit) {
        viewModelScope.launch {
            startup.join()
            if (mutableState.value.busy) return@launch
            mutableState.update { it.copy(busy = true, connectionError = null) }
            try {
                block()
            } catch (e: Exception) {
                mutableState.update { it.copy(connectionError = message(e)) }
            } finally {
                mutableState.update { it.copy(busy = false) }
            }
        }
    }

    private fun message(error: Exception): String {
        if (error is CancellationException) throw error
        if (error is IOException) return "Couldn’t reach your instance. Check the address and network."
        if (error !is ParcelioApiError) return "Parcelio couldn’t complete this action. Try again."
        return when (error.code) {
            "invalid_pairing" -> "This pairing request expired or was used. Start a new request."
            "invalid_parcel" -> error.fields.values.flatten().firstOrNull()?.let { "Tracking number $it." }
                ?: "Check the shipment details."
            "parcel_not_found" -> "This shipment is unavailable."
            "parcel_archived" -> "Archived shipments aren’t refreshed."
            "invalid_response" -> "The server returned an unexpected response."
            else -> when (error.status) {
                302, 303, 307, 308, 401, 403 -> "Your instance’s access gateway blocked the app."
                404 -> "This server doesn’t provide the Parcelio Android API."
                else -> "Parcelio couldn’t complete the request. Try again."
            }
        }
    }
}
