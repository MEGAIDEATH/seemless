package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/** A graphic equalizer setting: one gain per band, a preamp, and automatic headroom. */
data class EqProfile(
    val name: String,
    /** dB per band, same order as [GraphicEqualizer.BANDS_HZ]. */
    val gainsDb: List<Double>,
    val preampDb: Double = 0.0,
    /** Lowers the level by the largest boost, so boosting a band cannot push music into clipping. */
    val clippingProtection: Boolean = true,
) {
    init { require(gainsDb.size == GraphicEqualizer.BANDS_HZ.size) { "need ${GraphicEqualizer.BANDS_HZ.size} bands" } }

    val isFlat: Boolean get() = gainsDb.all { it == 0.0 } && preampDb == 0.0

    /** Overall level change applied before the bands (preamp plus automatic headroom). */
    val effectivePreampDb: Double get() = preampDb - if (clippingProtection) max(0.0, gainsDb.maxOrNull() ?: 0.0) else 0.0

    companion object {
        private fun p(name: String, vararg g: Double) = EqProfile(name, g.toList())
        val FLAT = p("Flat", 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        val PRESETS = listOf(
            FLAT,
            p("Bass Boost", 6.0, 5.0, 4.0, 2.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0),
            p("Bass Reducer", -6.0, -5.0, -4.0, -2.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0),
            p("Treble Boost", 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 2.0, 4.0, 5.0, 6.0),
            p("Vocal", -2.0, -2.0, -1.0, 1.0, 3.0, 4.0, 3.0, 1.0, 0.0, -1.0),
            p("Rock", 4.0, 3.0, 2.0, 0.0, -1.0, -1.0, 1.0, 3.0, 4.0, 4.0),
            p("Pop", -1.0, 0.0, 2.0, 3.0, 4.0, 3.0, 1.0, 0.0, -1.0, -1.0),
            p("Classical", 3.0, 2.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 2.0, 3.0),
            p("Jazz", 3.0, 2.0, 1.0, 2.0, -1.0, -1.0, 0.0, 1.0, 2.0, 3.0),
            p("Electronic", 5.0, 4.0, 1.0, 0.0, -2.0, 1.0, 0.0, 1.0, 4.0, 5.0),
            p("Spoken Word", -4.0, -3.0, 0.0, 2.0, 4.0, 4.0, 3.0, 1.0, 0.0, -2.0),
            p("Late Night", 3.0, 2.0, 1.0, 0.0, -1.0, -1.0, -2.0, -2.0, -3.0, -4.0),
        )
    }
}

/**
 * Ten peaking filters (RBJ biquads, Q 1.41) in series on interleaved float audio, with the
 * profile's preamp. Filter state carries across calls, so loop jumps and buffer boundaries are
 * seamless. Gains change smoothly when the profile changes (coefficients are swapped between
 * buffers; the preamp ramps over one buffer). Not applied at all when bypassed or flat.
 */
class GraphicEqualizer(val sampleRate: Int, val channels: Int) {
    companion object {
        val BANDS_HZ = doubleArrayOf(31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0)
        const val Q = 1.41
        const val MAX_DB = 12.0
    }

    private val n = BANDS_HZ.size
    private val b0 = DoubleArray(n); private val b1 = DoubleArray(n); private val b2 = DoubleArray(n)
    private val a1 = DoubleArray(n); private val a2 = DoubleArray(n)
    private val active = BooleanArray(n)
    // per band, per channel: x1 x2 y1 y2
    private val state = Array(n) { DoubleArray(channels * 4) }
    private var pre = 1.0
    private var preTarget = 1.0
    @Volatile var profile: EqProfile? = null
        private set

    fun setProfile(p: EqProfile?) {
        profile = p
        if (p == null) { preTarget = 1.0; active.fill(false); return }
        for (i in 0 until n) {
            val g = p.gainsDb[i].coerceIn(-MAX_DB, MAX_DB)
            val f = BANDS_HZ[i]
            if (g == 0.0 || f >= sampleRate / 2.0 * 0.95) { active[i] = false; continue }
            val a = 10.0.pow(g / 40.0)
            val w0 = 2 * PI * f / sampleRate
            val alpha = sin(w0) / (2 * Q)
            val c = cos(w0)
            val a0 = 1 + alpha / a
            b0[i] = (1 + alpha * a) / a0; b1[i] = -2 * c / a0; b2[i] = (1 - alpha * a) / a0
            a1[i] = -2 * c / a0; a2[i] = (1 - alpha / a) / a0
            if (!active[i]) state[i].fill(0.0)
            active[i] = true
        }
        preTarget = 10.0.pow(p.effectivePreampDb / 20.0)
    }

    /** Processes [frames] frames of [buf] in place. */
    fun process(buf: FloatArray, frames: Int) {
        if (profile == null && pre == 1.0) return
        val ch = channels
        // preamp, ramped across this buffer when it changes
        if (pre != 1.0 || preTarget != 1.0) {
            val step = (preTarget - pre) / max(1, frames)
            var g = pre
            for (f in 0 until frames) {
                g += step
                val gf = g.toFloat()
                for (c in 0 until ch) buf[f * ch + c] *= gf
            }
            pre = preTarget
        }
        for (i in 0 until n) {
            if (!active[i]) continue
            val s = state[i]
            val k0 = b0[i]; val k1 = b1[i]; val k2 = b2[i]; val m1 = a1[i]; val m2 = a2[i]
            for (c in 0 until ch) {
                var x1 = s[c * 4]; var x2 = s[c * 4 + 1]; var y1 = s[c * 4 + 2]; var y2 = s[c * 4 + 3]
                var idx = c
                for (f in 0 until frames) {
                    val x = buf[idx].toDouble()
                    val y = k0 * x + k1 * x1 + k2 * x2 - m1 * y1 - m2 * y2
                    x2 = x1; x1 = x; y2 = y1; y1 = y
                    buf[idx] = y.toFloat()
                    idx += ch
                }
                // flush denormals
                if (kotlin.math.abs(y1) < 1e-25) y1 = 0.0
                if (kotlin.math.abs(y2) < 1e-25) y2 = 0.0
                s[c * 4] = x1; s[c * 4 + 1] = x2; s[c * 4 + 2] = y1; s[c * 4 + 3] = y2
            }
        }
    }

    /** Magnitude response in dB at [hz] for the current profile (for tests and the UI curve). */
    fun responseDb(hz: Double): Double {
        var re = 1.0; var im = 0.0
        val w = 2 * PI * hz / sampleRate
        val c1 = cos(w); val s1 = sin(w); val c2 = cos(2 * w); val s2 = sin(2 * w)
        for (i in 0 until n) {
            if (!active[i]) continue
            val nr = b0[i] + b1[i] * c1 + b2[i] * c2; val ni = -(b1[i] * s1 + b2[i] * s2)
            val dr = 1 + a1[i] * c1 + a2[i] * c2; val di = -(a1[i] * s1 + a2[i] * s2)
            val mag = sqrt((nr * nr + ni * ni) / (dr * dr + di * di))
            re *= mag
        }
        return 20 * kotlin.math.log10(re * preTarget) + 0 * im
    }
}
