package io.github.amarbego.parcelio.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.amarbego.parcelio.R
import kotlin.math.max
import kotlin.math.min

private val dark = darkColorScheme(
    onBackground = Color(0xFFF6F5F4), onSurface = Color(0xFFF6F5F4),
    surface = Color(0xFF37383A), surfaceBright = Color(0xFF434447),
    surfaceContainerLowest = Color(0xFF191A1C), surfaceContainerLow = Color(0xFF2C2D2F),
    surfaceContainer = Color(0xFF37383A), surfaceContainerHigh = Color(0xFF3E3F42),
    surfaceContainerHighest = Color(0xFF494A4D), surfaceVariant = Color(0xFF414245),
    onSurfaceVariant = Color(0xFFBFC0C5), outline = Color(0xFF86878D), outlineVariant = Color(0xFF505155),
    secondary = Color(0xFFD4D4D8), onSecondary = Color(0xFF222326),
    secondaryContainer = Color(0xFF494A4D), onSecondaryContainer = Color(0xFFF6F5F4),
    error = Color(0xFFFFADA5), errorContainer = Color(0xFF493232), onErrorContainer = Color(0xFFFFDAD6),
    inverseSurface = Color(0xFFEBEBED), inverseOnSurface = Color(0xFF252629),
)

private val light = lightColorScheme(
    onBackground = Color(0xFF202124), onSurface = Color(0xFF202124),
    surface = Color.White, surfaceBright = Color.White,
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFFAFAFB),
    surfaceContainer = Color.White, surfaceContainerHigh = Color(0xFFEEEEF0),
    surfaceContainerHighest = Color(0xFFE4E4E7), surfaceVariant = Color(0xFFEEEEF0),
    onSurfaceVariant = Color(0xFF5C5D64), outline = Color(0xFF83848B), outlineVariant = Color(0xFFD4D4D8),
    secondary = Color(0xFF515259), onSecondary = Color.White,
    secondaryContainer = Color(0xFFE6E6E9), onSecondaryContainer = Color(0xFF26272A),
    error = Color(0xFFAB302C), errorContainer = Color(0xFFFFEBE8), onErrorContainer = Color(0xFF7A2522),
    inverseSurface = Color(0xFF303134), inverseOnSurface = Color.White,
)

private val type = Typography(
    headlineMedium = TextStyle(fontSize = 32.sp, lineHeight = 38.sp, letterSpacing = (-1).sp, fontWeight = FontWeight.Bold),
    headlineSmall = TextStyle(fontSize = 25.sp, lineHeight = 31.sp, letterSpacing = (-0.6).sp, fontWeight = FontWeight.Bold),
    titleLarge = TextStyle(fontSize = 21.sp, lineHeight = 27.sp, letterSpacing = (-0.4).sp, fontWeight = FontWeight.SemiBold),
    titleMedium = TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold),
    titleSmall = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold),
    bodyLarge = TextStyle(fontSize = 16.sp, lineHeight = 23.sp),
    bodyMedium = TextStyle(fontSize = 14.sp, lineHeight = 20.sp),
    labelLarge = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold),
)

private val shapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp), small = RoundedCornerShape(8.dp),
    medium = RoundedCornerShape(12.dp), large = RoundedCornerShape(16.dp), extraLarge = RoundedCornerShape(20.dp),
)
private val hex = Regex("#[0-9a-fA-F]{6}")

// Site accents can be any RGB color. Keep text legible even for a white or black swatch.
private fun Color.readableAgainst(background: Color, toward: Color): Color {
    val bg = background.luminance()
    for (step in 0..20) {
        val ink = lerp(this, toward, step / 20f)
        val fg = ink.luminance()
        if ((max(fg, bg) + 0.05f) / (min(fg, bg) + 0.05f) >= 4.5f) return ink
    }
    return toward
}

@Composable
internal fun ParcelioTheme(accent: String?, content: @Composable () -> Unit) {
    val night = isSystemInDarkTheme()
    val canvas = colorResource(R.color.parcelio_window)
    val colors = remember(night, accent, canvas) {
        val base = if (night) dark else light
        val seed = accent?.takeIf { hex.matches(it) }?.let { Color(0xFF000000 or it.drop(1).toLong(16)) }
            ?: Color(0xFF268761)
        val foreground = seed.readableAgainst(base.surfaceVariant, if (night) Color.White else Color.Black)
        val fill = seed.readableAgainst(Color.White, Color.Black)
        base.copy(
            background = canvas, surfaceDim = canvas,
            primary = foreground, onPrimary = if (night) Color.Black else Color.White,
            primaryContainer = fill, onPrimaryContainer = Color.White, surfaceTint = Color.Transparent,
            inversePrimary = seed.readableAgainst(base.inverseSurface, if (night) Color.Black else Color.White),
            tertiary = base.secondary, onTertiary = base.onSecondary,
            tertiaryContainer = base.secondaryContainer, onTertiaryContainer = base.onSecondaryContainer,
        )
    }
    MaterialTheme(colorScheme = colors, typography = type, shapes = shapes, content = content)
}
