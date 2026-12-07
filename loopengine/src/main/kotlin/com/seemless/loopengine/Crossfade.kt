package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Correlation-adaptive constant-power crossfade.
 *
 * Mixing an outgoing signal x (gain g_out) with an incoming signal y (gain g_in) yields an
 * expected power of g_out² + g_in² + 2ρ·g_out·g_in (for equal-power x, y with correlation ρ).
 * We start from the sine/cosine pair and rescale it so that this expression stays exactly 1
 * at every point of the fade:
 *  - ρ = 0 (unrelated material, e.g. noise textures)  → classic equal-power fade, no dip;
 *  - ρ = 1 (identical, phase-aligned material)         → equal-gain fade, no +3 dB bump.
 * Negative correlations are clamped to 0 to avoid large gain boosts.
 */
object Crossfade {

    /** Fills [gIn]/[gOut] with [length] gain values for a fade with seam correlation [rho]. */
    fun gains(length: Int, rho: Double, gIn: FloatArray, gOut: FloatArray) {
        val r = rho.coerceIn(0.0, 1.0)
        for (i in 0 until length) {
            val t = (i + 0.5) / length
            val theta = t * PI / 2
            val p = sin(theta)
            val q = cos(theta)
            val k = 1.0 / sqrt(p * p + q * q + 2 * r * p * q)
            gIn[i] = (p * k).toFloat()
            gOut[i] = (q * k).toFloat()
        }
    }

    /** Expected output power (relative) at fade position t in 0..1 — used by tests. */
    fun expectedPower(t: Double, rho: Double): Double {
        val r = rho.coerceIn(0.0, 1.0)
        val theta = t * PI / 2
        val p = sin(theta); val q = cos(theta)
        val k = 1.0 / sqrt(p * p + q * q + 2 * r * p * q)
        val gi = p * k; val go = q * k
        return gi * gi + go * go + 2 * rho * gi * go
    }

    /** Pearson correlation of two equally long mono buffers. */
    fun correlation(a: FloatArray, b: FloatArray, offA: Int = 0, offB: Int = 0, len: Int = minOf(a.size - offA, b.size - offB)): Double {
        if (len <= 1) return 0.0
        var sa = 0.0; var sb = 0.0
        for (i in 0 until len) { sa += a[offA + i]; sb += b[offB + i] }
        val ma = sa / len; val mb = sb / len
        var num = 0.0; var da = 0.0; var db = 0.0
        for (i in 0 until len) {
            val x = a[offA + i] - ma; val y = b[offB + i] - mb
            num += x * y; da += x * x; db += y * y
        }
        val den = sqrt(da * db)
        val r = if (den < 1e-12) 0.0 else num / den
        return if (r.isNaN()) 0.0 else r
    }

    /** Recommended fade length: short for well-correlated seams, longer to smear textures. */
    fun recommendedMs(rho: Double, loopMs: Long): Int {
        val r = rho.coerceIn(0.0, 1.0)
        val ms = 25 + (1.0 - r) * 175
        return ms.coerceAtMost(loopMs / 4.0).coerceAtLeast(5.0).toInt()
    }
}

fun rmsDb(x: FloatArray, off: Int = 0, len: Int = x.size - off): Double {
    if (len <= 0) return -120.0
    var s = 0.0
    for (i in off until off + len) s += x[i] * x[i]
    return 10 * log10(s / len + 1e-12)
}

/**
 * Compact loudness-envelope fingerprint of the audio around a loop point. Stored with saved
 * loops so that, if a file is modified (re-tagged, re-encoded, replaced), Seemless can check
 * whether the old loop points still land on the same audio instead of applying stale timestamps.
 */
object SeamSignature {
    const val POINTS = 100
    const val SPAN_MS = 2000

    fun compute(source: PcmSource, centerFrame: Long): FloatArray {
        val sr = source.sampleRate
        val span = sr.toLong() * SPAN_MS / 1000
        val start = (centerFrame - span / 2).coerceAtLeast(0)
        val mono = source.readRegion(start, span.toInt()).toMono(source.channels)
        val step = (span / POINTS).toInt().coerceAtLeast(1)
        return FloatArray(POINTS) { i ->
            val off = i * step
            if (off >= mono.size) -120f else rmsDb(mono, off, minOf(step, mono.size - off)).toFloat()
        }
    }

    /** Similarity 0..1 of two signatures (correlation of envelopes and level agreement). */
    fun similarity(a: FloatArray, b: FloatArray): Double {
        if (a.size != b.size || a.isEmpty()) return 0.0
        val corr = Crossfade.correlation(a, b)
        var diff = 0.0
        for (i in a.indices) diff += kotlin.math.abs(a[i] - b[i])
        diff /= a.size
        val level = kotlin.math.exp(-diff / 3.0)
        // flat envelopes (steady textures) give meaningless correlation; rely on level then
        val flat = a.maxOrNull()!! - a.minOrNull()!! < 1.5f && b.maxOrNull()!! - b.minOrNull()!! < 1.5f
        return if (flat) level else 0.5 * corr.coerceAtLeast(0.0) + 0.5 * level
    }

    fun encode(sig: FloatArray): ByteArray {
        val bb = java.nio.ByteBuffer.allocate(sig.size * 4)
        for (v in sig) bb.putFloat(v)
        return bb.array()
    }

    fun decode(bytes: ByteArray): FloatArray {
        val bb = java.nio.ByteBuffer.wrap(bytes)
        return FloatArray(bytes.size / 4) { bb.getFloat() }
    }
}
