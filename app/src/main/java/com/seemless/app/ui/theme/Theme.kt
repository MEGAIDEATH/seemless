package com.seemless.app.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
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

/** Surfaces of a theme: background, grouped background, cards, raised surfaces. */
private data class Surfaces(val dark: Boolean, val background: Color, val grouped: Color, val card: Color, val raised: Color, val raised2: Color)

private fun surfacesFor(theme: com.seemless.app.data.prefs.AppTheme, systemDark: Boolean, custom: Int): Surfaces = when (theme) {
    com.seemless.app.data.prefs.AppTheme.CLASSIC -> if (systemDark) Surfaces(true, Color.Black, Color.Black, Color(0xFF1C1C1E), Color(0xFF2C2C2E), Color(0xFF3A3A3C))
        else Surfaces(false, Color.White, Color(0xFFF2F2F7), Color.White, Color(0xFFE5E5EA), Color(0xFFD1D1D6))
    com.seemless.app.data.prefs.AppTheme.OLED -> Surfaces(true, Color.Black, Color.Black, Color(0xFF0E0E10), Color(0xFF18181B), Color(0xFF232326))
    com.seemless.app.data.prefs.AppTheme.MIDNIGHT -> Surfaces(true, Color(0xFF0B1020), Color(0xFF0B1020), Color(0xFF151C33), Color(0xFF1E2744), Color(0xFF283355))
    com.seemless.app.data.prefs.AppTheme.DEEP_VIOLET -> Surfaces(true, Color(0xFF120B1E), Color(0xFF120B1E), Color(0xFF1F1533), Color(0xFF2A1E44), Color(0xFF362756))
    com.seemless.app.data.prefs.AppTheme.AURORA -> Surfaces(true, Color(0xFF061A1C), Color(0xFF061A1C), Color(0xFF0E2A2D), Color(0xFF15383B), Color(0xFF1D474A))
    com.seemless.app.data.prefs.AppTheme.WARM_PAPER -> Surfaces(false, Color(0xFFFBF6EC), Color(0xFFF3EBDC), Color(0xFFFFFCF5), Color(0xFFEDE3D0), Color(0xFFE2D5BE))
    com.seemless.app.data.prefs.AppTheme.GRAPHITE -> Surfaces(true, Color(0xFF1A1B1E), Color(0xFF1A1B1E), Color(0xFF26272B), Color(0xFF313237), Color(0xFF3C3D43))
    com.seemless.app.data.prefs.AppTheme.OCEAN -> Surfaces(true, Color(0xFF041627), Color(0xFF041627), Color(0xFF0A2440), Color(0xFF103153), Color(0xFF173E66))
    com.seemless.app.data.prefs.AppTheme.DARK_EMERALD -> Surfaces(true, Color(0xFF07140F), Color(0xFF07140F), Color(0xFF0F241B), Color(0xFF163226), Color(0xFF1E4031))
    com.seemless.app.data.prefs.AppTheme.ROSE_DUSK -> Surfaces(true, Color(0xFF1C0F14), Color(0xFF1C0F14), Color(0xFF2B1820), Color(0xFF39212B), Color(0xFF472A36))
    com.seemless.app.data.prefs.AppTheme.CUSTOM -> {
        val bg = Color(custom).copy(alpha = 1f)
        val dark = bg.luminance() < 0.4f
        val step = if (dark) Color.White else Color.Black
        Surfaces(dark, bg, bg, Contrast.lerp(bg, step, 0.06f), Contrast.lerp(bg, step, 0.11f), Contrast.lerp(bg, step, 0.16f))
    }
}

/** Accent preferred by each fixed theme when the user keeps the default accent. */
fun themeAccent(theme: com.seemless.app.data.prefs.AppTheme): Int? = when (theme) {
    com.seemless.app.data.prefs.AppTheme.MIDNIGHT -> 0xFF6E8BFF; com.seemless.app.data.prefs.AppTheme.DEEP_VIOLET -> 0xFFB388FF
    com.seemless.app.data.prefs.AppTheme.AURORA -> 0xFF3DDBB5; com.seemless.app.data.prefs.AppTheme.WARM_PAPER -> 0xFFC2410C
    com.seemless.app.data.prefs.AppTheme.OCEAN -> 0xFF38BDF8; com.seemless.app.data.prefs.AppTheme.DARK_EMERALD -> 0xFF34D399
    com.seemless.app.data.prefs.AppTheme.ROSE_DUSK -> 0xFFFB7185; com.seemless.app.data.prefs.AppTheme.GRAPHITE -> 0xFFF59E0B
    else -> null
}?.toInt()

@Composable
fun SeemlessTheme(themeMode: ThemeMode, theme: com.seemless.app.data.prefs.AppTheme, customBackground: Int, accentArgb: Int, content: @Composable () -> Unit) {
    val systemDark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.DARK -> true
        ThemeMode.LIGHT -> false
    }
    val sf = surfacesFor(theme, systemDark, customBackground)
    val dark = sf.dark
    // accent changes (artwork-based accents) fade instead of jumping
    val accent by androidx.compose.animation.animateColorAsState(Color(accentArgb), androidx.compose.animation.core.tween(600), label = "accent")
    val background = sf.background
    val grouped = sf.grouped
    val card = sf.card
    val accentText = Contrast.ensure(accent, background, 3.0)
    val onAccent = Contrast.onColor(accent)
    val onBg = if (dark) Color.White else Color.Black
    val colors = SeemlessColors(
        accent = accent, onAccent = onAccent, accentText = accentText, groupedBackground = grouped, card = card,
        separator = if (dark) Color(0x33FFFFFF) else Color(0x1F000000),
        secondaryText = if (dark) Color(0x99EBEBF5) else Color(0x993C3C43),
        tertiaryText = if (dark) Color(0x4DEBEBF5) else Color(0x4D3C3C43),
        isDark = dark,
    )
    val scheme = if (dark) darkColorScheme(
        primary = accentText, onPrimary = Contrast.onColor(accentText), primaryContainer = accent.copy(alpha = 0.25f), onPrimaryContainer = Color.White,
        secondary = accentText, onSecondary = Contrast.onColor(accentText), background = background, onBackground = onBg,
        surface = background, onSurface = onBg, surfaceVariant = sf.raised, onSurfaceVariant = colors.secondaryText,
        surfaceContainer = card, surfaceContainerHigh = sf.raised, surfaceContainerHighest = sf.raised2,
        surfaceContainerLow = Contrast.lerp(background, card, 0.5f), outline = Contrast.lerp(sf.raised2, Color.White, 0.15f), outlineVariant = sf.raised2,
        secondaryContainer = accent.copy(alpha = 0.22f), onSecondaryContainer = Color.White,
    ) else lightColorScheme(
        primary = accentText, onPrimary = Contrast.onColor(accentText), primaryContainer = accent.copy(alpha = 0.15f), onPrimaryContainer = Color.Black,
        secondary = accentText, onSecondary = Contrast.onColor(accentText), background = background, onBackground = onBg,
        surface = background, onSurface = onBg, surfaceVariant = grouped, onSurfaceVariant = colors.secondaryText,
        surfaceContainer = grouped, surfaceContainerHigh = sf.raised, surfaceContainerHighest = sf.raised2,
        surfaceContainerLow = Contrast.lerp(background, grouped, 0.5f), outline = Contrast.lerp(sf.raised2, Color.Black, 0.1f), outlineVariant = sf.raised,
        secondaryContainer = accent.copy(alpha = 0.14f), onSecondaryContainer = Color.Black,
    )
    androidx.compose.runtime.CompositionLocalProvider(LocalSeemlessColors provides colors) {
        MaterialTheme(colorScheme = scheme, typography = SeemlessTypography, content = content)
    }
}
