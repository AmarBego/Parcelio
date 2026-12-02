package io.github.amarbego.parcelio.ui

import androidx.annotation.DrawableRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.amarbego.parcelio.R

@Composable
internal fun Glyph(
    @DrawableRes icon: Int,
    size: Dp = 22.dp,
    tint: Color = LocalContentColor.current,
    description: String? = null,
) {
    Icon(painterResource(icon), description, Modifier.size(size), tint = tint)
}

@Composable
internal fun IconAction(@DrawableRes icon: Int, label: String, enabled: Boolean = true, onClick: () -> Unit) {
    IconButton(onClick = onClick, enabled = enabled) { Glyph(icon, description = label) }
}

@Composable
internal fun SuggestedButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    @DrawableRes icon: Int? = null,
) {
    Button(
        onClick = onClick, enabled = enabled, modifier = modifier.heightIn(min = 44.dp),
        shape = MaterialTheme.shapes.small,
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 9.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = MaterialTheme.colorScheme.primaryContainer,
            contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
        ),
    ) {
        if (icon != null) {
            Glyph(icon, 18.dp)
            Spacer(Modifier.width(6.dp))
        }
        Text(label)
    }
}

@Composable
internal fun Brand(showName: Boolean = true) {
    val colors = MaterialTheme.colorScheme
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
        Box(
            Modifier.size(32.dp).background(colors.primaryContainer, MaterialTheme.shapes.small),
            contentAlignment = Alignment.Center,
        ) { Glyph(R.drawable.ic_cube, 23.dp, colors.onPrimaryContainer, if (showName) null else "Parcelio") }
        if (showName) Text(
            buildAnnotatedString {
                append("parcelio")
                withStyle(SpanStyle(color = colors.primary)) { append(".") }
            },
            fontSize = 24.sp, fontWeight = FontWeight.Bold, letterSpacing = (-1.1).sp,
        )
    }
}

@Composable
internal fun PageColumn(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp, vertical = 22.dp),
        verticalArrangement = Arrangement.spacedBy(22.dp),
        content = content,
    )
}

@Composable
internal fun PageHeading(title: String, subtitle: String? = null) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium)
        subtitle?.let { SupportingText(it) }
    }
}

@Composable
internal fun SupportingText(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
internal fun GroupTitle(title: String) {
    Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
}

@Composable
internal fun GroupPanel(title: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
        title?.let { GroupTitle(it) }
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = MaterialTheme.shapes.medium,
            color = MaterialTheme.colorScheme.surface,
            border = BorderStroke(Dp.Hairline, MaterialTheme.colorScheme.outlineVariant),
        ) { Column(content = content) }
    }
}

@Composable
internal fun RowDivider(inset: Dp = 54.dp) {
    HorizontalDivider(Modifier.padding(start = inset), thickness = Dp.Hairline, color = MaterialTheme.colorScheme.outlineVariant)
}

@Composable
internal fun PreferenceRow(
    @DrawableRes icon: Int,
    title: String,
    detail: String? = null,
    onClick: (() -> Unit)? = null,
    enabled: Boolean = true,
    destructive: Boolean = false,
    @DrawableRes endIcon: Int = R.drawable.ic_chevron_right,
) {
    val colors = MaterialTheme.colorScheme
    val ink = when {
        !enabled -> colors.onSurface.copy(alpha = 0.45f)
        destructive -> colors.error
        else -> colors.onSurface
    }
    val action = if (onClick != null) Modifier.clickable(enabled = enabled, role = Role.Button, onClick = onClick) else Modifier
    Row(
        Modifier.fillMaxWidth().then(action).heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Glyph(icon, 22.dp, if (destructive || !enabled) ink else colors.onSurfaceVariant)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = ink, style = MaterialTheme.typography.titleMedium)
            detail?.let { SupportingText(it) }
        }
        if (onClick != null) Glyph(endIcon, 16.dp, colors.onSurfaceVariant)
    }
}

@Composable
internal fun ErrorText(message: String) {
    val colors = MaterialTheme.colorScheme
    Row(
        Modifier.fillMaxWidth().background(colors.errorContainer, MaterialTheme.shapes.small)
            .semantics { liveRegion = LiveRegionMode.Polite }.padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Glyph(R.drawable.ic_exclamation_circle, 20.dp, colors.onErrorContainer)
        Text(message, style = MaterialTheme.typography.bodyMedium, color = colors.onErrorContainer)
    }
}
