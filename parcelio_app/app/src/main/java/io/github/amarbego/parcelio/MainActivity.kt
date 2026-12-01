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

class MainActivity : ComponentActivity() {
    private val model: MainViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) model.receiveCallback(intent.data)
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

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        model.receiveCallback(intent.data)
    }
}
