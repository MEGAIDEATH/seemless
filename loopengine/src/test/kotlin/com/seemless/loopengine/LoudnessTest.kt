package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.PI
import kotlin.math.log10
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

    @Test
    fun targetAndManualCorrectionAreOneFixedGain() {
        val r = LoudnessResult(-20.0, -8.0, -8.0, 48000, 2, 100.0)
        // automatic towards -16: +4 dB; the user adds -1.5 dB
        val d = LoudnessNormalization.decide(r, -16.0, -1.5)
        assertEquals(4.0, d.automaticDb, 1e-9); assertEquals(-1.5, d.manualDb, 1e-9); assertEquals(2.5, d.appliedDb, 1e-9)
        assertEquals(false, d.peakLimited)
        // a manual boost is still limited by the true-peak ceiling (-8 dBTP + 7 dB = -1 dBTP), and says so
        val boosted = LoudnessNormalization.decide(r, -16.0, 6.0)
        assertEquals(7.0, boosted.appliedDb, 1e-9); assertEquals(true, boosted.peakLimited)
        // not measured yet: only the manual correction
        assertEquals(-3.0, LoudnessNormalization.decide(null, -18.0, -3.0).appliedDb, 1e-9)
    }

    /**
     * A quiet verse and a loud chorus in one track: the gain is one number for the whole track, so
     * the chorus stays exactly as much louder than the verse as the artist made it.
     */
    @Test
    fun loudChorusKeepsItsDynamics() {
        val sr = 48000
        fun raw(amp: Double, seconds: Double) = FloatArray((sr * seconds).toInt() * 2) { i -> (amp * sin(2 * PI * 440.0 * (i / 2) / sr)).toFloat() }
        val verse = raw(0.05, 20.0); val chorus = raw(0.5, 10.0)
        val song = verse + chorus
        val r = LoudnessMeter(sr, 2).apply { process(song, song.size / 2) }.result()
        val g = LoudnessNormalization.linear(LoudnessNormalization.gainDb(r))
        val out = FloatArray(song.size) { song[it] * g }
        fun rms(a: FloatArray, from: Int, to: Int): Double { var e = 0.0; for (i in from until to) e += a[i] * a[i]; return kotlin.math.sqrt(e / (to - from)) }
        val vIn = rms(song, 0, verse.size); val cIn = rms(song, verse.size, song.size)
        val vOut = rms(out, 0, verse.size); val cOut = rms(out, verse.size, song.size)
        assertEquals(cIn / vIn, cOut / vOut, 1e-6)
    }

    @Test
    fun albumGainKeepsTheSongsRelativeLevels() {
        fun r(lufs: Double, peak: Double) = LoudnessResult(lufs, peak, peak, 44100, 2, 0.0)
        // a quiet ballad (-24) and a loud single (-12) of equal length: album loudness is the power average
        val album = LoudnessNormalization.album(listOf(r(-24.0, -10.0) to 200.0, r(-12.0, -2.5) to 200.0, r(-80.0, -80.0) to 30.0))!!
        assertEquals(10 * log10((10.0.pow(-2.4) + 10.0.pow(-1.2)) / 2), album.integratedLufs, 1e-9)
        assertEquals(-2.5, album.truePeakDb, 1e-9)
        // the same gain for both songs, limited by the album's highest peak
        val d = LoudnessNormalization.decide(album, -18.0, 0.0)
        assertEquals(-18.0 - album.integratedLufs, d.appliedDb, 1e-9)
        assertNull(LoudnessNormalization.album(listOf(r(-80.0, -80.0) to 10.0)))
    }

    @Test
    fun replayGainTagBecomesAFixedGain() {
        val tagged = LoudnessNormalization.fromReplayGain(-6.5, 0.98)
        assertEquals(-11.5, tagged.integratedLufs, 1e-9)
        assertEquals(-6.5, LoudnessNormalization.decide(tagged, -18.0, 0.0).appliedDb, 1e-9)
        // a positive gain without a peak tag is not applied above 0 dB
        val quiet = LoudnessNormalization.fromReplayGain(4.0, null)
        assertEquals(LoudnessNormalization.PEAK_CEILING_DB - quiet.truePeakDb, LoudnessNormalization.decide(quiet, -18.0, 0.0).appliedDb, 1e-9)
        assertEquals(0.0, LoudnessNormalization.decide(quiet, -18.0, 0.0).appliedDb, 1e-9)
    }
}
