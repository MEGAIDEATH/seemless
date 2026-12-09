package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * Level per frequency band for the visualizer: log-spaced bands from 40 Hz to 16 kHz, in 0..1
 * (−60 dBFS to 0 dBFS), falling back slowly so bars don't flicker. Fed from the render thread,
 * read from the UI thread.
 */
class SpectrumAnalyzer(val sampleRate: Int, val bands: Int = 24) {
    private val n = 2048
    private val fft = Fft(n)
    private val window = DoubleArray(n) { 0.5 - 0.5 * cos(2 * PI * it / (n - 1)) }
    private val ring = FloatArray(n)
    private var pos = 0
    private var filled = 0
    private val re = DoubleArray(n)
    private val im = DoubleArray(n)
    private val levels = FloatArray(bands)
    private val wave = FloatArray(n)
    private val edges = IntArray(bands + 1) { i ->
        val f = 40.0 * (16_000.0 / 40.0).pow(i.toDouble() / bands)
        (f * n / sampleRate).toInt().coerceIn(1, n / 2)
    }
    private val lock = Any()

    fun feed(interleaved: FloatArray, frames: Int, channels: Int) {
        var i = 0
        for (f in 0 until frames) {
            var s = 0f
            for (c in 0 until channels) s += interleaved[i++]
            ring[pos] = s / channels
            pos = (pos + 1) % n
        }
        filled = minOf(n, filled + frames)
        if (filled < n) return
        synchronized(lock) { for (k in 0 until n) wave[k] = ring[(pos + k) % n] }
        for (k in 0 until n) { re[k] = ring[(pos + k) % n] * window[k]; im[k] = 0.0 }
        fft.transform(re, im)
        synchronized(lock) {
            for (b in 0 until bands) {
                var peak = 0.0
                for (k in edges[b] until max(edges[b] + 1, edges[b + 1])) peak = max(peak, sqrt(re[k] * re[k] + im[k] * im[k]))
                // a full-scale sine gives about n/4 with a Hann window
                val db = 20 * log10(max(peak / (n / 4.0), 1e-6))
                val v = ((db + 60) / 60).toFloat().coerceIn(0f, 1f)
                levels[b] = if (v >= levels[b]) v else levels[b] * 0.85f + v * 0.15f
            }
        }
    }

    fun levels(): FloatArray = synchronized(lock) { levels.copyOf() }

    /** The most recent ~46 ms of the mono signal as [points] values in −1..1 (each the extreme of its stretch). */
    fun waveform(points: Int = 128): FloatArray = synchronized(lock) {
        val per = n / points
        FloatArray(points) { p ->
            var v = 0f
            for (k in p * per until (p + 1) * per) if (kotlin.math.abs(wave[k]) > kotlin.math.abs(v)) v = wave[k]
            v.coerceIn(-1f, 1f)
        }
    }

    /** Band index that contains [hz]. */
    fun bandOf(hz: Double): Int = edges.indexOfLast { it <= hz * n / sampleRate }.coerceIn(0, bands - 1)
}
