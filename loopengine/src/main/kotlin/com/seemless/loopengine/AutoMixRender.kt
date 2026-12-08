package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt


/**
 * Renders one AutoMix transition: the outgoing song A (from the plan's mix-out point, time-stretched
 * onto B's tempo when beat-matching) and the incoming song B (from its mix-in point, at its own speed)
 * for the length of the overlap, with equal-power gain curves and, if planned, the basslines exchanged
 * at the middle (B's lows held back until then, A's removed from then on, each over one beat).
 *
 * [readA] and [readB] read interleaved frames (same sample rate and channel count) positioned at the
 * mix-out and mix-in points. Gains are each song's loudness normalisation.
 */
class MixTransition(
    private val readA: (FloatArray, Int) -> Int,
    private val readB: (FloatArray, Int) -> Int,
    private val channels: Int,
    private val sampleRate: Int,
    val plan: MixPlan,
    private val gainA: Float = 1f,
    private val gainB: Float = 1f,
    /** Beat length of B, for the speed of the bass exchange. */
    beatSec: Double = 0.5,
) {
    val totalFrames: Long = (plan.overlapSec * sampleRate).toLong()
    var done: Long = 0
        private set
    val finished: Boolean get() = done >= totalFrames

    private val stretcher = if (plan.style == MixStyle.BEAT_MATCHED && kotlin.math.abs(plan.stretch - 1) > 1e-4) Wsola(channels, sampleRate, readA) else null
    private val swapAt = totalFrames / 2
    private val swapLen = max(1L, (beatSec * sampleRate).toLong())
    private val lowA = Array(channels) { Biquad.highPass(sampleRate, 140.0) }
    private val lowB = Array(channels) { Biquad.highPass(sampleRate, 140.0) }
    private var bufA = FloatArray(0)
    private var bufB = FloatArray(0)
    /** Frames of B consumed (B's position = mix-in point + this). */
    var bFrames: Long = 0
        private set

    fun render(dst: FloatArray, frames: Int): Int {
        val n = min(frames.toLong(), totalFrames - done).toInt()
        if (n <= 0) return 0
        if (bufA.size < n * channels) { bufA = FloatArray(n * channels); bufB = FloatArray(n * channels) }
        val ga = stretcher?.render(bufA, n, plan.stretch) ?: readA(bufA, n)
        for (i in ga * channels until n * channels) bufA[i] = 0f
        val gb = readB(bufB, n)
        for (i in gb * channels until n * channels) bufB[i] = 0f
        bFrames += gb
        for (f in 0 until n) {
            val t = done + f
            val x = t.toDouble() / totalFrames
            // equal power: A cos, B sin
            val wa = cos(x * PI / 2).toFloat() * gainA
            val wb = sin(x * PI / 2).toFloat() * gainB
            // bass exchange: 1 = lows present
            val lowAKeep = if (!plan.bassSwap) 1f else (1f - ((t - swapAt).toFloat() / swapLen).coerceIn(0f, 1f))
            val lowBKeep = if (!plan.bassSwap) 1f else ((t - swapAt).toFloat() / swapLen).coerceIn(0f, 1f)
            for (c in 0 until channels) {
                val i = f * channels + c
                var a = bufA[i]; var b = bufB[i]
                if (plan.bassSwap) {
                    val ha = lowA[c].process(a); val hb = lowB[c].process(b)
                    a = ha + (a - ha) * lowAKeep
                    b = hb + (b - hb) * lowBKeep
                }
                dst[i] = a * wa + b * wb
            }
        }
        done += n
        return n
    }
}

/** Second-order filter (RBJ cookbook), one channel. */
class Biquad private constructor(private val b0: Double, private val b1: Double, private val b2: Double, private val a1: Double, private val a2: Double) {
    private var x1 = 0.0; private var x2 = 0.0; private var y1 = 0.0; private var y2 = 0.0
    fun process(x: Float): Float {
        val y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x.toDouble(); y2 = y1; y1 = y
        return y.toFloat()
    }

    companion object {
        fun highPass(sr: Int, hz: Double, q: Double = 1 / sqrt(2.0)): Biquad {
            val w = 2 * PI * hz / sr; val alpha = sin(w) / (2 * q); val cs = cos(w)
            val a0 = 1 + alpha
            return Biquad((1 + cs) / 2 / a0, -(1 + cs) / a0, (1 + cs) / 2 / a0, -2 * cs / a0, (1 - alpha) / a0)
        }
    }
}

