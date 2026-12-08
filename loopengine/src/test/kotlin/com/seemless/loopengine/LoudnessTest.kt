package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.PI
import kotlin.math.pow
import kotlin.math.sin

/** BS.1770-4 integrated loudness and true peak, against EBU Tech 3341 signals and ffmpeg's ebur128. */
class LoudnessTest {
    private fun sine(freq: Double, dbfs: Double, sr: Int, seconds: Double, ch: Int = 2): ArrayPcmSource {
        val a = 10.0.pow(dbfs / 20)
        val n = (sr * seconds).toInt()
        val d = FloatArray(n * ch) { i -> (a * sin(2 * PI * freq * (i / ch) / sr)).toFloat() }
        return ArrayPcmSource(d, ch, sr)
    }

    @Test
    fun ebuStereoSineReadsItsLevel() {
        for (sr in listOf(44100, 48000, 96000)) {
            val r = LoudnessMeter.measure(sine(1000.0, -23.0, sr, 20.0))
            assertEquals("1 kHz stereo sine at -23 dBFS @ $sr", -23.0, r.integratedLufs, 0.1)
        }
        assertEquals(-33.0, LoudnessMeter.measure(sine(1000.0, -33.0, 48000, 20.0)).integratedLufs, 0.1)
    }

    @Test
    fun gatingIgnoresSilence() {
        val sr = 48000
        val tone = sine(1000.0, -23.0, sr, 10.0)
        val data = FloatArray(sr * 2 * 30) // 10 s tone + 20 s silence
        tone.read(data, sr * 10)
        assertEquals(-23.0, LoudnessMeter.measure(ArrayPcmSource(data, 2, sr)).integratedLufs, 0.1)
        assertTrue(LoudnessMeter.measure(ArrayPcmSource(FloatArray(sr * 2 * 5), 2, sr)).isSilent)
    }

    @Test
    fun truePeakFindsInterSamplePeaks() {
        // a sine at fs/4 with 45° phase: every sample is at 0.707 of the real peak
        val sr = 48000; val n = sr * 2
        val d = FloatArray(n * 2) { i -> (0.9 * sin(2 * PI * (i / 2) / 4.0 + PI / 4)).toFloat() }
        val r = LoudnessMeter.measure(ArrayPcmSource(d, 2, sr))
        assertEquals(20 * kotlin.math.log10(0.9 * 0.7071), r.samplePeakDb, 0.05)
        assertEquals(20 * kotlin.math.log10(0.9), r.truePeakDb, 0.4)
    }

    @Test
    fun matchesFfmpegEbur128() {
        val dir = File(javaClass.getResource("/alac/s16_stereo_44k.wav")!!.toURI()).parentFile
        val ref = mapOf(
            "s16_mono_22k_gaps" to (-10.0 to -3.1), "s16_stereo_44k" to (-7.0 to -3.1),
            "s16_stereo_48k_silence_noise" to (-0.4 to 4.7), "s24_51_48k" to (-6.7 to -10.5), "s24_stereo_96k" to (-9.8 to -4.4),
        )
        for ((name, v) in ref) {
            val r = RawPcmSource.open(FileChannelInput.open(File(dir, "$name.wav"))).use { LoudnessMeter.measure(it) }
            assertEquals("$name integrated", v.first, r.integratedLufs, 0.3)
            assertEquals("$name true peak", v.second, r.truePeakDb, 0.6)
        }
    }

    @Test
    fun gainRespectsThePeakCeiling() {
        val quiet = LoudnessResult(-30.0, -3.0, -3.0, 48000, 2, 100.0)
        assertEquals(-1.0 - -3.0, LoudnessNormalization.gainDb(quiet), 1e-9) // limited by its peaks, not +12
        val loud = LoudnessResult(-8.0, 0.5, 0.0, 48000, 2, 100.0)
        assertEquals(-10.0, LoudnessNormalization.gainDb(loud), 1e-9)
        val veryQuiet = LoudnessResult(-45.0, -30.0, -30.0, 48000, 2, 100.0)
        assertEquals(12.0, LoudnessNormalization.gainDb(veryQuiet), 1e-9)
        assertEquals(0.0, LoudnessNormalization.gainDb(LoudnessResult(-120.0, -120.0, -120.0, 48000, 2, 1.0)), 0.0)
    }
}
