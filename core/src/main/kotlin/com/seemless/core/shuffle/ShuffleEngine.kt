package com.seemless.core.shuffle

import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

/** What the shuffle engine knows about a track. */
data class ShuffleItem(
    val id: Long,
    val artist: String?,
    val album: String?,
    val skipCount: Int = 0,
    val playCount: Int = 0,
    /** Epoch millis of the last meaningful play, or null. */
    val lastPlayedAt: Long? = null,
)

enum class ShuffleMode {
    /** Uniform Fisher–Yates permutation. */
    STANDARD,
    /** Weighted permutation using skip history, recency and diversity. */
    SMART,
}

data class ShuffleSettings(
    val mode: ShuffleMode = ShuffleMode.SMART,
    /** "Move most skipped tracks toward the end". */
    val skipAware: Boolean = true,
    /** 0..1 — how strongly skips push a track back. */
    val skipBiasStrength: Float = 0.5f,
    /** 0..1 — how hard the engine avoids the same artist/album back to back. */
    val diversityStrength: Float = 0.5f,
    /** Give recently played tracks a lower priority. */
    val deprioritizeRecent: Boolean = true,
    /** Window for "recently played". */
    val recentWindowHours: Int = 24,
)

/**
 * Generates shuffled queues.
 *
 * SMART mode is still a shuffle, not a sort: it draws a *weighted random permutation*
 * (Efraimidis–Spirakis: each item gets key u^(1/w) with u uniform in (0,1); sorting keys gives a
 * permutation where heavier items tend to come earlier). Weights:
 *
 *   w = exp(-skipBias · skipScore) · recencyFactor, floored at [MIN_WEIGHT]
 *
 *   skipScore  = smoothed skip ratio  skips / (skips + plays + 3)  scaled by
 *                confidence          min(1, ln(1 + skips) / ln(6))       (0..1)
 *   skipBias   = 4 · skipBiasStrength (so at full strength a always-skipped track has w ≈ e^-4)
 *   recency    = 0.35 + 0.65 · (age / window) for tracks played within the window, else 1
 *
 * Because every weight is ≥ [MIN_WEIGHT] > 0, no track is ever excluded; frequently skipped tracks
 * only *tend* to appear later. A diversity pass then reorders locally (within a small look-ahead
 * window) to avoid the same artist or album playing consecutively.
 */
class ShuffleEngine(private val random: Random = Random.Default) {

    companion object {
        const val MIN_WEIGHT = 0.02
    }

    /** Transparent per-track weight used by SMART mode (exposed for the settings preview/tests). */
    fun weightOf(item: ShuffleItem, settings: ShuffleSettings, now: Long): Double {
        if (settings.mode == ShuffleMode.STANDARD) return 1.0
        var w = 1.0
        if (settings.skipAware && item.skipCount > 0) {
            w *= exp(-4.0 * settings.skipBiasStrength * skipScore(item))
        }
        if (settings.deprioritizeRecent && item.lastPlayedAt != null) {
            val windowMs = settings.recentWindowHours * 3_600_000.0
            val age = (now - item.lastPlayedAt).toDouble()
            if (age in 0.0..windowMs) w *= 0.35 + 0.65 * (age / windowMs)
        }
        return max(MIN_WEIGHT, w)
    }

    fun skipScore(item: ShuffleItem): Double {
        if (item.skipCount <= 0) return 0.0
        val ratio = item.skipCount.toDouble() / (item.skipCount + item.playCount + 3)
        val confidence = min(1.0, ln(1.0 + item.skipCount) / ln(6.0))
        return (ratio * confidence * 1.6).coerceIn(0.0, 1.0)
    }

    /**
     * Builds a shuffled queue from [items] (duplicates by id are removed). If [first] is given and
     * present, it is placed first and everything else is shuffled after it.
     */
    fun shuffle(items: List<ShuffleItem>, settings: ShuffleSettings, first: Long? = null, now: Long = System.currentTimeMillis()): List<ShuffleItem> {
        val unique = LinkedHashMap<Long, ShuffleItem>()
        for (i in items) unique.putIfAbsent(i.id, i)
        val head = first?.let { unique.remove(it) }
        val rest = unique.values.toMutableList()
        val ordered = when (settings.mode) {
            ShuffleMode.STANDARD -> rest.also { fisherYates(it) }
            ShuffleMode.SMART -> {
                val keyed = rest.map { item ->
                    val w = weightOf(item, settings, now)
                    val u = random.nextDouble().coerceIn(1e-12, 1.0)
                    item to u.pow(1.0 / w)
                }
                keyed.sortedByDescending { it.second }.map { it.first }
            }
        }
        val diversified = if (settings.diversityStrength > 0f) diversify(ordered, settings.diversityStrength, head) else ordered
        return if (head != null) listOf(head) + diversified else diversified
    }

    /**
     * Re-shuffles only the upcoming part of a queue, keeping [current] (and history) in place.
     * Used when shuffle settings change mid-playback.
     */
    fun reshuffleUpcoming(current: ShuffleItem?, upcoming: List<ShuffleItem>, settings: ShuffleSettings, now: Long = System.currentTimeMillis()): List<ShuffleItem> {
        val rest = shuffle(upcoming.filter { it.id != current?.id }, settings, null, now)
        return if (current != null) listOf(current) + rest else rest
    }

    private fun <T> fisherYates(list: MutableList<T>) {
        for (i in list.size - 1 downTo 1) {
            val j = random.nextInt(i + 1)
            val t = list[i]; list[i] = list[j]; list[j] = t
        }
    }

    /**
     * Greedy local reordering: at each step take the first item within a look-ahead window that
     * does not repeat the previous artist (or album). Falls back to the next item when the window
     * offers no alternative, so the permutation stays complete.
     */
    private fun diversify(input: List<ShuffleItem>, strength: Float, head: ShuffleItem?): List<ShuffleItem> {
        val pool = input.toMutableList()
        val out = ArrayList<ShuffleItem>(input.size)
        val window = 1 + (strength * 8).toInt()
        var prev = head
        while (pool.isNotEmpty()) {
            var pick = 0
            if (prev != null) {
                val limit = min(window, pool.size)
                val idx = (0 until limit).firstOrNull { !sameArtist(pool[it], prev!!) && !sameAlbum(pool[it], prev!!) }
                    ?: (0 until limit).firstOrNull { !sameArtist(pool[it], prev!!) }
                pick = idx ?: 0
            }
            val item = pool.removeAt(pick)
            out += item
            prev = item
        }
        return out
    }

    private fun sameArtist(a: ShuffleItem, b: ShuffleItem) =
        !a.artist.isNullOrBlank() && a.artist.equals(b.artist, ignoreCase = true)

    private fun sameAlbum(a: ShuffleItem, b: ShuffleItem) =
        !a.album.isNullOrBlank() && a.album.equals(b.album, ignoreCase = true)
}
