package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt

class AutoMixTest {
    private val sr = SongBuilder.SR

    private fun wav(b: SongBuilder.Built): PcmSourceFactory {
        val f = File.createTempFile("automix", ".wav"); f.deleteOnExit()
        WavWriter.write16(f, b.samples, b.channels, sr)
        return PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) }
    }

    private fun song(bpm: Double, transpose: Int = 0, seed: Int = 5) = SongBuilder.build(bpm, listOf(
        SongBuilder.intro(2).copy(transpose = transpose), SongBuilder.partA().copy(transpose = transpose), SongBuilder.partB().copy(transpose = transpose),
        SongBuilder.partA().copy(transpose = transpose), SongBuilder.partD(8).copy(transpose = transpose), SongBuilder.partA(8).copy(transpose = transpose, fadeOut = true),
    ), hatSeed = seed)

    @Test
    fun analysisFindsTempoDownbeatsKeyAndSections() {
        for (bpm in listOf(96.0, 120.0, 128.0)) {
            val s = song(bpm)
            val a = MixAnalyzer.analyze(wav(s))
            println("bpm $bpm: ${"%.2f".format(a.bpm)} stab ${"%.2f".format(a.tempoStability)} first downbeat ${"%.3f".format(a.firstDownbeatSec)} (A at ${"%.3f".format(s.start("A"))}) " +
                "conf ${"%.2f".format(a.downbeatConfidence)} key ${a.keyRoot}${if (a.keyMinor) "m" else ""} intro end ${"%.1f".format(a.introEndSec)} outro ${"%.1f".format(a.outroStartSec)}")
            assertEquals(bpm, a.bpm, 0.3)
            assertTrue(a.hasSteadyBeat)
            // the downbeat grid lines up with the bars (the intro's first bar is a bar too)
            val barSec = 240 / bpm
            val off = ((a.firstDownbeatSec - s.start("A")) / barSec).let { it - Math.round(it) } * barSec
            assertTrue("downbeat off by ${off * 1000} ms", abs(off) < 0.02)
            assertEquals("C major (or A minor)", true, (a.keyRoot == 0 && !a.keyMinor) || (a.keyRoot == 9 && a.keyMinor))
            assertTrue("intro ends after the pad intro", a.introEndSec >= s.start("A") - barSec && a.introEndSec <= s.start("A") + barSec)
            assertTrue("outro starts at the fade", a.outroStartSec >= s.start("A", 2) && a.outroStartSec <= s.seconds)
        }
        val enc = MixAnalyzer.analyze(wav(song(120.0)))
        assertEquals(enc, MixAnalysis.decode(enc.encode())!!.copy(barEnergyDb = enc.barEnergyDb, barBassShare = enc.barBassShare, barMidBusy = enc.barMidBusy))
    }

    @Test
    fun plannerBypassesAndMatches() {
        val a = MixAnalyzer.analyze(wav(song(120.0)))
        val near = MixAnalyzer.analyze(wav(song(124.0, transpose = 7, seed = 9)))
        val far = MixAnalyzer.analyze(wav(song(96.0, seed = 11)))
        assertEquals(MixStyle.NONE, MixPlanner.plan(a, near, sameAlbumInOrder = true).style)
        assertEquals(MixBypass.SAME_ALBUM, MixPlanner.plan(a, near, sameAlbumInOrder = true).bypass)
        assertEquals(MixBypass.NO_TRANSITION_PREFERENCE, MixPlanner.plan(a, near, false, MixPreferences(style = MixStyle.NONE)).bypass)
        val xf = MixPlanner.plan(a, far, false)
        assertEquals("120 → 96 BPM is 25 %: no beat matching", MixStyle.CROSSFADE, xf.style)
        assertEquals(MixBypass.TEMPO_TOO_FAR, xf.bypass)
        assertEquals(1.0, xf.stretch, 0.0)
        val p = MixPlanner.plan(a, near, false)
        println("plan: ${p.explanation} out ${"%.2f".format(p.outStartSec)} in ${"%.2f".format(p.inStartSec)} overlap ${"%.2f".format(p.overlapSec)} stretch ${"%.4f".format(p.stretch)} compat ${"%.2f".format(p.compatibility)}")
        assertEquals(MixStyle.BEAT_MATCHED, p.style); assertNull(p.bypass)
        assertEquals(124.0 / 120.0, p.stretch, 0.005)
        // mix-out on a downbeat that starts an 8-bar phrase, mix-in on B's first downbeat
        val barsOut = (p.outStartSec - a.firstDownbeatSec) / a.barSec
        assertEquals(0.0, barsOut - Math.round(barsOut), 0.01)
        assertEquals(0L, Math.round(barsOut) % 8)
        assertEquals(near.firstDownbeatSec, p.inStartSec, 0.02)
        assertTrue("the mix ends before A's sound ends", p.outStartSec + p.overlapSec * p.stretch <= a.soundEndSec + 0.05)
        assertTrue(p.compatibility in 0.0..1.0)
    }

    @Test
    fun wsolaKeepsPitchAndChangesSpeed() {
        val secs = 4.0
        val n = (secs * sr).toInt()
        val sine = FloatArray(n * 2) { (0.5 * sin(2 * PI * 440 * (it / 2) / sr)).toFloat() }
        // speed 1 is an exact pass-through
        run {
            var pos = 0
            val w = Wsola(2, sr) { dst, k -> val m = minOf(k, n - pos); System.arraycopy(sine, pos * 2, dst, 0, m * 2); pos += m; m }
            val out = FloatArray(n * 2)
            val got = w.render(out, n - 4096, 1.0)
            for (i in 0 until got * 2) assertEquals(sine[i], out[i], 1e-5f)
        }
        for (speed in listOf(0.95, 1.05)) {
            var pos = 0
            val w = Wsola(2, sr) { dst, k -> val m = minOf(k, n - pos); System.arraycopy(sine, pos * 2, dst, 0, m * 2); pos += m; m }
            val outFrames = (2.0 * sr).toInt()
            val out = FloatArray(outFrames * 2)
            assertEquals(outFrames, w.render(out, outFrames, speed))
            var crossings = 0
            for (i in 1 until outFrames) if (out[2 * (i - 1)] < 0 && out[2 * i] >= 0) crossings++
            val hz = crossings / 2.0
            assertEquals("pitch at speed $speed", 440.0, hz, 3.0)
            assertEquals("input consumed at speed $speed", outFrames * speed, w.inputPosition.toDouble(), sr * 0.03)
        }
    }

    /** During a beat-matched mix the kicks of both songs land together, and the level never dips or jumps. */
    @Test
    fun beatMatchedMixAlignsBeatsAndKeepsLevel() {
        val sa = song(120.0); val sb = song(124.0, transpose = 7, seed = 9)
        val fa = wav(sa); val fb = wav(sb)
        val a = MixAnalyzer.analyze(fa); val b = MixAnalyzer.analyze(fb)
        val p = MixPlanner.plan(a, b, false)
        fun render(gA: Float, gB: Float): FloatArray {
            val ra = fa.open().also { it.seekTo((p.outStartSec * sr).toLong()) }
            val rb = fb.open().also { it.seekTo((p.inStartSec * sr).toLong()) }
            val t = MixTransition({ d, k -> ra.read(d, k) }, { d, k -> rb.read(d, k) }, 2, sr, p, gA, gB, b.beatSec)
            val out = FloatArray(t.totalFrames.toInt() * 2)
            val tmp = FloatArray(4096 * 2)
            var o = 0
            while (!t.finished) { val k = t.render(tmp, 4096); if (k == 0) break; System.arraycopy(tmp, 0, out, o * 2, k * 2); o += k }
            return out
        }
        // low-frequency attack envelopes (≈3 ms steps) of each song as heard in the mix
        val hop = 128
        fun attacks(x: FloatArray): DoubleArray {
            val m = x.size / 2 / hop
            val e = DoubleArray(m); var lp = 0.0
            for (w in 0 until m) for (k in w * hop until (w + 1) * hop) { lp += 0.02 * ((x[2 * k] + x[2 * k + 1]) / 2 - lp); e[w] += lp * lp }
            return DoubleArray(m) { if (it < 2) 0.0 else kotlin.math.max(0.0, kotlin.math.ln((e[it] + 1e-9) / (e[it - 2] + 1e-9))) }
        }
        val ea = attacks(render(1f, 0f)); val eb = attacks(render(0f, 1f))
        // where the beats fall (phase within B's beat, folded over each half of the overlap): A's must
        // match B's, and stay put from the first half to the second (no drift)
        val period = b.beatSec * sr / hop
        fun phaseMs(e: DoubleArray, from: Int, to: Int): Double {
            var best = 0; var bestS = -1.0
            for (off in 0 until period.toInt()) {
                var sum = 0.0; var t = from + off.toDouble()
                while (t < to) { sum += e[t.toInt()]; t += period }
                if (sum > bestS) { bestS = sum; best = off }
            }
            return best * hop * 1000.0 / sr
        }
        val half = ea.size / 2
        val phases = listOf(phaseMs(ea, 2, half), phaseMs(ea, half, ea.size), phaseMs(eb, 2, half), phaseMs(eb, half, ea.size))
        val periodMs = b.beatSec * 1000
        fun dist(x: Double, y: Double) = abs(x - y).let { minOf(it, periodMs - it) }
        println("beat phases (A 1st half, A 2nd, B 1st, B 2nd): ${phases.joinToString { "%.1f".format(it) }} ms")
        for (x in phases) for (y in phases) assertTrue("beat phases $phases ms", dist(x, y) <= 15)
        // level in two-beat windows
        val mix = render(1f, 1f)
        val lw = (2 * b.beatSec * sr).toInt() // one kick and one snare per window
        val levels = (0 until mix.size / 2 / lw).map { w -> var s = 0.0; for (k in w * lw until (w + 1) * lw) { val v = (mix[2 * k] + mix[2 * k + 1]) / 2.0; s += v * v }; 10 * log10(s / lw + 1e-12) }
        // the mix starts at A's level and ends at B's; in between it neither dips nor swells beyond them
        val startL = levels.take(4).average(); val endL = levels.takeLast(4).average()
        println("mix levels: start ${"%.1f".format(startL)} end ${"%.1f".format(endL)} min ${"%.1f".format(levels.min())} max ${"%.1f".format(levels.max())} dB")
        assertTrue("dip to ${levels.min()}", levels.min() >= minOf(startL, endL) - 6)
        assertTrue("swell to ${levels.max()}", levels.max() <= maxOf(startL, endL) + 3)
    }

    @Test
    fun crossfadeFallbackIsEqualPower() {
        val p = MixPlan(MixStyle.CROSSFADE, MixBypass.TEMPO_TOO_FAR, 10.0, 0.0, 2.0, 1.0, false, 0.5, "")
        // two uncorrelated noises of equal level: the sum keeps the level (no dip at the middle)
        val rnd = java.util.Random(1)
        val t = MixTransition({ d, k -> for (i in 0 until k * 2) d[i] = (rnd.nextGaussian() * 0.1).toFloat(); k }, { d, k -> for (i in 0 until k * 2) d[i] = (rnd.nextGaussian() * 0.1).toFloat(); k }, 2, sr, p)
        val out = FloatArray(t.totalFrames.toInt() * 2)
        assertEquals(t.totalFrames.toInt(), t.render(out, t.totalFrames.toInt()))
        val q = out.size / 8
        fun rms(from: Int) = sqrt((from until from + q).sumOf { out[it].toDouble() * out[it] } / q)
        val start = rms(0); val middle = rms(out.size / 2 - q / 2); val end = rms(out.size - q)
        assertEquals(1.0, middle / start, 0.1); assertEquals(1.0, end / start, 0.1)
    }
}
