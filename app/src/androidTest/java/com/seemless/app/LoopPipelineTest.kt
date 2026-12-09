package com.seemless.app

import android.os.Process
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.seemless.app.playback.engine.PcmSources
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.loopengine.Crossfade
import com.seemless.loopengine.LoopAnalysisOutcome
import com.seemless.loopengine.LoopAnalyzer
import com.seemless.loopengine.LoopRegion
import com.seemless.loopengine.LoopRenderer
import com.seemless.loopengine.readRegion
import com.seemless.loopengine.rmsDb
import com.seemless.loopengine.toMono
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.max

/**
 * Loop detection and seamless playback through the real Android decoding pipeline (MediaCodec /
 * raw PCM), including lossy formats whose decoders have priming delay.
 */
@RunWith(AndroidJUnit4::class)
class LoopPipelineTest {
    private val ctx = Fixtures.targetContext

    @Test
    fun detectsPhraseLoopsInEncodedAudio() {
        for (name in listOf("song.flac", "song.mp3", "song.m4a", "song.ogg")) {
            val cpu0 = Process.getElapsedCpuTime()
            val t0 = SystemClock.elapsedRealtime()
            val r = LoopAnalyzer().analyze(PcmSources.factory(ctx, Fixtures.uri(name)))
            val wall = SystemClock.elapsedRealtime() - t0
            Fixtures.perf("analysis $name: ${wall} ms wall, ${Process.getElapsedCpuTime() - cpu0} ms process CPU, tempo ${r.tempoBpm}, candidates ${r.candidates.map { "${it.startMs}-${it.endMs}/${"%.2f".format(it.score)}" }}")
            assertEquals("$name outcome", LoopAnalysisOutcome.FOUND, r.outcome)
            val best = r.candidates.first()
            val bar4 = Fixtures.PHRASE_MS / 2 // progression repeats every 4 bars (8 s)
            val k = Math.round(best.durationMs.toDouble() / bar4)
            assertTrue("$name loop ${best.durationMs} ms is not a whole number of 4-bar sections", k >= 1 && abs(best.durationMs - k * bar4) < 80)
            assertTrue("$name loop starts in intro", best.startMs >= Fixtures.INTRO_MS - 500)
            // the longest good loop is the whole body; the outro continues the groove while it fades,
            // so the loop may reach into it, but no further than its first bar
            assertTrue("$name loop is shorter than the body", best.endMs >= Fixtures.BODY_END_MS - bar4 / 2)
            assertTrue("$name loop ends deep in the outro", best.endMs <= Fixtures.BODY_END_MS + 2_000)
        }
    }

    @Test
    fun nonRepeatingAudioHasNoLoop() {
        val r = LoopAnalyzer().analyze(PcmSources.factory(ctx, Fixtures.uri("nonrepeating.flac")))
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, r.outcome)
    }

    /** Renders several loop cycles through the decoders and checks the seams against the music. */
    @Test
    fun seamsAreContinuousThroughRealDecoders() {
        val failures = ArrayList<String>()
        for (name in listOf("song.flac", "song.mp3", "song.m4a", "song.ogg", "song.opus")) {
            val factory = PcmSources.factory(ctx, Fixtures.uri(name))
            val best = LoopAnalyzer().analyze(factory).candidates.first()
            val src = factory.open()
            val sr = src.sampleRate
            val scale = sr.toDouble() / best.sampleRate
            val a = (best.startFrame * scale).toLong()
            val b = (best.endFrame * scale).toLong()
            val xf = best.crossfadeMs * sr / 1000
            val orig = src.readRegion(0, (b + sr).toInt()).toMono(src.channels)
            src.close()
            val r = LoopRenderer(factory)
            r.setLoop(LoopRegion(a, b, xf, best.seamCorrelation), true)
            val total = (b + 2 * (b - a) + sr).toInt()
            val out = FloatArray(total * r.channels)
            assertEquals(total, r.render(out, total))
            r.close()
            assertTrue(r.transitionsCompleted >= 2)
            val mono = out.toMono(2)
            val win = sr / 20
            var worst = 0.0
            val detail = StringBuilder()
            for (cycle in 0 until 2) {
                val seam = (b + cycle * (b - a)).toInt()
                for (w in -3..2) {
                    val o = seam + w * win
                    val srcPos = if (w < 0) b.toInt() + w * win else a.toInt() + w * win
                    val d = abs(rmsDb(mono, o, win) - rmsDb(orig, srcPos, win))
                    detail.append(" c$cycle/w$w=${"%.2f".format(d)}")
                    worst = max(worst, d)
                }
                // Where does the audio after the seam really come from?
                val n = 4096
                val seg = mono.copyOfRange(seam + 2 * win, seam + 2 * win + n)
                var bestLag = 0; var bestRho = -2.0
                for (lag in -3000..3000) {
                    val p0 = a.toInt() + 2 * win + lag
                    if (p0 < 0 || p0 + n > orig.size) continue
                    val rho = Crossfade.correlation(seg, orig, 0, p0, n)
                    if (rho > bestRho) { bestRho = rho; bestLag = lag }
                }
                detail.append(" c$cycle-lag=$bestLag(${"%.3f".format(bestRho)})")
            }
            Fixtures.perf("seam windows $name a=$a b=$b xf=$xf:$detail")
            var maxStepMusic = 0f
            for (i in 1 until orig.size) maxStepMusic = max(maxStepMusic, abs(orig[i] - orig[i - 1]))
            var maxStepSeam = 0f
            val seam0 = b.toInt()
            for (i in seam0 - xf until seam0 + xf) maxStepSeam = max(maxStepSeam, abs(mono[i] - mono[i - 1]))
            Fixtures.perf("seam $name: worst 50ms-window level deviation ${"%.2f".format(worst)} dB, seam step $maxStepSeam vs music $maxStepMusic, rho ${"%.3f".format(best.seamCorrelation)}")
            if (worst >= 2.5) failures += "$name level deviation $worst dB"
            if (maxStepSeam > maxStepMusic * 1.1f) failures += "$name click at seam"
        }
        assertTrue(failures.joinToString(), failures.isEmpty())
    }

    /** End-to-end: the actual engine with AudioTrack output loops past the file end without stopping. */
    @Test
    fun engineLoopsThroughAudioTrackAndNeverEnds() {
        val engine = SeemlessAudioEngine(ctx)
        val ended = CountDownLatch(1)
        val transitions = CountDownLatch(2)
        val errors = ArrayList<Throwable>()
        engine.listener = object : SeemlessAudioEngine.Listener {
            override fun onPlayingChanged(playing: Boolean) {}
            override fun onEnded(token: Long) = ended.countDown()
            override fun onError(token: Long, error: Throwable) { errors += error }
            override fun onLoopTransition(token: Long) = transitions.countDown()
        }
        val factory = PcmSources.factory(ctx, Fixtures.uri("song.flac"))
        // Start near the end of a short loop so transitions happen quickly.
        engine.load(1, factory, 9_000, play = true)
        engine.setLoop(1, { rate -> LoopRegion(rate * 8L, rate * 12L, rate / 25, 0.9) }, true)
        val cpu0 = Process.getElapsedCpuTime()
        val t0 = SystemClock.elapsedRealtime()
        assertTrue("expected two loop transitions within 15 s", transitions.await(15, TimeUnit.SECONDS))
        val pos = engine.positionMs()
        val elapsed = SystemClock.elapsedRealtime() - t0
        val cpu = Process.getElapsedCpuTime() - cpu0
        Fixtures.perf("engine playback: ${elapsed} ms wall, $cpu ms process CPU (${"%.1f".format(100.0 * cpu / elapsed)}% of one core), output ${engine.refreshOutputInfo()}")
        assertTrue("position $pos must stay inside the loop", pos in 7_900..12_100)
        assertTrue(errors.isEmpty())
        engine.setLoop(1, null, false)
        assertTrue("disabling the loop must let the track reach its end", ended.await(Fixtures.SONG_MS / 1000 + 10, TimeUnit.SECONDS))
        engine.release()
    }
}
