package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.max

/**
 * Smart Loop (algorithm version 2) on songs with a known structure. Every check that applies to all
 * songs: each recommendation covers at least 70 % of the usable song, lies inside it, and there are at
 * most three distinct recommendations.
 */
class SmartLoopTest {
    private val sr = SongBuilder.SR

    private fun factoryOf(b: SongBuilder.Built): PcmSourceFactory {
        val f = File.createTempFile("smartloop", ".wav")
        f.deleteOnExit()
        WavWriter.write16(f, b.samples, b.channels, sr)
        return PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) }
    }

    private fun analyze(name: String, b: SongBuilder.Built, config: LoopAnalysisConfig = LoopAnalysisConfig()): LoopAnalysisResult {
        val t0 = System.nanoTime()
        val r = LoopAnalyzer(config).analyze(factoryOf(b))
        val ms = (System.nanoTime() - t0) / 1_000_000
        println(name + " (%.1f s, usable %.1f s): ".format(b.seconds, r.usableFrames.toDouble() / sr) + "${r.outcome} in $ms ms, tempo ${r.tempoBpm?.toInt()}")
        for (c in r.candidates) println("   %.2f → %.2f  cover %.0f%%  score %.2f  conf %.2f  xf %d  %s".format(
            c.startFrame.toDouble() / sr, c.endFrame.toDouble() / sr, c.coverage * 100, c.score, c.confidence, c.crossfadeMs, c.explanation))
        r.message?.let { println("   $it") }
        checkInvariants(name, r, config.minCoverage)
        return r
    }

    private fun checkInvariants(name: String, r: LoopAnalysisResult, minCoverage: Double = MIN_LOOP_COVERAGE) {
        assertTrue("$name: at most three", r.candidates.size <= 3)
        for (c in r.candidates) {
            assertTrue("$name: coverage ${c.coverage}", c.coverage >= minCoverage)
            assertEquals("$name: coverage matches the points", (c.endFrame - c.startFrame).toDouble() / r.usableFrames, c.coverage, 1e-9)
            assertTrue("$name: inside the song", c.startFrame >= 0 && c.endFrame <= r.totalFrames)
            assertTrue("$name: score range", c.score in 0.0..1.0 && c.confidence in 0.0..1.0)
            assertTrue("$name: explanation", c.explanation.isNotBlank())
        }
        for (i in r.candidates.indices) for (j in i + 1 until r.candidates.size) {
            val a = r.candidates[i]; val b = r.candidates[j]
            assertFalse("$name: duplicate candidates", abs(a.startFrame - b.startFrame) <= sr && abs(a.endFrame - b.endFrame) <= sr)
        }
        if (r.outcome == LoopAnalysisOutcome.NO_SUITABLE_LOOP) {
            assertTrue(r.candidates.isEmpty())
            assertEquals("No suitable long loop found.".takeIf { r.usableFrames >= 4L * sr } ?: r.message, r.message)
        }
    }

    @Test
    fun loopFormFindsTheWholeBody() {
        val song = SongBuilder.loopForm()
        val r = analyze("loop form", song)
        assertEquals(LoopAnalysisOutcome.FOUND, r.outcome)
        val best = r.candidates.first()
        val body = song.start("A", 1) - song.start("A")
        val len = (best.endFrame - best.startFrame).toDouble() / sr
        assertEquals("loop length is the body", body, len, 0.03)
        // A may be anywhere in the first four bars of the body (they come back identically before the fade)
        val a = best.startFrame.toDouble() / sr
        assertTrue("A $a", a >= song.start("A") - 0.05 && a <= song.start("A") + 4 * 2.0)
        assertTrue(abs(r.tempoBpm!! - 120) < 3)
        assertEquals(r.totalFrames, r.usableFrames)
    }

    @Test
    fun shortRepeatsAreRejectedNotRecommended() {
        val song = SongBuilder.popShortRepeats()
        val r = analyze("pop, short repeats", song)
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, r.outcome)
        assertEquals("No suitable long loop found.", r.message)
        // the same song does contain good shorter loops: they exist, and the 70 % rule is what rejects them
        val short = analyze("pop, 30 % minimum (for comparison only)", song, LoopAnalysisConfig(minCoverage = 0.3))
        assertEquals(LoopAnalysisOutcome.FOUND, short.outcome)
        assertTrue(short.candidates.all { it.coverage < MIN_LOOP_COVERAGE })
    }

    @Test
    fun popWithRepeatedVerseLoopsFromFirstVerseToOutro() {
        val song = SongBuilder.popLongRepeat()
        val r = analyze("pop, long repeat", song)
        assertEquals(LoopAnalysisOutcome.FOUND, r.outcome)
        val best = r.candidates.first()
        val expected = song.start("A", 3) - song.start("A")
        assertEquals(expected, (best.endFrame - best.startFrame).toDouble() / sr, 0.03)
        assertTrue(best.coverage > 0.85)
    }

    @Test
    fun trailingSilenceIsNotCountedButTheSongIs() {
        val plain = SongBuilder.loopForm()
        val song = SongBuilder.loopForm(trailingSilenceSec = 20.0)
        val r = analyze("loop form + 20 s silence", song)
        assertEquals("usable length ends at the last sound", plain.seconds, r.usableFrames.toDouble() / sr, 0.5)
        // 48 s of 84 s would be 57 %: the loop is accepted because silence does not count
        assertEquals(LoopAnalysisOutcome.FOUND, r.outcome)
    }

    @Test
    fun quietPassageInsideTheSongIsNotSilence() {
        val song = SongBuilder.loopForm(quietC = true)
        val r = analyze("loop form, quiet section", song)
        assertEquals(r.totalFrames, r.usableFrames)
        assertEquals(LoopAnalysisOutcome.FOUND, r.outcome)
        val best = r.candidates.first()
        assertEquals(song.start("A", 1) - song.start("A"), (best.endFrame - best.startFrame).toDouble() / sr, 0.03)
    }

    @Test
    fun longFadeOutCountsAsMusic() {
        val song = SongBuilder.longFade()
        val r = analyze("long fade-out", song)
        // the fade is music: only its last moments (below the silence level) may be left out
        assertTrue("usable ${r.usableFrames.toDouble() / sr} of ${song.seconds}", r.usableFrames.toDouble() / sr > song.seconds - 3.0)
    }

    @Test
    fun percussionGrooveLoops() {
        val r = analyze("percussion", SongBuilder.percussion())
        assertEquals(LoopAnalysisOutcome.FOUND, r.outcome)
        assertTrue(r.tempoBpm != null && abs(r.tempoBpm!! - 100) < 3)
        val best = r.candidates.first()
        assertTrue("whole bars", best.beats != null && best.beats!! % 4 == 0)
    }

    @Test
    fun incompatibleHalvesHaveNoLongLoop() {
        val r = analyze("tempo and key change", SongBuilder.incompatibleHalves())
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, r.outcome)
    }

    @Test
    fun nonRepeatingAudioHasNoLoop() {
        val f = File.createTempFile("nonrep", ".wav").also { it.deleteOnExit() }
        WavWriter.write16(f, SynthMusic.nonRepeating(), 1, sr)
        val r = LoopAnalyzer().analyze(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) })
        checkInvariants("non-repeating", r)
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, r.outcome)
    }

    @Test
    fun ambienceLoopsAsLongTexture() {
        val f = File.createTempFile("amb", ".wav").also { it.deleteOnExit() }
        WavWriter.write16(f, SynthMusic.ambience(45.0), 1, sr)
        val r = LoopAnalyzer().analyze(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) })
        checkInvariants("ambience", r)
        println("ambience: ${r.outcome} ${r.candidates.map { "%.1f-%.1f %.2f".format(it.startFrame / 44100.0, it.endFrame / 44100.0, it.score) }}")
        for (c in r.candidates) assertTrue("noise needs a smoothing crossfade", c.crossfadeMs >= 50)
    }

    @Test
    fun tooShortTrackHasNoLoop() {
        val f = File.createTempFile("short", ".wav").also { it.deleteOnExit() }
        WavWriter.write16(f, SynthMusic.sine(3.0, 300.0), 1, sr)
        val r = LoopAnalyzer().analyze(PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) })
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, r.outcome)
    }

    @Test
    fun thoroughSearchAgreesAndKeepsTheRule() {
        val song = SongBuilder.loopForm()
        val r = analyze("loop form, thorough", song, LoopAnalysisConfig(exhaustive = true))
        assertTrue(r.exhaustive)
        assertEquals(LoopAnalysisOutcome.FOUND, r.outcome)
        assertEquals(song.start("A", 1) - song.start("A"), (r.candidates.first().endFrame - r.candidates.first().startFrame).toDouble() / sr, 0.03)
        val pop = analyze("pop short repeats, thorough", SongBuilder.popShortRepeats(), LoopAnalysisConfig(exhaustive = true))
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, pop.outcome)
    }

    /** Intro once, then the loop repeats with no gap and no click; switching it off plays the outro. */
    @Test
    fun playbackIsIntroLoopOutro() {
        val song = SongBuilder.loopForm()
        val factory = factoryOf(song)
        val best = LoopAnalyzer().analyze(factory).candidates.first()
        val r = LoopRenderer(factory)
        val xf = best.crossfadeMs * sr / 1000
        r.setLoop(LoopRegion(best.startFrame, best.endFrame, xf, best.seamCorrelation), true)
        val loopLen = (best.endFrame - best.startFrame).toInt()
        val total = (best.endFrame + 2 * loopLen - sr).toInt()
        val out = FloatArray(total * 2)
        assertEquals(total, r.render(out, total))
        assertEquals(2, r.transitionsCompleted)
        val mono = out.toMono(2)
        val orig = song.samples.toMono(2)
        // intro and first pass: the file itself up to the crossfade
        for (i in 0 until (best.endFrame - xf).toInt() step 97) assertEquals(orig[i], mono[i], 1e-4f) // 16-bit WAV
        // after each jump the music continues from A (loudness in 50 ms windows)
        val win = sr / 20
        for (cycle in 0 until 2) {
            val seam = (best.endFrame + cycle * loopLen).toInt()
            for (w in -4..3) {
                val o = seam + w * win
                val src = if (w < 0) best.endFrame.toInt() + w * win else best.startFrame.toInt() + w * win
                assertEquals("cycle $cycle window $w", rmsDb(orig, src, win), rmsDb(mono, o, win), 1.5)
            }
            var stepMusic = 0f
            for (i in best.startFrame.toInt() - sr / 2 until best.startFrame.toInt() + sr / 2) stepMusic = max(stepMusic, abs(orig[i] - orig[i - 1]))
            for (i in best.endFrame.toInt() - sr / 2 until best.endFrame.toInt() + sr / 2) stepMusic = max(stepMusic, abs(orig[i] - orig[i - 1]))
            var stepSeam = 0f
            for (i in seam - xf - 64 until seam + xf + 64) stepSeam = max(stepSeam, abs(mono[i] - mono[i - 1]))
            assertTrue("click at seam $cycle: $stepSeam vs music $stepMusic", stepSeam <= stepMusic * 1.1f)
        }
        // switch the loop off: the current pass finishes, then the outro plays to the real end
        r.setLoopEnabled(false)
        val rest = FloatArray((song.seconds * sr).toInt() * 2)
        var n = 0
        while (true) { val k = r.render(rest, rest.size / 2); if (k <= 0) break; n += k }
        assertEquals("outro reaches the end of the file", (song.seconds * sr).toInt().toLong(), r.sourcePosition)
        assertTrue(n > 0)
    }

    @Test
    fun analysisIsDeterministicAndCancellable() {
        val song = SongBuilder.loopForm()
        val factory = factoryOf(song)
        val a = LoopAnalyzer().analyze(factory).candidates.map { it.startFrame to it.endFrame }
        val b = LoopAnalyzer().analyze(factory).candidates.map { it.startFrame to it.endFrame }
        assertEquals(a, b)
        var calls = 0
        try { LoopAnalyzer().analyze(factory, cancel = { ++calls > 20 }); fail("expected cancellation") } catch (e: AnalysisCancelledException) { }
    }

    @Test
    fun rulesForManualLoops() {
        val usable = 100L * sr
        assertTrue(SmartLoopRules.isLongEnough(5L * sr, 75L * sr, usable))
        assertFalse(SmartLoopRules.isLongEnough(5L * sr, 74L * sr, usable))
        assertEquals(70L * sr, SmartLoopRules.minimumFrames(usable))
    }

    @Test
    fun seamSignatureDetectsReplacedAudio() {
        val song = SongBuilder.loopForm()
        val sigA = SeamSignature.compute(ArrayPcmSource(song.samples, 2, sr), 20L * sr)
        val same = SeamSignature.compute(ArrayPcmSource(song.samples.copyOf(), 2, sr), 20L * sr)
        val other = SeamSignature.compute(ArrayPcmSource(SynthMusic.nonRepeating(40.0).let { m -> FloatArray(m.size * 2) { m[it / 2] } }, 2, sr), 20L * sr)
        assertTrue(SeamSignature.similarity(sigA, same) > 0.95)
        assertTrue(SeamSignature.similarity(sigA, other) < 0.6)
        assertTrue(SeamSignature.decode(SeamSignature.encode(sigA)).contentEquals(sigA))
    }
}
