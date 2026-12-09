package com.seemless.core.recap

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * Seemless's achievement medals as drawing commands, so every platform draws the same artwork:
 * one outline per category, its colour, and the tier (position among the category's thresholds).
 */
object MedalArt {
    sealed interface Op
    data class MoveTo(val x: Float, val y: Float) : Op
    data class LineTo(val x: Float, val y: Float) : Op
    data class QuadTo(val cx: Float, val cy: Float, val x: Float, val y: Float) : Op
    data object Close : Op
    data class Circle(val cx: Float, val cy: Float, val r: Float) : Op
    data class RoundRect(val l: Float, val t: Float, val r: Float, val b: Float, val radius: Float) : Op

    /** ARGB colour of a category. */
    fun hue(c: AchievementCategory): Int = when (c) {
        AchievementCategory.TIME -> 0xFFFF9F0A; AchievementCategory.ARTISTS -> 0xFFBF5AF2; AchievementCategory.TRACKS -> 0xFF0A84FF
        AchievementCategory.ALBUMS -> 0xFF30D158; AchievementCategory.GENRES -> 0xFFFF375F; AchievementCategory.DAYS -> 0xFF64D2FF
        AchievementCategory.RECAPS -> 0xFFFFD60A; AchievementCategory.SEAMLESS -> 0xFF8E7CFF
        AchievementCategory.PLAYS -> 0xFF5E5CE6; AchievementCategory.COLLECTION -> 0xFFAC8E68
    }.toInt()

    /** 1-based position of [a] among its category's thresholds, and how many there are. */
    fun tier(a: AchievementState): Pair<Int, Int> {
        val same = Achievements.ALL.filter { it.category == a.def.category && it.measure == a.def.measure }
        return (same.indexOfFirst { it.id == a.def.id } + 1).coerceAtLeast(1) to same.size
    }

    /** Short milestone text for the medal's centre (2.5K, 100…). */
    fun short(n: Int): String = when {
        n >= 1000 && n % 1000 == 0 -> "${n / 1000}K"
        n >= 1000 -> "%.1fK".format(n / 1000.0)
        else -> "$n"
    }

    /** The outline of a category's medal in a [size]×[size] square. */
    fun outline(c: AchievementCategory, size: Float): List<Op> {
        val cx = size / 2; val cy = size / 2; val r = size * 0.46f
        fun polygon(n: Int, inner: Float = 1f, rot: Double = -PI / 2): List<Op> {
            val pts = if (inner < 1f) n * 2 else n
            return (0 until pts).map { i ->
                val rr = if (inner < 1f && i % 2 == 1) r * inner else r
                val a = rot + 2 * PI * i / pts
                val x = cx + (rr * cos(a)).toFloat(); val y = cy + (rr * sin(a)).toFloat()
                if (i == 0) MoveTo(x, y) else LineTo(x, y)
            } + Close
        }
        return when (c) {
            AchievementCategory.TIME -> polygon(12, 0.86f)           // sun
            AchievementCategory.PLAYS -> polygon(6)                   // hexagon
            AchievementCategory.ARTISTS -> polygon(5, 0.62f)          // star
            AchievementCategory.TRACKS -> polygon(8, rot = -PI / 8)   // octagon
            AchievementCategory.GENRES -> polygon(4)                  // diamond
            AchievementCategory.DAYS -> listOf(RoundRect(cx - r * 0.86f, cy - r * 0.86f, cx + r * 0.86f, cy + r * 0.86f, r * 0.3f))
            AchievementCategory.RECAPS -> listOf(                     // shield
                MoveTo(cx, cy - r), LineTo(cx + r * 0.85f, cy - r * 0.6f), LineTo(cx + r * 0.75f, cy + r * 0.25f),
                QuadTo(cx + r * 0.45f, cy + r * 0.8f, cx, cy + r), QuadTo(cx - r * 0.45f, cy + r * 0.8f, cx - r * 0.75f, cy + r * 0.25f),
                LineTo(cx - r * 0.85f, cy - r * 0.6f), Close,
            )
            AchievementCategory.SEAMLESS -> polygon(16, 0.9f)         // rosette
            AchievementCategory.COLLECTION -> polygon(6, rot = 0.0)   // flat hexagon
            AchievementCategory.ALBUMS -> listOf(Circle(cx, cy, r))   // record
        }
    }

    /** Lighter shade of [c] for the medal's gradient. */
    fun lighten(c: Int): Int {
        val r = (c shr 16 and 0xff); val g = (c shr 8 and 0xff); val b = (c and 0xff)
        fun l(v: Int) = v + (255 - v) * 2 / 5
        return (0xFF shl 24) or (l(r) shl 16) or (l(g) shl 8) or l(b)
    }
}
