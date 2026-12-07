package com.seemless.loopengine

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Result of tempo estimation and beat tracking.
 * [periodHops] is the beat period in feature hops; [beats] are beat positions in hops.
 */
data class BeatGrid(
    val bpm: Double,
    val periodHops: Double,
    /** 0..1 — how clearly periodic the onset envelope is. Ambient material scores low. */
    val confidence: Double,
    val beats: IntArray,
) {
    val isReliable: Boolean get() = confidence >= 0.35 && beats.size >= 8

    /** Distance (in hops) from [hop] to the nearest tracked beat. */
    fun distanceToBeat(hop: Double): Double {
        if (beats.isEmpty()) return Double.MAX_VALUE
        var lo = 0
        var hi = beats.size - 1
        while (lo < hi) {
            val mid = (lo + hi) / 2
            if (beats[mid] < hop) lo = mid + 1 else hi = mid
        }
        var best = abs(beats[lo] - hop)
        if (lo > 0) best = min(best, abs(beats[lo - 1] - hop))
        return best
    }

    /** Number of tracked beats spanned by the interval [from, to) (half-period tolerance). */
    fun beatsBetween(from: Double, to: Double): Int {
        val tol = periodHops / 2
        var n = 0
        for (b in beats) if (b >= from - tol && b < to - tol) n++
        // beyond the tracked range fall back to the period
        if (beats.isNotEmpty() && to > beats.last() + tol) n += ((to - maxOf(from, beats.last().toDouble())) / periodHops).toInt()
        return n
    }

    fun nearestBeat(hop: Double): Int {
        if (beats.isEmpty()) return hop.roundToInt()
        var best = beats[0]
        for (b in beats) if (abs(b - hop) < abs(best - hop)) best = b
        return best
    }

    override fun equals(other: Any?) = other is BeatGrid && bpm == other.bpm && beats.contentEquals(other.beats)
    override fun hashCode() = bpm.hashCode() * 31 + beats.contentHashCode()

    companion object {
        val NONE = BeatGrid(0.0, 0.0, 0.0, IntArray(0))
    }
}

/**
 * Tempo estimation by autocorrelation of the onset envelope with a log-normal tempo prior,
 * followed by dynamic-programming beat tracking (Ellis, "Beat Tracking by Dynamic
 * Programming", 2007).
 */
object BeatTracker {

    fun track(features: AudioFeatures, minBpm: Double = 60.0, maxBpm: Double = 190.0): BeatGrid {
        val n = features.frames
        val hopSec = features.hopSeconds
        if (n < 64 || hopSec > 0.06) return BeatGrid.NONE // too short, or too coarse to resolve beats

        // 1) Normalised onset envelope: remove a local mean (~1 s), half-wave rectify, unit std.
        val raw = features.onset
        val win = max(1, (1.0 / hopSec).roundToInt())
        val env = FloatArray(n)
        var acc = 0.0
        val prefix = DoubleArray(n + 1)
        for (i in 0 until n) { acc += raw[i]; prefix[i + 1] = acc }
        for (i in 0 until n) {
            val a = max(0, i - win); val b = min(n, i + win + 1)
            val mean = (prefix[b] - prefix[a]) / (b - a)
            env[i] = max(0.0, raw[i] - mean).toFloat()
        }
        var sd = 0.0
        for (v in env) sd += v * v
        sd = sqrt(sd / n)
        if (sd < 1e-9) return BeatGrid.NONE
        for (i in 0 until n) env[i] = (env[i] / sd).toFloat()

        // 2) Tempo: weighted autocorrelation over plausible beat lags.
        val minLag = max(2, (60.0 / maxBpm / hopSec).toInt())
        val maxLag = min(n / 4, (60.0 / minBpm / hopSec).toInt() + 1)
        if (maxLag <= minLag + 2) return BeatGrid.NONE
        val acf = DoubleArray(maxLag + 2)
        for (lag in minLag..maxLag + 1) {
            var s = 0.0
            for (i in 0 until n - lag) s += env[i] * env[i + lag]
            acf[lag] = s / (n - lag)
        }
        val priorLag = 60.0 / 120.0 / hopSec
        var bestLag = -1
        var bestVal = Double.NEGATIVE_INFINITY
        var sumW = 0.0
        var cnt = 0
        for (lag in minLag..maxLag) {
            val oct = ln(lag / priorLag) / ln(2.0)
            val w = exp(-0.5 * (oct / 0.9) * (oct / 0.9))
            val v = acf[lag] * w
            sumW += v; cnt++
            if (v > bestVal) { bestVal = v; bestLag = lag }
        }
        if (bestLag <= 0 || bestVal <= 0) return BeatGrid.NONE
        // Octave correction: kick patterns on beats 1 and 3 make the half-tempo lag win. If the
        // half lag is itself a strong periodicity, the beat is the faster pulse.
        val half = bestLag / 2
        if (half - 1 >= minLag) {
            var hl = half
            for (l in half - 1..half + 1) if (acf[l] > acf[hl]) hl = l
            // a fractional period splits its energy over two lags, so compare peak + best neighbour
            fun strength(l: Int) = acf[l] + max(acf[l - 1], acf[l + 1])
            if (strength(hl) >= 0.5 * strength(bestLag) && 60.0 / (hl * hopSec) <= maxBpm) {
                bestLag = hl
                bestVal = acf[hl]
            }
        }
        // parabolic interpolation for a fractional period
        val y0 = acf[bestLag - 1]; val y1 = acf[bestLag]; val y2 = acf[bestLag + 1]
        val denom = y0 - 2 * y1 + y2
        val frac = if (abs(denom) > 1e-12) (0.5 * (y0 - y2) / denom).coerceIn(-0.5, 0.5) else 0.0
        val period = bestLag + frac
        val meanW = sumW / cnt
        // Peak prominence relative to a zero-lag-normalised ACF gives a 0..1 periodicity confidence.
        var zero = 0.0
        for (v in env) zero += v * v
        zero /= n
        val prominence = ((bestVal - meanW) / (zero + 1e-9)).coerceIn(0.0, 1.0)
        val confidence = (prominence * 2.5).coerceIn(0.0, 1.0)

        // 3) DP beat tracking.
        val alpha = 400.0
        val score = DoubleArray(n)
        val back = IntArray(n) { -1 }
        val pMin = (period * 0.5).toInt().coerceAtLeast(1)
        val pMax = (period * 2.0).toInt().coerceAtLeast(pMin + 1)
        for (t in 0 until n) {
            var best = 0.0
            var arg = -1
            val from = t - pMax
            val to = t - pMin
            var tau = max(0, from)
            while (tau <= to) {
                val r = ln((t - tau) / period)
                val v = score[tau] - alpha * r * r * 0.01
                if (arg < 0 || v > best) { best = v; arg = tau }
                tau++
            }
            score[t] = env[t] + if (arg >= 0) max(0.0, best) else 0.0
            back[t] = if (arg >= 0 && best > 0) arg else -1
        }
        var end = n - 1
        var endBest = Double.NEGATIVE_INFINITY
        for (t in max(0, n - period.roundToInt() - 1) until n) if (score[t] > endBest) { endBest = score[t]; end = t }
        val beats = ArrayList<Int>()
        var t = end
        while (t >= 0) { beats.add(t); t = back[t] }
        beats.reverse()
        return BeatGrid(60.0 / (period * hopSec), period, confidence, beats.toIntArray())
    }
}
