package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt

class EqualizerTest {
    private val sr = 48000

    private fun rmsDbThrough(eq: GraphicEqualizer, hz: Double): Double {
        val frames = sr
        val buf = FloatArray(frames * 2) { i -> (0.1 * sin(2 * PI * hz * (i / 2) / sr)).toFloat() }
        // process in uneven chunks: state must carry across buffers
        var off = 0
        val chunk = FloatArray(997 * 2)
        while (off < frames) {
            val n = minOf(997, frames - off)
            System.arraycopy(buf, off * 2, chunk, 0, n * 2); eq.process(chunk, n); System.arraycopy(chunk, 0, buf, off * 2, n * 2); off += n
        }
        var e = 0.0; for (i in frames until buf.size) e += buf[i] * buf[i] // second half: settled
        val rms = sqrt(e / (buf.size - frames))
        return 20 * log10(rms / (0.1 / sqrt(2.0)))
    }

    @Test
    fun flatIsTransparentAndBandsHitTheirTargets() {
        val flat = GraphicEqualizer(sr, 2).apply { setProfile(EqProfile.FLAT) }
        assertEquals(0.0, rmsDbThrough(flat, 1000.0), 0.01)
        val p = EqProfile("t", listOf(0.0, 0.0, 0.0, 0.0, 0.0, 6.0, 0.0, 0.0, 0.0, 0.0), clippingProtection = false)
        val eq = GraphicEqualizer(sr, 2).apply { setProfile(p) }
        assertEquals(6.0, rmsDbThrough(eq, 1000.0), 0.6)
        assertTrue("far bands barely move", abs(rmsDbThrough(GraphicEqualizer(sr, 2).apply { setProfile(p) }, 60.0)) < 0.5)
        assertEquals(6.0, eq.responseDb(1000.0), 0.6)
    }

    @Test
    fun clippingProtectionLowersByTheLargestBoost() {
        val p = EqProfile("b", listOf(6.0, 5.0, 4.0, 2.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0))
        assertEquals(-6.0, p.effectivePreampDb, 1e-9)
        val eq = GraphicEqualizer(sr, 2).apply { setProfile(p) }
        // the boosted region ends up near unity, never above the input level
        assertTrue(rmsDbThrough(eq, 40.0) < 0.5)
        assertEquals(-6.0, rmsDbThrough(GraphicEqualizer(sr, 2).apply { setProfile(p) }, 4000.0), 0.6)
        assertEquals(12, EqProfile.PRESETS.size)
    }
}
