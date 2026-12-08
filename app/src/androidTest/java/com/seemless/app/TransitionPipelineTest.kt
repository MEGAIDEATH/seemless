package com.seemless.app

import android.os.Process
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.seemless.app.playback.engine.PcmSources
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.loopengine.Crossfade
import com.seemless.loopengine.SongRenderer
import com.seemless.loopengine.TransitionAnalysisConfig
import com.seemless.loopengine.TransitionAnalysisResult
import com.seemless.loopengine.TransitionAnalyzer
import com.seemless.loopengine.TransitionOutcome
import com.seemless.loopengine.WavWriter
import com.seemless.loopengine.readRegion
import com.seemless.loopengine.rmsDb
import com.seemless.loopengine.toMono
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Full-song repetition through Android's real decoders: the analysis looks at the END and the
 * BEGINNING of real encoded songs (FLAC, WAV, MP3, AAC, Ogg Vorbis, Opus) with different
 * structures; the rendered audio is checked sample by sample; and the engine is run on AudioTrack.
 */
@RunWith(AndroidJUnit4::class)
class TransitionPipelineTest {
    private val ctx = Fixtures.targetContext

    private enum class Expect { SEAMLESS, SOME_TRANSITION, NOT_SEAMLESS }

    private val files = linkedMapOf(
        "t_pop_fade_out.flac" to Expect.SEAMLESS,
        "t_pop_fade_out.wav" to Expect.SEAMLESS,
        "t_pop_fade_out.mp3" to Expect.SEAMLESS,
        "t_pop_fade_out.m4a" to Expect.SEAMLESS,
        "t_pop_fade_out.ogg" to Expect.SEAMLESS,
        "t_pop_fade_out.opus" to Expect.SEAMLESS,
        "t_ballad_final_chord.mp3" to Expect.SEAMLESS,
        "t_drum_bookends.m4a" to Expect.SEAMLESS,
        "t_silent_edges_hard_stop.opus" to Expect.SEAMLESS,
        "t_fade_in_fade_out.wav" to Expect.SEAMLESS,
        "t_melodic_ending.ogg" to Expect.SOME_TRANSITION,
        "t_tempo_key_clash.flac" to Expect.NOT_SEAMLESS,
        "t_spoken_ending.mp3" to Expect.NOT_SEAMLESS,
    )

    private fun analyse(name: String): TransitionAnalysisResult = synchronized(results) { results.getOrPut(name) {
        val cpu0 = Process.getElapsedCpuTime()
        val t0 = SystemClock.elapsedRealtime()
        val r = TransitionAnalyzer().analyze(PcmSources.factory(ctx, Fixtures.uri(name)))
        Fixtures.perf(
            "transition analysis $name: ${SystemClock.elapsedRealtime() - t0} ms wall, ${Process.getElapsedCpuTime() - cpu0} ms CPU, " +
                "${r.outcome}, tempo ${r.introTempoBpm}/${r.endingTempoBpm}, " +
                r.candidates.joinToString { "end ${it.outStartMs} ms → intro ${it.inStartMs} ms, xf ${it.crossfadeMs} ms, q ${"%.2f".format(it.quality)}, conf ${"%.2f".format(it.confidence)}" },
        )
        r
    } }

    companion object {
        /** Analyses are shared between the tests of one run (JUnit makes a new instance per test). */
        private val results = HashMap<String, TransitionAnalysisResult>()
    }

    @Test
    fun analysisJoinsTheEndingToTheIntroductionOfRealEncodedSongs() {
        val failures = ArrayList<String>()
        val window = TransitionAnalysisConfig().endingWindowSeconds
        val entry = TransitionAnalysisConfig().maxIntroEntrySeconds
        for ((name, expect) in files) {
            val r = analyse(name)
            val info = Fixtures.info(name.substringBeforeLast('.'))
            when (expect) {
                Expect.SEAMLESS -> if (r.outcome != TransitionOutcome.SEAMLESS) failures += "$name: ${r.outcome} (${r.message})"
                Expect.SOME_TRANSITION -> if (r.outcome == TransitionOutcome.NONE) failures += "$name: none (${r.message})"
                Expect.NOT_SEAMLESS -> if (r.outcome == TransitionOutcome.SEAMLESS) failures += "$name: wrongly called seamless"
            }
            val sr = r.sampleRate.toDouble()
            for (c in r.candidates) {
                val out = c.transition.outStartFrame / sr
                val inn = c.transition.inStartFrame / sr
                if (out < max(info.seconds - window, info.seconds / 2) - 0.1) failures += "$name: transition starts at $out s, not in the ending"
                if (inn > info.introStart + entry + 0.1) failures += "$name: re-enters at $inn s, not in the introduction"
                if (info.chorusStarts.any { inn > it - 1 }) failures += "$name: re-enters at a chorus (internal loop)"
                // everything audible is heard on each repetition: from the intro point through the
                // end of the overlap (the ending's own fade tail aside)
                val heard = (min(out + c.crossfadeMs / 1000.0, info.contentEnd) - inn) / (info.contentEnd - info.introStart)
                if (heard < 0.93) failures += "$name: a repetition would play only $heard of the song"
                if (c.skippedEndSeconds + c.skippedIntroSeconds > TransitionAnalysisConfig().maxSkippedAudibleSeconds) failures += "$name: skips too much"
            }
            if (expect != Expect.NOT_SEAMLESS && r.candidates.isNotEmpty()) {
                // leading silence is skipped on repeats, trailing silence never reached
                val c = r.candidates.first()
                if (c.transition.inStartFrame / sr < info.introStart - 0.06) failures += "$name: re-enters inside the leading silence"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** Decoding the same file twice, in big or small reads, must give the same samples. */
    @Test
    fun decoderOutputIsRepeatable() {
        val failures = ArrayList<String>()
        for (name in listOf("t_pop_fade_out.m4a", "t_drum_bookends.m4a", "t_pop_fade_out.mp3", "t_pop_fade_out.ogg", "t_pop_fade_out.opus", "t_pop_fade_out.flac")) {
            val factory = PcmSources.factory(ctx, Fixtures.uri(name))
            val a = factory.open().use { it.readRegion(0, (it.totalFrames).toInt()) }
            val b = factory.open().use { src ->
                val out = FloatArray(a.size)
                val buf = FloatArray(4096 * src.channels)
                var done = 0
                while (done * src.channels < out.size) {
                    val n = src.read(buf, 4096)
                    if (n <= 0) break
                    val m = min(n * src.channels, out.size - done * src.channels)
                    System.arraycopy(buf, 0, out, done * src.channels, m)
                    done += n
                }
                out
            }
            var first = -1
            var last = -1
            var worst = 0f
            for (k in a.indices) { val d = abs(a[k] - b[k]); if (d > 1e-4f) { if (first < 0) first = k; last = k }; worst = max(worst, d) }
            Fixtures.perf("repeatability $name: worst $worst, differences between samples $first and $last of ${a.size}")
            if (worst > 1e-4f && name.startsWith("t_pop_fade_out")) {
                // which decode matches the original? compare both with the WAV master around the difference
                val wav = PcmSources.factory(ctx, Fixtures.uri("t_pop_fade_out.wav")).open().use { it.readRegion(0, 44100 * 2) }.toMono(2)
                val ma = a.toMono(2); val mb = b.toMono(2)
                val from = (first / 2 - 2048).coerceAtLeast(0); val n = 8192
                fun fit(x: FloatArray): String {
                    var bestLag = 0; var bestRho = -2.0
                    for (lag in -3000..3000) {
                        if (from + lag < 0 || from + lag + n > x.size) continue
                        val r = Crossfade.correlation(wav, x, from, from + lag, n)
                        if (r > bestRho) { bestRho = r; bestLag = lag }
                    }
                    return "lag $bestLag rho ${"%.4f".format(bestRho)}"
                }
                Fixtures.perf("repeatability $name vs WAV master at frame $from: two-seek decode ${fit(ma)}, one-seek decode ${fit(mb)}")
            }
            if (worst > 1e-4f) failures += "$name: two decodes differ by $worst from sample $first"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun tooShortSongHasNoTransition() {
        val r = TransitionAnalyzer().analyze(PcmSources.factory(ctx, Fixtures.uri("short.flac")))
        assertEquals(TransitionOutcome.NONE, r.outcome)
    }

    /**
     * Renders each song's best transition through the real decoders and checks the decoded
     * output: the first pass is the song itself from its first sample, the join has no silence,
     * click or loudness hole/spike, and afterwards the song carries on through its body. Writes
     * each join (6 s before to 6 s after) as a WAV file for listening.
     */
    @Test
    fun joinsThroughRealDecodersAreContinuousAndTheSongPlaysOn() {
        val failures = ArrayList<String>()
        val clips = File(ctx.getExternalFilesDir(null), "transitions").apply { mkdirs() }
        val summary = StringBuilder()
        for (name in files.keys) {
            val r = analyse(name)
            val c = r.candidates.firstOrNull() ?: continue
            val factory = PcmSources.factory(ctx, Fixtures.uri(name))
            val ref = factory.open().use { src -> src.readRegion(0, src.totalFrames.toInt()) }
            val renderer = SongRenderer(factory)
            val sr = renderer.sampleRate
            val ch = renderer.channels
            val t = c.transition.rescaled(c.sampleRate, sr)
            renderer.setTransition(t, true)
            val frames = (t.outStartFrame + t.crossfadeFrames + 8L * sr).toInt()
            val out = FloatArray(frames * ch)
            var done = 0
            val buf = FloatArray(4096 * ch)
            while (done < frames) {
                val n = renderer.render(buf, min(4096, frames - done))
                if (n <= 0) break
                System.arraycopy(buf, 0, out, done * ch, n * ch)
                done += n
            }
            renderer.close()
            if (done != frames) { failures += "$name: playback stopped at $done of $frames frames"; continue }
            if (renderer.transitionsCompleted != 1) failures += "$name: ${renderer.transitionsCompleted} transitions"
            val lossless = name.endsWith(".flac") || name.endsWith(".wav")
            val o = t.outStartFrame.toInt()
            // 1. first pass: the song from its very first sample, exactly as decoded linearly
            var d0 = 0f
            var firstDiff = -1
            for (k in 0 until o * ch) { val d = abs(out[k] - ref[k]); if (d > 1e-3f && firstDiff < 0) firstDiff = k / ch; d0 = max(d0, d) }
            if (d0 > 1e-3f) {
                val f = firstDiff
                var bestLag = 0; var bestRho = -2.0
                val outM = out.toMono(ch); val refM = ref.toMono(ch)
                val at = min(max(f, 4096), o - 8192)
                for (lag in -4096..4096) {
                    val rho = Crossfade.correlation(outM, refM, at, at + lag, 4096)
                    if (rho > bestRho) { bestRho = rho; bestLag = lag }
                }
                failures += "$name: first pass differs from the song ($d0) from frame $f; best lag there $bestLag (rho ${"%.3f".format(bestRho)})"
            }
            // 2. after the overlap: the song continues from the end of the introduction's overlap
            val after = (t.outStartFrame + t.crossfadeFrames).toInt()
            val inEnd = t.inEndFrame.toInt()
            val n = frames - after
            val outMono = out.toMono(ch)
            val refMono = ref.toMono(ch)
            if (lossless) {
                var d1 = 0f
                for (k in 0 until n * ch) d1 = max(d1, abs(out[after * ch + k] - ref[inEnd * ch + k]))
                if (d1 > 1e-3f) failures += "$name: after the join the song does not continue exactly ($d1)"
            } else {
                val rho = Crossfade.correlation(outMono, refMono, after, inEnd, n)
                if (rho < 0.995) failures += "$name: after the join the song does not continue from the introduction (correlation $rho)"
            }
            // 3. the join itself
            val songLevel = run {
                val blk = sr / 20
                val l = (0 until refMono.size / blk).map { rmsDb(refMono, it * blk, blk) }.filter { it > -90 }.sorted()
                l[(l.size * 0.8).toInt().coerceAtMost(l.size - 1)]
            }
            // no silence that the song itself does not have at these points
            var w = o
            while (w + sr / 4 <= min(outMono.size, after)) {
                val k = w - o
                val outRaw = if (w + sr / 4 <= refMono.size) rmsDb(refMono, w, sr / 4) else -120.0
                val inRaw = rmsDb(refMono, t.inStartFrame.toInt() + k, sr / 4)
                if (rmsDb(outMono, w, sr / 4) < songLevel - 36 && max(outRaw, inRaw) > songLevel - 30) { failures += "$name: silence at ${w / sr.toDouble()} s"; break }
                w += sr / 8
            }
            fun maxStep(x: FloatArray, from: Int, to: Int): Float {
                var m = 0f
                for (k in max(1, from) until min(x.size, to)) m = max(m, abs(x[k] - x[k - 1]))
                return m
            }
            val stepSrc = max(maxStep(refMono, o - sr, min(refMono.size, after + sr)), maxStep(refMono, t.inStartFrame.toInt(), inEnd + sr))
            val stepJoin = maxStep(outMono, o - 10, after + 10)
            if (stepJoin > stepSrc * 1.25f + 1e-3f) failures += "$name: click in the join ($stepJoin vs $stepSrc)"
            val win4 = sr * 2 / 5
            val before = rmsDb(outMono, max(0, o - sr), min(o, sr))
            val afterLevel = rmsDb(outMono, after, min(sr, outMono.size - after))
            var x = o
            var worstDip = 0.0
            var worstSpike = 0.0
            while (x + win4 <= after) {
                val l = rmsDb(outMono, x, win4)
                val k = x - o
                val outRaw = if (x + win4 <= refMono.size) rmsDb(refMono, x, win4) else -120.0
                val inRaw = rmsDb(refMono, t.inStartFrame.toInt() + k, win4)
                val louder = max(outRaw, inRaw)
                worstDip = max(worstDip, min(min(before, afterLevel), louder) - l)
                worstSpike = max(worstSpike, l - max(max(before, afterLevel), louder))
                x += sr / 10
            }
            if (worstDip > 9) failures += "$name: loudness dip $worstDip dB in the join"
            if (worstSpike > 4.5) failures += "$name: loudness spike $worstSpike dB in the join"
            Fixtures.perf("join $name: end ${t.outStartFrame * 1000 / sr} ms → intro ${t.inStartFrame * 1000 / sr} ms, xf ${t.crossfadeFrames * 1000L / sr} ms ${t.shape}; dip ${"%.1f".format(worstDip)} dB, spike ${"%.1f".format(worstSpike)} dB, step $stepJoin vs $stepSrc")
            // a clip to listen to: 6 s of the ending, the join, 6 s of the introduction
            val from = max(0, o - 6 * sr)
            val to = min(frames, after + 6 * sr)
            WavWriter.write16(File(clips, name.replace('.', '_') + ".wav"), out.copyOfRange(from * ch, to * ch), ch, sr)
            summary.append("${name.replace('.', '_')}.wav: the ending from ${"%.2f".format(t.outStartFrame / sr.toDouble())} s joins the introduction at ")
                .append("${"%.2f".format(t.inStartFrame / sr.toDouble())} s over ${"%.2f".format(t.crossfadeFrames / sr.toDouble())} s (${t.shape}); ")
                .append("the clip starts 6 s before the join. Quality ${"%.2f".format(c.quality)}, ${r.outcome}. ${c.explanation}\n")
        }
        File(clips, "README.txt").writeText(summary.toString())
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** The actual engine on AudioTrack: starts at the beginning, plays on, and joins the end to the start. */
    @Test
    fun engineStartsAtTheBeginningAndCarriesOnIntoTheIntroduction() {
        val name = "t_pop_fade_out.flac"
        val c = analyse(name).candidates.first()
        val engine = SeemlessAudioEngine(ctx)
        val transitions = CountDownLatch(1)
        val ended = CountDownLatch(1)
        val errors = ArrayList<Throwable>()
        engine.listener = object : SeemlessAudioEngine.Listener {
            override fun onPlayingChanged(playing: Boolean) {}
            override fun onEnded(token: Long) = ended.countDown()
            override fun onError(token: Long, error: Throwable) { errors += error }
            override fun onLoopTransition(token: Long) = transitions.countDown()
        }
        val factory = PcmSources.factory(ctx, Fixtures.uri(name))
        engine.load(1, factory, 0, play = true)
        engine.setTransition(1, { rate -> c.transition.rescaled(c.sampleRate, rate) }, repeat = true)
        SystemClock.sleep(1500)
        val early = engine.positionMs()
        assertTrue("the song starts at its beginning ($early ms)", early in 200..2500)
        // skip ahead to just before the transition to keep the test short
        val outMs = c.outStartMs
        engine.seekTo(1, outMs - 3000)
        val cpu0 = Process.getElapsedCpuTime()
        val t0 = SystemClock.elapsedRealtime()
        assertTrue("the ending must flow into the introduction", transitions.await(3000 + c.crossfadeMs + 8000, TimeUnit.MILLISECONDS))
        SystemClock.sleep(1500)
        val pos = engine.positionMs()
        assertTrue("now in the introduction ($pos ms)", pos in c.inStartMs..(c.inStartMs + c.crossfadeMs + 6000))
        SystemClock.sleep(1000)
        assertTrue("and playing on", engine.positionMs() > pos)
        val elapsed = SystemClock.elapsedRealtime() - t0
        val cpu = Process.getElapsedCpuTime() - cpu0
        Fixtures.perf("engine playback: ${elapsed} ms wall, $cpu ms process CPU (${"%.1f".format(100.0 * cpu / elapsed)}% of one core), output ${engine.refreshOutputInfo()}")
        assertTrue(errors.isEmpty())
        assertEquals(1L, ended.count)
        // repeat off: the song plays to its real end and stops
        engine.setTransition(1, null, repeat = false, seekToMs = Fixtures.info("t_pop_fade_out").seconds.toLong() * 1000 - 3000)
        assertTrue("without repeat the song reaches its end", ended.await(10, TimeUnit.SECONDS))
        engine.release()
    }
}
