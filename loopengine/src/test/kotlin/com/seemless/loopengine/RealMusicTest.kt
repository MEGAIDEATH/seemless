package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import kotlin.math.log10

/**
 * Real recordings (not synthesised): the librosa example audio, decoded to WAV by CI into
 * $SEEMLESS_REAL_AUDIO (skipped when the variable is not set). Writes a results table to
 * $SEEMLESS_REAL_AUDIO/results.txt.
 *
 * Checks what can be checked without a listener: every recommended loop lies inside the song and is
 * at least the minimum length, the rendered seam has no gap, and loudness (measured in the same
 * decoding pass) matches ffmpeg's ebur128.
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
        val json = StringBuilder("[\n")
        val report = StringBuilder("file | seconds | usable s | outcome | tempo | best loop (s) | coverage | score | confidence | crossfade ms | analysis ms\n")
        for (f in files) {
            val factory = PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) }
            val r = LoopAnalyzer().analyze(factory)
            val best = r.candidates.firstOrNull()
            val sr = r.sampleRate.toDouble()
            report.append(f.name + " | %.1f | %.1f | ".format(r.totalFrames / sr, r.usableFrames / sr) + "${r.outcome} | ${r.tempoBpm?.toInt() ?: "-"} | %s | %s | %s | %s | %s | ${r.analysisMillis}\n".format(
                best?.let { "%.2f-%.2f".format(it.startFrame / sr, it.endFrame / sr) } ?: "-",
                best?.let { "%.0f%%".format(it.coverage * 100) } ?: "-",
                best?.let { "%.2f".format(it.score) } ?: "-",
                best?.let { "%.2f".format(it.confidence) } ?: "-",
                best?.crossfadeMs ?: "-"))
            for (c in r.candidates.drop(1)) report.append("    also %.2f-%.2f, %.0f%%, score %.2f\n".format(c.startFrame / sr, c.endFrame / sr, c.coverage * 100, c.score))
            for (c in r.candidates) {
                assertTrue("${f.name}: loop outside the song", c.startFrame >= 0 && c.endFrame <= r.totalFrames)
                assertTrue("${f.name}: loop shorter than $MIN_LOOP_SECONDS s", c.endFrame - c.startFrame >= (MIN_LOOP_SECONDS * r.sampleRate).toLong())
            }
            if (r.outcome == LoopAnalysisOutcome.FOUND) assertNoGap(f, factory, best!!)
            if (json.length > 2) json.append(",\n")
            json.append("  {\"file\": \"${f.name}\", \"seconds\": %.3f, \"usable\": %.3f, \"outcome\": \"${r.outcome}\", \"ms\": ${r.analysisMillis}, \"loops\": [".format(r.totalFrames / sr, r.usableFrames / sr))
            json.append(r.candidates.joinToString(", ") { "{\"start\": %.4f, \"end\": %.4f, \"coverage\": %.4f, \"score\": %.4f}".format(it.startFrame / sr, it.endFrame / sr, it.coverage, it.score) })
            json.append("]}")
            val lufs = r.loudness!!.integratedLufs
            FFMPEG_LUFS.entries.firstOrNull { f.name.startsWith(it.key) }?.let { assertEquals("${f.name} LUFS", it.value, lufs, 0.5) }
            report.append("    loudness %.1f LUFS, true peak %.1f dBTP, normalisation gain %+.1f dB\n".format(lufs, r.loudness!!.truePeakDb, LoudnessNormalization.gainDb(r.loudness!!)))
        }
        File(dir, "results.txt").writeText(report.toString())
        File(dir, "seemless-loops.json").writeText(json.append("\n]\n").toString())
        println(report)
    }

    /** Renders 1 s before the loop end through 1 s after the jump: one jump, no silence. */
    private fun assertNoGap(f: File, factory: PcmSourceFactory, c: LoopCandidate) {
        val r = LoopRenderer(factory)
        val sr = r.sampleRate; val ch = r.channels
        r.setLoop(LoopRegion(c.startFrame, c.endFrame, c.crossfadeMs * sr / 1000, c.seamCorrelation), true)
        val from = (c.endFrame - sr).coerceAtLeast(c.startFrame)
        r.seekTo(from)
        val frames = (c.endFrame - from + sr).toInt()
        val out = FloatArray(frames * ch)
        val buf = FloatArray(4096 * ch)
        var got = 0
        while (got < frames) {
            val n = r.render(buf, minOf(4096, frames - got)); if (n <= 0) break
            System.arraycopy(buf, 0, out, got * ch, n * ch); got += n
        }
        assertTrue("${f.name}: the loop did not jump", r.drainJumps().any { it.sourceFrame in c.startFrame - sr..c.startFrame + sr })
        val win = sr / 4
        var w = 0
        while (w + win <= got) {
            var e = 0.0
            for (i in w * ch until (w + win) * ch) e += out[i] * out[i]
            val db = 10 * log10(e / (win * ch) + 1e-12)
            assertTrue("${f.name}: silence at the seam ($db dB)", db > -60)
            w += win
        }
        r.close()
    }
}
