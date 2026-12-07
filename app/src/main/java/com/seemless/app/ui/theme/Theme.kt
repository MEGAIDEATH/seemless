package com.seemless.app.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.seemless.app.data.prefs.ThemeMode
import kotlin.math.max
import kotlin.math.min

/** Preset accents offered in Settings (in addition to a custom colour). */
val AccentPresets = listOf(
    0xFFFA2D48.toInt(), // Seemless rose
    0xFFFF6B35.toInt(), // amber
    0xFFFFB800.toInt(), // gold
    0xFF30D158.toInt(), // green
    0xFF00C7BE.toInt(), // teal
    0xFF0A84FF.toInt(), // blue
    0xFF5E5CE6.toInt(), // indigo
    0xFFBF5AF2.toInt(), // violet
    0xFFFF375F.toInt(), // pink
    0xFF8E8E93.toInt(), // graphite
)

object Contrast {
    /** WCAG relative-luminance contrast ratio. */
    fun ratio(a: Color, b: Color): Double {
        val la = a.luminance().toDouble() + 0.05
        val lb = b.luminance().toDouble() + 0.05
        return max(la, lb) / min(la, lb)
    }

    /** Text/icon colour readable on [background]. */
    fun onColor(background: Color): Color =
        if (ratio(Color.White, background) >= 3.0 || ratio(Color.White, background) >= ratio(Color.Black, background)) Color.White else Color.Black

    /** Moves [c] towards white or black until it reaches [target] contrast against [bg]. */
    fun ensure(c: Color, bg: Color, target: Double = 3.0): Color {
        if (ratio(c, bg) >= target) return c
        val towards = if (bg.luminance() < 0.5f) Color.White else Color.Black
        var t = 0f
        var out = c
        while (t < 1f && ratio(out, bg) < target) {
            t += 0.05f
            out = lerp(c, towards, t)
        }
        return out
    }

    fun lerp(a: Color, b: Color, t: Float) = Color(
        red = a.red + (b.red - a.red) * t, green = a.green + (b.green - a.green) * t,
        blue = a.blue + (b.blue - a.blue) * t, alpha = a.alpha + (b.alpha - a.alpha) * t,
    )
}

@Immutable
data class SeemlessColors(
    val accent: Color,
    val onAccent: Color,
    /** Accent adjusted to be readable as text on the background. */
    val accentText: Color,
    val groupedBackground: Color,
    val card: Color,
    val separator: Color,
    val secondaryText: Color,
    val tertiaryText: Color,
    val isDark: Boolean,
)

val LocalSeemlessColors = staticCompositionLocalOf {
    SeemlessColors(Color(0xFFFA2D48), Color.White, Color(0xFFFA2D48), Color(0xFFF2F2F7), Color.White, Color(0x1F000000), Color(0x993C3C43), Color(0x4D3C3C43), false)
}

private val Sans = FontFamily.SansSerif

val SeemlessTypography = Typography(
    displaySmall = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Bold, fontSize = 34.sp, lineHeight = 41.sp, letterSpacing = 0.25.sp),
    headlineMedium = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Bold, fontSize = 28.sp, lineHeight = 34.sp),
    headlineSmall = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Bold, fontSize = 22.sp, lineHeight = 28.sp),
    titleLarge = TextStyle(fontFamily = Sans, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, lineHeight = 25.sp),
    titleMedium = TextStyle(fontFamily = Sans, fontWeight = FontWeight.SemiBold, fontSize = 17.sp, lineHeight = 22.sp),
    titleSmall = TextStyle(fontFamily = Sans, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 20.sp),
    bodyLarge = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Normal, fontSize = 17.sp, lineHeight = 22.sp),
    bodyMedium = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Normal, fontSize = 15.sp, lineHeight = 20.sp),
    bodySmall = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Normal, fontSize = 13.sp, lineHeight = 18.sp),
    labelLarge = TextStyle(fontFamily = Sans, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 20.sp),
    labelMedium = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Medium, fontSize = 12.sp, lineHeight = 16.sp),
    labelSmall = TextStyle(fontFamily = Sans, fontWeight = FontWeight.Medium, fontSize = 11.sp, lineHeight = 13.sp, letterSpacing = 0.06.sp),
)

@Composable
fun SeemlessTheme(themeMode: ThemeMode, accentArgb: Int, content: @Composable () -> Unit) {
    val dark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.DARK -> true
        ThemeMode.LIGHT -> false
    }
    val accent = Color(accentArgb)
    val background = if (dark) Color.Black else Color.White
    val grouped = if (dark) Color.Black else Color(0xFFF2F2F7)
    val card = if (dark) Color(0xFF1C1C1E) else Color.White
    val accentText = Contrast.ensure(accent, background, 3.0)
    val onAccent = Contrast.onColor(accent)
    val colors = SeemlessColors(
        accent = accent, onAccent = onAccent, accentText = accentText, groupedBackground = grouped, card = card,
        separator = if (dark) Color(0x33FFFFFF) else Color(0x1F000000),
        secondaryText = if (dark) Color(0x99EBEBF5) else Color(0x993C3C43),
        tertiaryText = if (dark) Color(0x4DEBEBF5) else Color(0x4D3C3C43),
        isDark = dark,
    )
    val scheme = if (dark) darkColorScheme(
        primary = accentText, onPrimary = Contrast.onColor(accentText), primaryContainer = accent.copy(alpha = 0.25f), onPrimaryContainer = Color.White,
        secondary = accentText, onSecondary = Contrast.onColor(accentText), background = background, onBackground = Color.White,
        surface = background, onSurface = Color.White, surfaceVariant = Color(0xFF2C2C2E), onSurfaceVariant = colors.secondaryText,
        surfaceContainer = Color(0xFF1C1C1E), surfaceContainerHigh = Color(0xFF2C2C2E), surfaceContainerHighest = Color(0xFF3A3A3C),
        surfaceContainerLow = Color(0xFF121214), outline = Color(0xFF48484A), outlineVariant = Color(0xFF38383A),
        secondaryContainer = accent.copy(alpha = 0.22f), onSecondaryContainer = Color.White,
    ) else lightColorScheme(
        primary = accentText, onPrimary = Contrast.onColor(accentText), primaryContainer = accent.copy(alpha = 0.15f), onPrimaryContainer = Color.Black,
        secondary = accentText, onSecondary = Contrast.onColor(accentText), background = background, onBackground = Color.Black,
        surface = background, onSurface = Color.Black, surfaceVariant = Color(0xFFF2F2F7), onSurfaceVariant = colors.secondaryText,
        surfaceContainer = Color(0xFFF2F2F7), surfaceContainerHigh = Color(0xFFE5E5EA), surfaceContainerHighest = Color(0xFFD1D1D6),
        surfaceContainerLow = Color(0xFFF8F8FA), outline = Color(0xFFC6C6C8), outlineVariant = Color(0xFFE5E5EA),
        secondaryContainer = accent.copy(alpha = 0.14f), onSecondaryContainer = Color.Black,
    )
    androidx.compose.runtime.CompositionLocalProvider(LocalSeemlessColors provides colors) {
        MaterialTheme(colorScheme = scheme, typography = SeemlessTypography, content = content)
    }
}
