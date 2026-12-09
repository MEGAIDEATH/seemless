package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.sin

class SpectrumTest {
    @Test
    fun aToneLightsItsOwnBand() {
        val sr = 44100
        val s = SpectrumAnalyzer(sr)
        val frames = 4096
        val buf = FloatArray(frames * 2)
        for (f in 0 until frames) { val v = (0.5 * sin(2 * PI * 1000 * f / sr)).toFloat(); buf[2 * f] = v; buf[2 * f + 1] = v }
        s.feed(buf, frames, 2)
        val l = s.levels()
        val top = l.indices.maxBy { l[it] }
        assertEquals(s.bandOf(1000.0), top)
        assertTrue("about −6 dB shows high: ${l[top]}", l[top] > 0.8f)
        assertTrue("far bands stay low", l[0] < 0.3f && l[l.size - 1] < 0.3f)
    }

    @Test
    fun silenceIsZero() {
        val s = SpectrumAnalyzer(48000)
        s.feed(FloatArray(4096 * 2), 4096, 2)
        assertTrue(s.levels().all { it == 0f })
    }

    @Test
    fun waveformFollowsTheSignal() {
        val sr = 44100
        val s = SpectrumAnalyzer(sr)
        val frames = 4096
        val buf = FloatArray(frames * 2)
        for (f in 0 until frames) { val v = (0.5 * sin(2 * PI * 440 * f / sr)).toFloat(); buf[2 * f] = v; buf[2 * f + 1] = v }
        s.feed(buf, frames, 2)
        val w = s.waveform(64)
        assertEquals(64, w.size)
        assertTrue("peaks near ±0.5: ${w.max()} ${w.min()}", w.max() in 0.45f..0.5f && w.min() in -0.5f..-0.45f)
    }
}
