package io.github.amarbego.parcelio

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.github.amarbego.parcelio.api.CompatibilityStatus
import io.github.amarbego.parcelio.api.DeviceAccount
import io.github.amarbego.parcelio.api.InstanceUrl
import io.github.amarbego.parcelio.api.NewShipment
import io.github.amarbego.parcelio.api.ParcelioApi
import io.github.amarbego.parcelio.api.ParcelioApiError
import io.github.amarbego.parcelio.api.ServerCompatibility
import io.github.amarbego.parcelio.api.Shipment
import io.github.amarbego.parcelio.api.ShipmentDetail
import io.github.amarbego.parcelio.api.ShipmentSection
import io.github.amarbego.parcelio.auth.APP_SCHEME
import io.github.amarbego.parcelio.auth.AccessGrant
import io.github.amarbego.parcelio.auth.AccessRegistrationUnavailable
import io.github.amarbego.parcelio.auth.AccessSetupException
import io.github.amarbego.parcelio.auth.AccessSignInRequired
import io.github.amarbego.parcelio.auth.PendingPairing
import io.github.amarbego.parcelio.auth.validNonce
import io.github.amarbego.parcelio.data.Connection
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import okhttp3.HttpUrl

internal data class AppState(
    val starting: Boolean = true,
    val origin: String? = null,
    val connected: Boolean = false,
    val waitingForBrowser: Boolean = false,
    val gatewaySignInRequired: Boolean = false,
    val busy: Boolean = false,
    val account: DeviceAccount? = null,
    val compatibility: ServerCompatibility? = null,
    val checkingServer: Boolean = false,
    val connectionError: String? = null,
    val cloudflareSetupHelp: Boolean = false,
    val section: ShipmentSection = ShipmentSection.Active,
    val shipments: List<Shipment> = emptyList(),
    val loadingShipments: Boolean = false,
    val listError: String? = null,
    val detail: ShipmentDetail? = null,
    val loadingDetail: Boolean = false,
    val detailError: String? = null,
    val addError: String? = null,
) {
    val compatibilityStatus get() = compatibility?.status(BuildConfig.VERSION_CODE) ?: CompatibilityStatus.Compatible
    val serverSupportsPush get() = compatibility?.supports("android_push") != false
    val serverSupportsBackgroundAlerts get() = compatibility?.supports("android_alert_polling") == true
}

internal class MainViewModel(application: Application) : AndroidViewModel(application) {
    private val services = application as ParcelioApplication
    private val transport = services.transport
    private val store = services.store
    private val gateway = services.gateway
    private val server = services.server
    private val push = services.push
    private val backgroundAlerts = services.backgroundAlerts
    val pushSettings = push.settings
    val backgroundAlertSettings = backgroundAlerts.settings
    private val mutableState = MutableStateFlow(AppState())
    val state = mutableState.asStateFlow()

    private val browserRequests = Channel<Uri>(Channel.BUFFERED)
    val browserUrls = browserRequests.receiveAsFlow()
    private val notificationRequests = Channel<Long>(Channel.BUFFERED)
    val requestedShipments = notificationRequests.receiveAsFlow()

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
                    waitingForBrowser = saved.pending?.current(System.currentTimeMillis()) == true ||
                        saved.accessRequest?.current(System.currentTimeMillis()) == true,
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

        store.savePending(null)
        mutableState.update { it.copy(origin = origin.toString(), compatibility = null, waitingForBrowser = false) }
        try {
            preparePairing(origin)
        } catch (error: ParcelioApiError) {
            when {
                gateway.isManagedChallenge(error) -> beginAccess(origin, challenge = error)
                gateway.isBrowserOnlyChallenge(error) -> throw AccessSetupException()
                else -> throw error
            }
        }
    }

    fun signInToGateway() = connectionAction {
        val current = connection ?: return@connectionAction
        val origin = checkNotNull(InstanceUrl.parse(current.origin, BuildConfig.DEBUG))
        if (store.readConnection()?.access != null) {
            beginAccess(origin, current)
        } else {
            try {
                val api = ParcelioApi(transport, origin, deviceToken = current.token)
                val compatibility = api.compatibility()
                if (compatibility?.status(BuildConfig.VERSION_CODE)?.blocking != true) api.session()
                mutableState.update { it.copy(gatewaySignInRequired = false) }
                loadHome()
            } catch (error: ParcelioApiError) {
                if (gateway.isBrowserOnlyChallenge(error)) throw AccessSetupException()
                if (!gateway.isManagedChallenge(error)) throw error
                beginAccess(origin, current, error)
            }
        }
    }

    private suspend fun beginAccess(
        origin: HttpUrl,
        current: Connection? = null,
        challenge: ParcelioApiError? = null,
    ) {
        val access = store.readConnection()?.takeIf { current?.token == it.token }?.access
        val pending = gateway.begin(origin, access?.registration, challenge)
        store.saveAccessRequest(pending)
        mutableState.update { it.copy(origin = pending.origin, waitingForBrowser = true) }
        browserRequests.send(Uri.parse(pending.browserUrl().toString()))
    }

    private suspend fun preparePairing(origin: HttpUrl, access: AccessGrant? = null) {
        val api = ParcelioApi(transport, origin, gateToken = access?.token)
        val compatibility = api.compatibility()
        mutableState.update { it.copy(compatibility = compatibility, waitingForBrowser = false) }
        if (mutableState.value.compatibilityStatus.blocking) {
            store.savePending(null)
            return
        }
        api.checkPairingAccess()

        val pending = PendingPairing.start(origin, System.currentTimeMillis(), access)
        store.savePending(pending)
        mutableState.update { it.copy(origin = pending.origin, waitingForBrowser = true) }
        browserRequests.send(Uri.parse(pending.approvalUrl(origin).toString()))
    }

    fun receiveCallback(uri: Uri?) {
        if (uri == null || uri.isOpaque || uri.scheme != APP_SCHEME || uri.authority != null ||
            uri.fragment != null) return
        val state = uri.getQueryParameters("state").singleOrNull() ?: return
        if (!validNonce(state)) return
        val code = uri.getQueryParameters("code").singleOrNull()

        when (uri.path) {
            "/pair" -> if (code != null && validNonce(code)) finishPairing(code, state)
            "/access" -> finishAccess(code, state)
        }
    }

    private fun finishAccess(code: String?, state: String) = connectionAction {
        val pending = store.read().accessRequest ?: return@connectionAction
        if (pending.state != state) return@connectionAction
        if (!pending.current(System.currentTimeMillis()) || code.isNullOrBlank() || code.length > 2048) {
            mutableState.update { it.copy(waitingForBrowser = false) }
            throw AccessSignInRequired()
        }
        val grant = gateway.exchange(pending, code)
        val current = connection
        if (current != null) {
            if (current.origin != pending.origin) return@connectionAction
            server.acceptGrant(current, grant)
            mutableState.update { it.copy(gatewaySignInRequired = false, waitingForBrowser = false) }
            loadHome()
            backgroundAlerts.checkSoon(force = true)
        } else {
            val origin = InstanceUrl.parse(pending.origin, false) ?: return@connectionAction
            store.savePending(null)
            mutableState.update { it.copy(waitingForBrowser = false) }
            preparePairing(origin, grant)
        }
    }

    private fun finishPairing(code: String, state: String) = connectionAction {
        if (connection != null) return@connectionAction
        val pending = store.read().pending ?: return@connectionAction
        if (pending.state != state) return@connectionAction
        if (!pending.current(System.currentTimeMillis())) {
            store.savePending(null)
            mutableState.update { it.copy(waitingForBrowser = false, connectionError = "Start a new pairing request.") }
            return@connectionAction
        }
        val origin = InstanceUrl.parse(pending.origin, BuildConfig.DEBUG) ?: return@connectionAction
        val grant = pending.access?.let {
            if (it.expiring(System.currentTimeMillis())) gateway.refresh(it) else it
        }
        val token = ParcelioApi(transport, origin, gateToken = grant?.token).exchange(code, pending.verifier)
        val connected = Connection(origin.toString(), token, grant)
        store.saveConnection(connected)
        connection = connected
        mutableState.update { it.copy(connected = true, waitingForBrowser = false) }
        loadHome()
    }

    fun browserUnavailable() {
        mutableState.update { it.copy(connectionError = "Install a browser to approve this connection.") }
    }

    fun distributors() = push.distributors()

    fun enableNotifications(distributor: String) = connectionAction {
        if (usableConnection() == null || !mutableState.value.serverSupportsPush) return@connectionAction
        if (backgroundAlertSettings.first() != null) return@connectionAction
        val key = mutableState.value.account?.pushPublicKey ?: return@connectionAction
        push.enroll(distributor, key)
    }

    fun enableBackgroundAlerts() = connectionAction {
        val current = usableConnection() ?: return@connectionAction
        if (!mutableState.value.serverSupportsBackgroundAlerts || pushSettings.first() != null) return@connectionAction
        try {
            backgroundAlerts.enable(current)
        } catch (e: Exception) {
            if (checkFailure(current, e)) throw e
        }
    }

    fun disableBackgroundAlerts() = connectionAction {
        backgroundAlerts.disable()
    }

    fun checkBackgroundAlerts() = connectionAction {
        backgroundAlerts.checkSoon(force = true)
    }

    fun appResumed() {
        viewModelScope.launch {
            startup.join()
            try {
                if (connection != null) backgroundAlerts.checkSoon()
            } catch (_: IOException) {
                // The periodic worker will retry when local storage is available.
            }
        }
    }

    fun disableNotifications() = connectionAction {
        val current = usableConnection() ?: return@connectionAction
        try {
            push.disable(current)
        } catch (e: Exception) {
            if (checkFailure(current, e)) throw e
        }
    }

    fun openNotification(instance: String, shipment: Long) {
        if (shipment <= 0) return
        viewModelScope.launch {
            startup.join()
            if (connection != null && !mutableState.value.compatibilityStatus.blocking &&
                (push.canNotify(instance) || backgroundAlerts.canNotify(instance))
            ) {
                notificationRequests.send(shipment)
            }
        }
    }

    fun selectSection(section: ShipmentSection) {
        if (state.value.section == section && state.value.loadingShipments) return
        val current = usableConnection() ?: return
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
                val shipments = server.call(current) { it.parcels(section) }
                if (current == connection) mutableState.update { it.copy(shipments = shipments, loadingShipments = false) }
            } catch (e: Exception) {
                if (checkFailure(current, e)) {
                    mutableState.update { it.copy(listError = message(e), loadingShipments = false) }
                }
            }
        }
    }

    fun reloadShipments() = loadHome()

    fun loadDetail(id: Long) {
        val current = usableConnection() ?: return
        detailJob?.cancel()
        mutableState.update {
            it.copy(detail = it.detail?.takeIf { detail -> detail.parcel.id == id }, loadingDetail = true, detailError = null)
        }
        detailJob = viewModelScope.launch {
            try {
                val detail = server.call(current) { it.parcel(id) }
                if (current == connection) mutableState.update { it.copy(detail = detail, loadingDetail = false) }
            } catch (e: Exception) {
                if (checkFailure(current, e)) {
                    mutableState.update { it.copy(detailError = message(e), loadingDetail = false) }
                }
            }
        }
    }

    fun requestRefresh(id: Long, onQueued: () -> Unit) {
        val current = usableConnection() ?: return
        detailJob?.cancel()
        mutableState.update { it.copy(loadingDetail = true, detailError = null) }
        detailJob = viewModelScope.launch {
            try {
                server.call(current) { it.refresh(id) }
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
        val current = usableConnection() ?: return@connectionAction
        mutableState.update { it.copy(addError = null) }
        try {
            val created = server.call(current) { it.create(parcel) }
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
            server.call(current) { it.disconnect() }
        } catch (e: Exception) {
            if (checkFailure(current, e)) throw e
            return@connectionAction
        }
        clearConnection()
    }

    fun forgetIncompatibleConnection() = connectionAction {
        if (mutableState.value.compatibilityStatus.blocking) clearConnection()
    }

    private fun loadHome() = refreshAccount(checkCompatibility = true)

    fun reloadAccount() = refreshAccount(checkCompatibility = false)

    private fun refreshAccount(checkCompatibility: Boolean) {
        val current = connection ?: return
        if (mutableState.value.checkingServer || (!checkCompatibility && accountJob?.isActive == true)) return
        if (checkCompatibility) {
            accountJob?.cancel()
            listJob?.cancel()
            mutableState.update {
                it.copy(checkingServer = true, loadingShipments = true, listError = null, connectionError = null)
            }
        }
        accountJob = viewModelScope.launch {
            try {
                if (checkCompatibility) {
                    val compatibility = server.call(current) { it.compatibility() }
                    if (current != connection) return@launch
                    if (compatibility?.status(BuildConfig.VERSION_CODE)?.blocking == true) {
                        detailJob?.cancel()
                        mutableState.update {
                            it.copy(
                                compatibility = compatibility, checkingServer = false, account = null,
                                shipments = emptyList(), detail = null, loadingShipments = false, loadingDetail = false,
                            )
                        }
                        return@launch
                    }
                    mutableState.update { it.copy(compatibility = compatibility) }
                }
                val account = server.call(current) { it.session() }
                if (current == connection) {
                    mutableState.update { it.copy(account = account) }
                    if (checkCompatibility) {
                        mutableState.update { it.copy(checkingServer = false, loadingShipments = false) }
                        selectSection(mutableState.value.section)
                    }
                }
            } catch (e: Exception) {
                if (checkFailure(current, e) && checkCompatibility) {
                    mutableState.update {
                        it.copy(
                            checkingServer = false, loadingShipments = false,
                            listError = message(e), connectionError = message(e),
                        )
                    }
                }
            }
        }
    }

    private fun usableConnection() = connection?.takeUnless {
        val current = mutableState.value
        current.checkingServer || current.gatewaySignInRequired || current.compatibilityStatus.blocking
    }

    private suspend fun checkFailure(current: Connection, error: Exception): Boolean {
        if (error is CancellationException) throw error
        if (current != connection) return false
        if (error is ParcelioApiError && error.code == "device_unauthorized") {
            clearConnection("This device’s session ended. Connect again.")
            return false
        }
        if (error is AccessSignInRequired ||
            (error is ParcelioApiError && (gateway.isManagedChallenge(error) || gateway.isBrowserOnlyChallenge(error)))
        ) {
            mutableState.update {
                it.copy(
                    gatewaySignInRequired = true, account = null, shipments = emptyList(), detail = null,
                    checkingServer = false, loadingShipments = false, loadingDetail = false,
                )
            }
            return false
        }
        return true
    }

    private suspend fun clearConnection(error: String? = null) {
        connection = null
        val current = mutableState.value
        mutableState.value = AppState(starting = false, origin = current.origin, connectionError = error)
        store.saveConnection(null)
        push.forgetLocal()
        backgroundAlerts.disable()
    }

    private fun connectionAction(block: suspend () -> Unit) {
        viewModelScope.launch {
            startup.join()
            if (mutableState.value.busy) return@launch
            mutableState.update { it.copy(busy = true, connectionError = null, cloudflareSetupHelp = false) }
            try {
                block()
            } catch (e: Exception) {
                mutableState.update {
                    it.copy(
                        connectionError = message(e),
                        cloudflareSetupHelp = e is AccessRegistrationUnavailable || e is AccessSetupException,
                    )
                }
            } finally {
                mutableState.update { it.copy(busy = false) }
            }
        }
    }

    private fun message(error: Exception): String {
        if (error is CancellationException) throw error
        if (error is IOException) return "Couldn’t reach your instance. Check the address and network."
        if (error is AccessRegistrationUnavailable) {
            return "Cloudflare Access was found. Enable dynamic client registration and allow the Parcelio Android callback."
        }
        if (error is AccessSetupException) {
            return "Couldn’t read this hostname’s Cloudflare Managed OAuth configuration."
        }
        if (error is AccessSignInRequired) return "Complete Cloudflare Access sign-in and try again."
        if (error !is ParcelioApiError) return "Parcelio couldn’t complete this action. Try again."
        return when (error.code) {
            "invalid_pairing" -> "This pairing request expired or was used. Start a new request."
            "invalid_parcel" -> error.fields.values.flatten().firstOrNull()?.let { "Tracking number $it." }
                ?: "Check the shipment details."
            "parcel_not_found" -> "This shipment is unavailable."
            "parcel_archived" -> "Archived shipments aren’t refreshed."
            "invalid_response" -> "The server returned an unexpected response."
            else -> when (error.status) {
                302, 303, 307, 308, 401, 403 ->
                    "An access gateway blocked the app without offering a supported sign-in."
                404 -> "Couldn’t find the Parcelio Android API. Check the address or update the Parcelio server."
                else -> "Parcelio couldn’t complete the request. Try again."
            }
        }
    }
}
