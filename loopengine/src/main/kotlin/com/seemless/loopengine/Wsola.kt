package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

/**
 * Pitch-preserving time stretching by WSOLA (waveform-similarity overlap-add): 40 ms Hann-windowed
 * frames are taken from the input at the requested speed, each shifted (within ±10 ms) to where it
 * best continues the previous frame, and overlap-added at 50 %. Speeds near 1 (a few percent, as used
 * by AutoMix) leave no audible artefacts on music; the pitch is unchanged.
 *
 * [source] reads interleaved frames like [PcmSource.read]; it returns fewer than asked (or 0) at the end.
 */
class Wsola(private val channels: Int, sampleRate: Int, private val source: (FloatArray, Int) -> Int) {
    private val n = ((sampleRate * 0.04).toInt() / 2) * 2
    private val hs = n / 2
    private val tol = max(1, sampleRate / 100)
    private val window = FloatArray(n) { (0.5 - 0.5 * cos(2 * PI * it / n)).toFloat() }

    // input history: absolute frame index of inBuf frame 0 is [inStart]
    private var inBuf = FloatArray((n * 4 + 2 * tol) * channels)
    private var inStart = 0L
    private var inLen = 0
    private var eof = false

    private var ia = 0.0 // nominal input position of the next frame
    private var prev = -1L // input position of the previous frame
    private val ola = FloatArray(hs * channels)
    private val out = FloatArray(hs * channels)
    private var outPos = hs
    private var finished = false
    private val readTmp = FloatArray(4096 * channels)

    /** Input frames consumed (the stretched position in the source), for position reporting. */
    val inputPosition: Long get() = ia.roundToLong()

    /** Renders [frames] frames at [speed] (1.05 = 5 % faster). Returns fewer only at the end of the input. */
    fun render(dst: FloatArray, frames: Int, speed: Double): Int {
        var produced = 0
        while (produced < frames) {
            if (outPos >= hs) { if (finished || !step(speed)) break }
            val k = min(frames - produced, hs - outPos)
            System.arraycopy(out, outPos * channels, dst, produced * channels, k * channels)
            outPos += k; produced += k
        }
        return produced
    }

    private fun sample(frame: Long, c: Int): Float {
        val i = frame - inStart
        return if (i < 0 || i >= inLen) 0f else inBuf[(i * channels + c).toInt()]
    }

    private fun mono(frame: Long): Float {
        var s = 0f
        for (c in 0 until channels) s += sample(frame, c)
        return s
    }

    private fun ensureInput(until: Long) {
        while (!eof && inStart + inLen < until) {
            if ((inLen + 4096) * channels > inBuf.size) inBuf = inBuf.copyOf(max(inBuf.size * 2, (inLen + 4096) * channels))
            val got = source(readTmp, 4096)
            if (got <= 0) { eof = true; break }
            System.arraycopy(readTmp, 0, inBuf, inLen * channels, got * channels)
            inLen += got
            if (got < 4096) eof = true
        }
    }

    private fun step(speed: Double): Boolean {
        val p = ia.roundToLong()
        ensureInput(p + tol + n + hs + 1)
        val inEnd = inStart + inLen
        if (eof && p >= inEnd) {
            // drain the last half-frame
            if (prev < 0 || ola.all { it == 0f }) { finished = true; return false }
            System.arraycopy(ola, 0, out, 0, ola.size); ola.fill(0f); outPos = 0
            finished = true
            return true
        }
        if (prev < 0) {
            // start as if the previous frame ended exactly here, so the first output equals the input
            for (k in 0 until hs) for (c in 0 until channels) ola[k * channels + c] = window[k + hs] * sample(p + k, c)
            prev = p - hs
        }
        // continue where the previous frame would naturally go on (exactly, when that is the nominal
        // position, as at speed 1): coarse search, then refine
        val target = prev + hs
        fun corr(d: Int, stride: Int): Double {
            var acc = 0.0
            var k = 0
            while (k < hs) { acc += mono(p + d + k) * mono(target + k); k += stride }
            return acc
        }
        var bestD = 0
        if (target != p) {
            var coarse = 0; var coarseC = corr(0, 4)
            var d = -tol
            while (d <= tol) { val c = corr(d, 4); if (c > coarseC) { coarseC = c; coarse = d }; d += 4 }
            bestD = coarse; var bestC = corr(coarse, 1)
            for (d2 in max(-tol, coarse - 3)..min(tol, coarse + 3)) { val c = corr(d2, 1); if (c > bestC) { bestC = c; bestD = d2 } }
        }
        val best = p + bestD
        for (k in 0 until hs) for (c in 0 until channels) {
            out[k * channels + c] = ola[k * channels + c] + window[k] * sample(best + k, c)
            ola[k * channels + c] = window[k + hs] * sample(best + hs + k, c)
        }
        outPos = 0
        prev = best
        ia += hs * speed
        // forget input that can no longer be needed
        val keepFrom = min(prev, ia.toLong()) - tol - 1
        val drop = (keepFrom - inStart).toInt().coerceIn(0, inLen)
        if (drop > 4096) {
            System.arraycopy(inBuf, drop * channels, inBuf, 0, (inLen - drop) * channels)
            inLen -= drop; inStart += drop
        }
        return true
    }
}
