package io.github.amarbego.parcelio

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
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
            ParcelioTheme {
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
        if (intent.action == OPEN_SHIPMENT) {
            val instance = intent.getStringExtra(PUSH_INSTANCE) ?: return
            model.openNotification(instance, intent.getLongExtra(SHIPMENT_ID, 0))
        } else {
            model.receiveCallback(intent.data)
        }
    }
}
