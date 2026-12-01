package io.github.amarbego.parcelio.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val lightPine = lightColorScheme(
    primary = Color(0xFF246749),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFD6F1E1),
    onPrimaryContainer = Color(0xFF133C2A),
    background = Color(0xFFF6F8F5),
    onBackground = Color(0xFF181E1A),
    surface = Color(0xFFFCFDFB),
    onSurface = Color(0xFF181E1A),
    surfaceVariant = Color(0xFFE5EDE6),
    onSurfaceVariant = Color(0xFF46534B),
    outline = Color(0xFF738278),
)

private val darkPine = darkColorScheme(
    primary = Color(0xFF8DD5AF),
    onPrimary = Color(0xFF073723),
    primaryContainer = Color(0xFF244E39),
    onPrimaryContainer = Color(0xFFD4F1E2),
    background = Color(0xFF171D19),
    onBackground = Color(0xFFE7EEE9),
    surface = Color(0xFF202923),
    onSurface = Color(0xFFE7EEE9),
    surfaceVariant = Color(0xFF303D34),
    onSurfaceVariant = Color(0xFFC0CCC3),
    outline = Color(0xFF899D90),
)

@Composable
internal fun ParcelioTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) darkPine else lightPine, content = content)
}
