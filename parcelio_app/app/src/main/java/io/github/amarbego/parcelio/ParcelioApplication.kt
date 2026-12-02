package io.github.amarbego.parcelio

import android.app.Application
import io.github.amarbego.parcelio.api.HttpTransport
import io.github.amarbego.parcelio.auth.CloudflareAccess
import io.github.amarbego.parcelio.data.ConnectionStore
import io.github.amarbego.parcelio.data.ServerClient
import io.github.amarbego.parcelio.notifications.BackgroundAlerts
import io.github.amarbego.parcelio.notifications.PushEnrollment

class ParcelioApplication : Application() {
    internal val transport by lazy { HttpTransport() }
    internal val store by lazy { ConnectionStore(this) }
    internal val gateway by lazy { CloudflareAccess(transport) }
    internal val server by lazy { ServerClient(transport, store, gateway) }
    internal val push by lazy { PushEnrollment(this, store, server) }
    internal val backgroundAlerts by lazy { BackgroundAlerts(this, store, server) }
}
