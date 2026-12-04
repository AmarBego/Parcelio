package io.github.amarbego.parcelio

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import android.view.ViewTreeObserver
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.runtime.LaunchedEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.amarbego.parcelio.ui.ParcelioApp
import io.github.amarbego.parcelio.ui.theme.ParcelioTheme
import io.github.amarbego.parcelio.notifications.OPEN_SHIPMENT
import io.github.amarbego.parcelio.notifications.PUSH_INSTANCE
import io.github.amarbego.parcelio.notifications.SHIPMENT_ID

class MainActivity : ComponentActivity() {
    private val model: MainViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) handleIntent(intent)
        // Keep the launch window until local storage tells us which screen to draw.
        val decor = window.decorView
        decor.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (model.state.value.starting) return false
                decor.viewTreeObserver.removeOnPreDrawListener(this)
                return true
            }
        })
        setContent {
            val state = model.state.collectAsStateWithLifecycle()
            LaunchedEffect(model) {
                model.browserUrls.collect { url ->
                    try {
                        CustomTabsIntent.Builder().build().launchUrl(this@MainActivity, url)
                    } catch (_: ActivityNotFoundException) {
                        model.browserUnavailable()
                    }
                }
            }
            ParcelioTheme(state.value.accentColor) {
                ParcelioApp(state.value, model)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        model.appResumed()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent) {
        if (intent.action == Intent.ACTION_SEND && intent.type?.startsWith("image/") == true) {
            @Suppress("DEPRECATION")
            val photo = intent.getParcelableExtra<android.net.Uri>(Intent.EXTRA_STREAM)
            if (photo?.scheme == "content") model.receiveReceipt(photo)
        } else if (intent.type == "text/plain" && intent.action in setOf(Intent.ACTION_SEND, Intent.ACTION_PROCESS_TEXT)) {
            val extra = if (intent.action == Intent.ACTION_PROCESS_TEXT) Intent.EXTRA_PROCESS_TEXT else Intent.EXTRA_TEXT
            intent.getCharSequenceExtra(extra)?.let(model::receiveSharedText)
        } else if (intent.action == OPEN_SHIPMENT) {
            val instance = intent.getStringExtra(PUSH_INSTANCE) ?: return
            model.openNotification(instance, intent.getLongExtra(SHIPMENT_ID, -1))
        } else if (intent.action == Intent.ACTION_VIEW) {
            val uri = intent.data
            if (uri?.scheme == "io.github.amarbego.parcelio" && uri.isHierarchical && uri.host == null && uri.path == "/connect") {
                model.suggestServer(uri.getQueryParameter("server"))
            } else model.receiveCallback(uri)
        }
    }
}
