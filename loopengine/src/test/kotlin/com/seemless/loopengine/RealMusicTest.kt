package com.seemless.loopengine

import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import kotlin.math.log10
import kotlin.math.sqrt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue

/**
 * Real recordings (not synthesised): the librosa example audio, decoded to WAV by CI into
 * $SEEMLESS_REAL_AUDIO (skipped when the variable is not set). Writes a results table to
 * $SEEMLESS_REAL_AUDIO/results.txt.
 *
 * Checks what can be checked without a listener: rhythmic music gets a beat grid and a beat-matched
 * join, rubato or very different ends are not called seamless, and the rendered join has no gap.
 */
class RealMusicTest {
    private companion object {
        val FFMPEG_LUFS = mapOf("147793" to -21.1, "442789" to -15.4, "Hungarian" to -18.5, "Karissa" to -14.0, "Kevin_MacLeod_-_P" to -18.6,
            "Kevin_MacLeod_-_Vibe" to -17.2, "admiralbob" to -25.5, "drese-midi" to -13.7, "pibble" to -34.8)
    }

    private val dir = System.getenv("SEEMLESS_REAL_AUDIO")?.let(::File)

    @Test
    fun realRecordings() {
        assumeTrue("SEEMLESS_REAL_AUDIO not set", dir != null && dir.isDirectory)
        val files = dir!!.listFiles { f -> f.name.endsWith(".wav") }!!.sortedBy { it.name }
        assumeTrue(files.isNotEmpty())
        val report = StringBuilder("file | seconds | outcome | tempo intro/ending | best quality | beat-matched | crossfade s | analysis ms\n")
        for (f in files) {
            val r = TransitionAnalyzer().analyze(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) })
            val best = r.candidates.firstOrNull()
            val sr = r.sampleRate.toDouble()
            report.append("${f.name} | %.1f | ${r.outcome} | ${r.introTempoBpm?.toInt()}/${r.endingTempoBpm?.toInt()} | %s | %s | %s | ${r.analysisMillis}\n".format(
                r.totalFrames / sr, best?.quality?.let { "%.2f".format(it) } ?: "-", best?.beatMatched ?: "-",
                best?.let { "%.2f".format(it.transition.crossfadeFrames / sr) } ?: "-"))
            if (r.outcome == TransitionOutcome.SEAMLESS) {
                // every seamless join on music with a steady beat is on that beat
                if (r.introTempoBpm != null || r.endingTempoBpm != null) assertTrue("${f.name}: seamless join not on the beat", best!!.beatMatched)
                assertNoGap(f, best!!.transition)
            }
            if (f.name.contains("Vibe_Ace") || f.name.contains("Drum")) {
                assertTrue("${f.name}: steady beat not found", r.introTempoBpm != null && r.endingTempoBpm != null)
            }
            // loudness from the same pass, against ffmpeg's ebur128 on the same files
            val lufs = r.loudness!!.integratedLufs
            FFMPEG_LUFS.entries.firstOrNull { f.name.startsWith(it.key) }?.let { assertEquals("${f.name} LUFS", it.value, lufs, 0.5) }
            report.append("    loudness %.1f LUFS, true peak %.1f dBTP, normalisation gain %+.1f dB\n".format(lufs, r.loudness!!.truePeakDb, LoudnessNormalization.gainDb(r.loudness!!)))
            if (f.name.contains("Hungarian")) assertNotEquals("rubato orchestra is not seamless", TransitionOutcome.SEAMLESS, r.outcome)
        }
        File(dir, "results.txt").writeText(report.toString())
        println(report)
    }

    private fun assertNoGap(f: File, t: SongTransition) {
        val src = RawPcmSource.open(FileChannelInput.open(f))
        val ch = src.channels; val sr = src.sampleRate
        val r = SongRenderer(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) })
        r.setTransition(t, true)
        val start = (t.outStartFrame - sr).coerceAtLeast(0)
        r.seekTo(start)
        val frames = (t.outStartFrame + t.crossfadeFrames + sr - start).toInt()
        val out = FloatArray(frames * ch)
        var got = 0
        val buf = FloatArray(4096 * ch)
        while (got < frames) {
            val n = r.render(buf, minOf(4096, frames - got)); if (n <= 0) break
            System.arraycopy(buf, 0, out, got * ch, n * ch); got += n
        }
        assertEquals(1, r.transitionsCompleted)
        val win = sr / 4
        var w = (t.outStartFrame - start).toInt()
        while (w + win <= got) {
            var e = 0.0
            for (i in w * ch until (w + win) * ch) e += out[i] * out[i]
            val db = 10 * log10(e / (win * ch) + 1e-12)
            assertTrue("${f.name}: silence in the join at ${(start + w) / sr.toDouble()} s ($db dB)", db > -60)
            w += win
        }
        r.close(); src.close()
        @Suppress("UNUSED_VARIABLE") val unused = sqrt(0.0)
    }
}
