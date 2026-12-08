package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.random.Random

/** Shared, lazily built songs and analyses (synthesis and analysis take about a second each). */
object Catalogue {
    private val songs = HashMap<String, SongBuilder.Song>()
    private val results = HashMap<String, TransitionAnalysisResult>()

    fun song(name: String): SongBuilder.Song = synchronized(songs) {
        songs.getOrPut(name) { SongBuilder.build(SongBuilder.catalogue.first { it.name == name }) }
    }

    fun factory(name: String) = song(name).let { s -> PcmSourceFactory { ArrayPcmSource(s.samples, 2, SongBuilder.SR) } }

    fun result(name: String): TransitionAnalysisResult = synchronized(results) {
        results.getOrPut(name) { TransitionAnalyzer().analyze(factory(name)) }
    }

    val names: List<String> = SongBuilder.catalogue.map { it.name }
}

private const val SR = SongBuilder.SR

/** Renders [frames] of whole-song repetition with [t]. */
private fun render(samples: FloatArray, ch: Int, t: SongTransition, frames: Int, enabled: Boolean = true): Pair<FloatArray, SongRenderer> {
    val r = SongRenderer { ArrayPcmSource(samples, ch, SR) }
    r.setTransition(t, enabled)
    val out = FloatArray(frames * ch)
    val buf = FloatArray(4096 * ch)
    var done = 0
    while (done < frames) {
        val n = r.render(buf, min(4096, frames - done))
        if (n <= 0) break
        System.arraycopy(buf, 0, out, done * ch, n * ch)
        done += n
    }
    return (if (done < frames) out.copyOf(done * ch) else out) to r
}

private fun mono(x: FloatArray, ch: Int) = x.toMono(ch)

/** Largest absolute difference between two interleaved ranges. */
private fun maxDiff(a: FloatArray, aFrame: Int, b: FloatArray, bFrame: Int, frames: Int, ch: Int): Float {
    var m = 0f
    for (k in 0 until frames * ch) m = max(m, abs(a[aFrame * ch + k] - b[bFrame * ch + k]))
    return m
}

class SongRendererTest {

    /** 20 s of non-repeating test music: gliding tones over changing noise, stereo. */
    private val music: FloatArray by lazy {
        val n = 20 * SR
        val out = FloatArray(n * 2)
        val rnd = Random(4)
        var ph = 0.0
        for (i in 0 until n) {
            val t = i.toDouble() / SR
            ph += 2 * PI * (220 + 30 * t) / SR
            val v = (sin(ph) * 0.3 + (rnd.nextDouble() - 0.5) * 0.1).toFloat()
            out[2 * i] = v; out[2 * i + 1] = v * 0.8f
        }
        out
    }

    private val t = SongTransition(outStartFrame = 17L * SR, inStartFrame = SR / 2L, crossfadeFrames = SR, shape = FadeShape.EQUAL_POWER)

    @Test
    fun playsTheWholeSongFromTheStartThenContinuesThroughTheWholeSongAgain() {
        val cycle = (t.outStartFrame - t.inStartFrame).toInt()
        val frames = t.outStartFrame.toInt() + 2 * cycle
        val (out, r) = render(music, 2, t, frames)
        assertEquals("never stops while repeating", frames * 2, out.size)
        // 1. the first pass is the song itself, untouched, from frame 0 to the transition point
        assertEquals(0f, maxDiff(out, 0, music, 0, t.outStartFrame.toInt(), 2), 0f)
        // 2. after the overlap the song continues from the end of the introduction's overlap
        //    through everything up to the next transition point — the whole song again
        val after = (t.outStartFrame + t.crossfadeFrames).toInt()
        val rest = (t.outStartFrame - t.inEndFrame).toInt()
        assertEquals(0f, maxDiff(out, after, music, t.inEndFrame.toInt(), rest, 2), 0f)
        // 3. and again on the next repetition
        assertEquals(0f, maxDiff(out, after + cycle, music, t.inEndFrame.toInt(), rest, 2), 0f)
        assertEquals(2, r.transitionsCompleted)
    }

    @Test
    fun overlapIsTheMixOfEndingAndIntroduction() {
        val (out, _) = render(music, 2, t, t.outStartFrame.toInt() + t.crossfadeFrames + 10)
        val gIn = FloatArray(t.crossfadeFrames); val gOut = FloatArray(t.crossfadeFrames)
        TransitionGains.fill(t.shape, t.crossfadeFrames, t.correlation, SR, gIn, gOut)
        for (k in 0 until t.crossfadeFrames step 97) {
            val o = (t.outStartFrame + k).toInt()
            val i = (t.inStartFrame + k).toInt()
            val expected = music[o * 2] * gOut[k] + music[i * 2] * gIn[k]
            assertEquals(expected, out[o * 2], 1e-5f)
        }
    }

    @Test
    fun positionJumpsFromTheEndingToTheIntroductionMidway() {
        val r = SongRenderer { ArrayPcmSource(music, 2, SR) }
        r.setTransition(t, true)
        val buf = FloatArray(4096 * 2)
        var rendered = 0L
        while (rendered < t.outStartFrame + t.crossfadeFrames + 100) rendered += r.render(buf, 4096)
        val jumps = r.drainJumps()
        assertEquals(1, jumps.size)
        assertEquals(t.outStartFrame + t.crossfadeFrames / 2, jumps[0].outputFrame)
        assertEquals(t.inStartFrame + t.crossfadeFrames / 2, jumps[0].sourceFrame)
    }

    @Test
    fun repeatOffPlaysToTheRealEndAndStops() {
        val (out, r) = render(music, 2, t, 25 * SR, enabled = false)
        assertEquals(20 * SR * 2, out.size)
        assertEquals(0, r.transitionsCompleted)
        assertEquals(0f, maxDiff(out, 0, music, 0, 20 * SR, 2), 0f)
    }

    @Test
    fun switchingRepeatOffDuringTheTransitionFinishesItCleanly() {
        val r = SongRenderer { ArrayPcmSource(music, 2, SR) }
        r.setTransition(t, true)
        val buf = FloatArray(4096 * 2)
        var rendered = 0L
        while (rendered < t.outStartFrame + t.crossfadeFrames / 3) rendered += r.render(buf, 1024)
        assertTrue(r.inTransition)
        r.setRepeatEnabled(false)
        var total = rendered
        while (true) { val n = r.render(buf, 4096); if (n <= 0) break; total += n }
        assertEquals(1, r.transitionsCompleted)
        // it ends at the real end of the song, after playing the rest of it from the introduction
        assertEquals(t.outStartFrame + (20L * SR - t.inStartFrame), total)
    }

    @Test
    fun enablingRepeatAfterTheTransitionPointBlendsImmediately() {
        val r = SongRenderer { ArrayPcmSource(music, 2, SR) }
        r.setTransition(t, false)
        r.seekTo(18L * SR)
        r.setRepeatEnabled(true)
        val buf = FloatArray(4096 * 2)
        var rendered = 0L
        while (rendered < 3L * SR) rendered += r.render(buf, 4096)
        assertEquals(1, r.transitionsCompleted)
        assertTrue("now in the introduction", r.sourcePosition in t.inStartFrame until t.inStartFrame + 4L * SR)
    }

    @Test
    fun transitionJustPastTheLastSampleKeepsTheBeatWithSilence() {
        val shortSong = music.copyOf(10 * SR * 2)
        val late = SongTransition(outStartFrame = 10L * SR + SR / 50, inStartFrame = 0, crossfadeFrames = SR / 10, shape = FadeShape.INTRO_AT_FULL)
        val (out, r) = render(shortSong, 2, late, 11 * SR)
        assertEquals(1, r.transitionsCompleted)
        // 20 ms of silence between the last sample and the introduction, exactly
        for (k in 10 * SR until 10 * SR + SR / 50) assertEquals(0f, out[k * 2], 0f)
        val ramp = SR * 12 / 1000
        val i0 = 10 * SR + SR / 50 + ramp + 10
        assertEquals(shortSong[(ramp + 10) * 2], out[i0 * 2], 1e-6f)
    }

    @Test
    fun withoutATransitionRepeatIsAnOrdinaryRestart() {
        val r = SongRenderer { ArrayPcmSource(music, 2, SR) }
        r.setTransition(null, true)
        val buf = FloatArray(4096 * 2)
        val out = FloatArray(22 * SR * 2)
        var done = 0
        while (done < 22 * SR) { val n = r.render(buf, min(4096, 22 * SR - done)); System.arraycopy(buf, 0, out, done * 2, n * 2); done += n }
        assertEquals(1, r.transitionsCompleted)
        assertEquals(0f, maxDiff(out, 20 * SR, music, 0, 2 * SR, 2), 0f)
    }

    @Test
    fun seekRestartsCounting() {
        val r = SongRenderer { ArrayPcmSource(music, 2, SR) }
        r.setTransition(t, true)
        val buf = FloatArray(4096 * 2)
        var rendered = 0L
        while (rendered < 19L * SR) rendered += r.render(buf, 4096)
        assertEquals(1, r.transitionsCompleted)
        r.seekTo(1000)
        assertEquals(0, r.transitionsCompleted)
        assertEquals(1000L, r.sourcePosition)
    }
}

class TransitionAnalyzerTest {

    private val windowSeconds = TransitionAnalysisConfig().endingWindowSeconds
    private val entrySeconds = TransitionAnalysisConfig().maxIntroEntrySeconds

    @Test
    fun everyTransitionGoesFromTheEndingToTheIntroductionNeverInsideTheSong() {
        for (name in Catalogue.names) {
            val song = Catalogue.song(name)
            val r = Catalogue.result(name)
            val total = song.frames.toLong()
            assertTrue("$name: at most three", r.candidates.size <= 3)
            for (c in r.candidates) {
                val t = c.transition
                // starts in the ending: within the final window and in the second half
                assertTrue("$name: transition starts in the ending (${t.outStartFrame / SR.toDouble()} s)",
                    t.outStartFrame >= max(total - (windowSeconds * SR).toLong(), total / 2))
                // lands in the introduction: at most a few seconds after its first sound
                val introStart = (song.introStartSec * SR).toLong()
                assertTrue("$name: enters the introduction (${t.inStartFrame / SR.toDouble()} s)",
                    t.inStartFrame <= introStart + (entrySeconds * SR).toLong())
                // never a repeated internal section: the entry point is before every chorus
                for (cs in song.chorusStarts) assertTrue("$name: not a chorus loop", t.inStartFrame < (cs * SR).toLong() - SR)
                // a repetition plays (nearly) the whole song
                val heard = (t.outStartFrame - t.inStartFrame).toDouble() / total
                assertTrue("$name: each repetition covers most of the song ($heard)", heard > 0.85)
            }
            val q = r.candidates.map { it.quality }
            assertEquals("$name: best first", q.sortedDescending(), q)
        }
    }

    @Test
    fun songsWithNaturalJoinsAreFoundSeamless() {
        for (name in listOf("pop_fade_out", "ballad_final_chord", "drum_bookends", "silent_edges_hard_stop", "fade_in_fade_out")) {
            val r = Catalogue.result(name)
            assertEquals("$name: ${r.message}", TransitionOutcome.SEAMLESS, r.outcome)
            assertTrue("$name: quality", r.candidates.first().quality >= 0.70)
            assertTrue(r.candidates.first().explanation.isNotBlank())
        }
    }

    @Test
    fun beatMatchedWhereBothEndsShareATempo() {
        for (name in listOf("pop_fade_out", "drum_bookends", "silent_edges_hard_stop", "fade_in_fade_out")) {
            val r = Catalogue.result(name)
            assertTrue("$name beat-matched", r.candidates.first().beatMatched)
            assertNotNull(r.introTempoBpm); assertNotNull(r.endingTempoBpm)
            val bpm = SongBuilder.catalogue.first { it.name == name }.bpm
            assertEquals(bpm, r.endingTempoBpm!!, bpm * 0.02)
        }
    }

    @Test
    fun difficultSongsAreReportedHonestly() {
        for (name in listOf("tempo_key_clash", "spoken_ending")) {
            val r = Catalogue.result(name)
            assertNotEquals("$name must not be called seamless", TransitionOutcome.SEAMLESS, r.outcome)
            assertNotNull(r.message)
            assertTrue("$name: at most two lower-confidence options", r.candidates.size <= 2)
            r.candidates.forEach { assertTrue(it.quality < 0.70) }
        }
        // the clash is explained in musical terms
        assertTrue(Catalogue.result("tempo_key_clash").message!!.contains("No high-quality transition") ||
            Catalogue.result("tempo_key_clash").message!!.contains("No usable transition"))
    }

    @Test
    fun boundariesFindSilenceFadesAndTheEnd() {
        val s = Catalogue.song("silent_edges_hard_stop")
        val b = Catalogue.result("silent_edges_hard_stop").boundaries!!
        assertEquals(s.introStartSec, b.introStartFrame / SR.toDouble(), 0.03)
        assertEquals(s.contentEndSec, b.contentEndFrame / SR.toDouble(), 0.05)
        assertNotNull("fade-out", Catalogue.result("pop_fade_out").boundaries!!.fadeOutStartFrame)
        val fio = Catalogue.result("fade_in_fade_out").boundaries!!
        assertNotNull("fade-in", fio.fadeInEndFrame)
        assertNotNull("fade-out", fio.fadeOutStartFrame)
        assertEquals(null, Catalogue.result("drum_bookends").boundaries!!.fadeOutStartFrame)
    }

    @Test
    fun leadingAndTrailingSilenceAreNotPartOfTheJoin() {
        for (name in listOf("silent_edges_hard_stop", "ballad_final_chord")) {
            val s = Catalogue.song(name)
            for (c in Catalogue.result(name).candidates) {
                assertTrue("$name: no leading silence", c.transition.inStartFrame >= (s.introStartSec * SR).toLong() - SR / 20)
                assertTrue("$name: starts before the trailing silence", c.transition.outStartFrame <= (s.contentEndSec * SR).toLong() + SR / 10)
            }
        }
    }

    /**
     * The join measured on the actual rendered audio: the first pass is the untouched song, the
     * transition has no silence, no click and no loudness hole or spike, and afterwards the song
     * continues sample-identically through its whole length.
     */
    @Test
    fun renderedJoinsAreContinuousAndThenTheWholeSongPlaysAgain() {
        for (name in Catalogue.names) {
            val r = Catalogue.result(name)
            val song = Catalogue.song(name)
            val c = r.candidates.firstOrNull() ?: continue
            val t = c.transition
            val frames = (t.outStartFrame + t.crossfadeFrames + 10L * SR).toInt()
            val (out, rr) = render(song.samples, 2, t, frames)
            assertEquals(1, rr.transitionsCompleted)
            assertEquals("$name: first pass untouched", 0f, maxDiff(out, 0, song.samples, 0, t.outStartFrame.toInt(), 2), 0f)
            val after = (t.outStartFrame + t.crossfadeFrames).toInt()
            assertEquals("$name: continues through the song", 0f,
                maxDiff(out, after, song.samples, t.inEndFrame.toInt(), frames - after, 2), 0f)
            checkContinuity(name, mono(out, 2), mono(song.samples, 2), t, c)
        }
    }

    private fun checkContinuity(name: String, out: FloatArray, src: FloatArray, t: SongTransition, c: TransitionCandidate) {
        val win = SR / 10
        val songLevel = levelPercentile(src, 0.8)
        // the second before the join is the untouched song (checked above), so silence in it is
        // the song's own; the join itself and what follows must carry sound
        val from = t.outStartFrame.toInt().coerceAtLeast(0)
        val to = min(out.size - win, (t.outStartFrame + t.crossfadeFrames + SR).toInt())
        // no audible gap: every 250 ms of the join carries sound
        var w = from
        while (w + SR / 4 <= to) {
            assertTrue("$name: silence at ${w / SR.toDouble()} s", rmsDb(out, w, SR / 4) > songLevel - 36)
            w += SR / 8
        }
        // no click: no sample step larger than the sources' own largest steps nearby
        val stepOut = maxStep(src, (t.outStartFrame - SR).toInt(), min(src.size, (t.outStartFrame + t.crossfadeFrames + SR).toInt()))
        val stepIn = maxStep(src, t.inStartFrame.toInt(), (t.inStartFrame + t.crossfadeFrames + SR).toInt())
        val stepMix = maxStep(out, t.outStartFrame.toInt() - 10, (t.outStartFrame + t.crossfadeFrames + 10).toInt())
        assertTrue("$name: click ($stepMix vs $stepOut/$stepIn)", stepMix <= max(stepOut, stepIn) * 1.25f + 1e-3f)
        // loudness over 400 ms never falls far below both neighbours or jumps far above them
        val before = rmsDb(out, max(0, t.outStartFrame.toInt() - SR), SR)
        val afterStart = (t.outStartFrame + t.crossfadeFrames).toInt()
        val after = rmsDb(out, afterStart, min(SR, out.size - afterStart))
        val win4 = SR * 2 / 5
        var x = t.outStartFrame.toInt()
        while (x + win4 <= afterStart) {
            val l = rmsDb(out, x, win4)
            // what the two sides play at this moment, unmixed
            val k = x - t.outStartFrame.toInt()
            val outRaw = if (x + win4 <= src.size) rmsDb(src, x, win4) else -120.0
            val inRaw = rmsDb(src, t.inStartFrame.toInt() + k, win4)
            val louder = max(outRaw, inRaw)
            assertTrue("$name: dip $l vs $before/$after (sides $outRaw/$inRaw)", l > min(min(before, after), louder) - 9)
            assertTrue("$name: spike $l vs $before/$after (sides $outRaw/$inRaw)", l < max(max(before, after), louder) + 4.5)
            x += SR / 10
        }
        assertTrue(c.scores.rendered > 0.5)
    }

    private fun maxStep(x: FloatArray, from: Int, to: Int): Float {
        var m = 0f
        for (k in max(1, from) until min(x.size, to)) m = max(m, abs(x[k] - x[k - 1]))
        return m
    }

    private fun levelPercentile(x: FloatArray, p: Double): Double {
        val blk = SR / 20
        val l = (0 until x.size / blk).map { rmsDb(x, it * blk, blk) }.filter { it > -90 }.sorted()
        return l[(l.size * p).toInt().coerceAtMost(l.size - 1)]
    }

    @Test
    fun analysisIsDeterministic() {
        val a = TransitionAnalyzer().analyze(Catalogue.factory("drum_bookends"))
        val b = Catalogue.result("drum_bookends")
        assertEquals(a.candidates.map { it.transition }, b.candidates.map { it.transition })
    }

    @Test
    fun tooShortOrSilentTracksHaveNoTransition() {
        val short = FloatArray(5 * SR * 2) { (sin(it * 0.01) * 0.3).toFloat() }
        val r1 = TransitionAnalyzer().analyze({ ArrayPcmSource(short, 2, SR) })
        assertEquals(TransitionOutcome.NONE, r1.outcome)
        val silent = FloatArray(30 * SR)
        val r2 = TransitionAnalyzer().analyze({ ArrayPcmSource(silent, 1, SR) })
        assertEquals(TransitionOutcome.NONE, r2.outcome)
        assertTrue(r2.candidates.isEmpty())
    }

    @Test
    fun analysisCanBeCancelled() {
        var calls = 0
        try {
            TransitionAnalyzer().analyze(Catalogue.factory("pop_fade_out"), { ++calls > 20 })
            fail("expected cancellation")
        } catch (e: AnalysisCancelledException) {
            // expected
        }
    }

    @Test
    fun longSongsAreAnalysedAtBothEndsOnly() {
        // a 25-minute file (the test song repeated): the middle is not decoded at all
        val base = Catalogue.song("pop_fade_out")
        val baseFrames = base.frames.toLong()
        val totalFrames = 25L * 60 * SR
        val reads = LongArray(1)
        val factory = PcmSourceFactory {
            object : PcmSource {
                override val sampleRate = SR
                override val channels = 2
                override val totalFrames = totalFrames
                override var position = 0L
                override fun seekTo(frame: Long) { position = frame }
                override fun read(dst: FloatArray, maxFrames: Int): Int {
                    val n = min(maxFrames.toLong(), totalFrames - position).toInt()
                    for (k in 0 until n) {
                        val f = ((position + k) % baseFrames).toInt()
                        dst[2 * k] = base.samples[2 * f]; dst[2 * k + 1] = base.samples[2 * f + 1]
                    }
                    position += n
                    reads[0] += n
                    return n
                }
                override fun close() {}
            }
        }
        val r = TransitionAnalyzer().analyze(factory)
        assertTrue("decoded ${reads[0] / SR} s of ${totalFrames / SR} s", reads[0] < totalFrames / 5)
        assertTrue(r.candidates.isNotEmpty())
        assertTrue(r.candidates.first().transition.outStartFrame > totalFrames - 60L * SR)
    }
}

class TransitionRulesTest {
    @Test
    fun manualTransitionsCannotBecomeInternalLoops() {
        val total = 200L * SR
        // a section loop in the middle is rejected and clamped back to the song's ends
        val internal = SongTransition(outStartFrame = 90L * SR, inStartFrame = 60L * SR, crossfadeFrames = SR)
        assertNotNull(TransitionRules.problem(internal, total, SR))
        val c = TransitionRules.clamp(internal, TransitionRules.bounds(total, SR))
        assertNull(TransitionRules.problem(c, total, SR))
        assertTrue(c.outStartFrame >= 110L * SR)
        assertTrue(c.inStartFrame <= 30L * SR)
        val good = SongTransition(outStartFrame = 195L * SR, inStartFrame = SR / 2L, crossfadeFrames = 2 * SR)
        assertNull(TransitionRules.problem(good, total, SR))
    }
}
