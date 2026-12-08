package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToLong
import kotlin.math.sin

class CrossfadeTest {
    @Test
    fun powerIsConstantForAnyCorrelation() {
        for (rho in listOf(0.0, 0.3, 0.7, 1.0)) {
            for (i in 0..100) {
                val p = Crossfade.expectedPower(i / 100.0, rho)
                assertEquals("rho=$rho t=$i", 1.0, p, 1e-9)
            }
        }
    }

    @Test
    fun fullyCorrelatedFadeIsEqualGain() {
        val n = 256
        val gi = FloatArray(n); val go = FloatArray(n)
        Crossfade.gains(n, 1.0, gi, go)
        for (i in 0 until n) assertEquals(1f, gi[i] + go[i], 1e-5f)
        assertTrue(gi.first() < 0.05f && go.last() < 0.05f)
    }

    @Test
    fun uncorrelatedFadeIsEqualPower() {
        val n = 256
        val gi = FloatArray(n); val go = FloatArray(n)
        Crossfade.gains(n, 0.0, gi, go)
        for (i in 0 until n) assertEquals(1f, gi[i] * gi[i] + go[i] * go[i], 1e-5f)
    }

    @Test
    fun negativeCorrelationIsClampedToEqualPower() {
        val n = 64
        val a = FloatArray(n); val b = FloatArray(n); val c = FloatArray(n); val d = FloatArray(n)
        Crossfade.gains(n, -0.8, a, b); Crossfade.gains(n, 0.0, c, d)
        assertTrue(a.contentEquals(c) && b.contentEquals(d))
    }

    @Test
    fun recommendedLengthShrinksWithCorrelation() {
        assertTrue(Crossfade.recommendedMs(0.98, 20000) < Crossfade.recommendedMs(0.2, 20000))
        assertTrue(Crossfade.recommendedMs(0.0, 200) <= 50)
    }
}

class RawPcmTest {
    @Test
    fun wav16RoundTrip() {
        val f = File.createTempFile("pcmtest", ".wav")
        val data = SynthMusic.sine(0.5, 440.0, channels = 2)
        WavWriter.write16(f, data, 2, SynthMusic.SR)
        RawPcmSource.open(FileChannelInput.open(f)).use { src ->
            assertEquals(2, src.channels)
            assertEquals(SynthMusic.SR, src.sampleRate)
            assertEquals(data.size / 2L, src.totalFrames)
            src.seekTo(1000)
            val buf = FloatArray(200)
            assertEquals(100, src.read(buf, 100))
            for (i in 0 until 200) assertEquals(data[2000 + i], buf[i], 1f / 16000)
        }
        f.delete()
    }

    @Test
    fun aiff24BitBigEndianIsDecoded() {
        val frames = 64
        val samples = IntArray(frames) { (sin(2 * PI * it / 16) * 4_000_000).toInt() }
        val ssndBody = ByteBuffer.allocate(8 + frames * 3).order(ByteOrder.BIG_ENDIAN)
        ssndBody.putInt(0); ssndBody.putInt(0)
        for (s in samples) { ssndBody.put((s shr 16).toByte()); ssndBody.put((s shr 8).toByte()); ssndBody.put(s.toByte()) }
        val comm = ByteBuffer.allocate(18).order(ByteOrder.BIG_ENDIAN)
        comm.putShort(1); comm.putInt(frames); comm.putShort(24)
        // 44100 as 80-bit extended
        comm.put(byteArrayOf(0x40, 0x0E, 0xAC.toByte(), 0x44, 0, 0, 0, 0, 0, 0))
        val body = ByteBuffer.allocate(4 + 8 + 18 + 8 + ssndBody.capacity()).order(ByteOrder.BIG_ENDIAN)
        body.put("AIFF".toByteArray())
        body.put("COMM".toByteArray()); body.putInt(18); body.put(comm.array())
        body.put("SSND".toByteArray()); body.putInt(ssndBody.capacity()); body.put(ssndBody.array())
        val file = ByteBuffer.allocate(8 + body.capacity()).order(ByteOrder.BIG_ENDIAN)
        file.put("FORM".toByteArray()); file.putInt(body.capacity()); file.put(body.array())
        RawPcmSource.open(ByteArrayInput(file.array())).use { src ->
            assertEquals(44100, src.sampleRate)
            assertEquals(1, src.channels)
            assertEquals(24, src.format.bitsPerSample)
            assertEquals(frames.toLong(), src.totalFrames)
            val buf = FloatArray(frames)
            assertEquals(frames, src.read(buf, frames))
            for (i in 0 until frames) assertEquals(samples[i] / 8388608f, buf[i], 1e-6f)
        }
    }

    @Test
    fun compressedWavIsRejectedNotMisread() {
        val bb = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        bb.put("RIFF".toByteArray()); bb.putInt(36); bb.put("WAVE".toByteArray())
        bb.put("fmt ".toByteArray()); bb.putInt(16); bb.putShort(0x55); bb.putShort(2)
        bb.putInt(44100); bb.putInt(0); bb.putShort(0); bb.putShort(0)
        bb.put("data".toByteArray()); bb.putInt(0)
        try {
            RawPcmParser.parse(ByteArrayInput(bb.array())); fail("expected rejection")
        } catch (e: UnsupportedAudioException) { /* ok */ }
    }

    @Test
    fun garbageIsRejected() {
        try {
            RawPcmParser.parse(ByteArrayInput(ByteArray(100) { it.toByte() })); fail()
        } catch (e: UnsupportedAudioException) { /* ok */ }
    }
}

class LoopRendererTest {
    private val sr = SynthMusic.SR

    private fun factoryOf(data: FloatArray, ch: Int) = PcmSourceFactory { ArrayPcmSource(data, ch, sr) }

    @Test
    fun periodicSignalLoopsWithoutAnyDeviation() {
        // 441 Hz has a period of exactly 100 samples, so A and B on period boundaries are identical points.
        val data = SynthMusic.sine(10.0, 441.0)
        val r = LoopRenderer(factoryOf(data, 1))
        r.setLoop(LoopRegion(2L * sr, 6L * sr, (0.05 * sr).toInt(), 1.0), true)
        val out = FloatArray(sr * 30)
        assertEquals(out.size, r.render(out, out.size))
        assertTrue("expected several transitions", r.transitionsCompleted >= 6)
        val expected = SynthMusic.sine(30.0, 441.0)
        var maxErr = 0f
        for (i in out.indices) maxErr = max(maxErr, abs(out[i] - expected[i]))
        assertTrue("max deviation $maxErr", maxErr < 1e-3f)
    }

    @Test
    fun uncorrelatedSeamKeepsLoudnessConstant() {
        val data = SynthMusic.ambience(12.0)
        val r = LoopRenderer(factoryOf(data, 1))
        val xf = (0.2 * sr).toInt()
        r.setLoop(LoopRegion(2L * sr, 9L * sr, xf, 0.0), true)
        val out = FloatArray(sr * 25)
        r.render(out, out.size)
        val steady = rmsDb(data, 3 * sr, 4 * sr)
        // windows centred on every transition
        val loopLen = 7 * sr
        var seam = 9 * sr - xf / 2
        while (seam + xf < out.size) {
            val db = rmsDb(out, seam, xf)
            assertEquals("seam at $seam", steady, db, 1.5)
            seam += loopLen
        }
    }

    @Test
    fun neverReachesEndWhileLooping() {
        val data = SynthMusic.sine(5.0, 220.0, channels = 2)
        val r = LoopRenderer(factoryOf(data, 2))
        r.setLoop(LoopRegion(sr.toLong(), 4L * sr, 2048, 0.5), true)
        val out = FloatArray(sr * 2)
        repeat(30) { assertEquals(sr, r.render(out, sr)) } // 30 s from a 5 s file
        assertTrue(r.sourcePosition < 4L * sr)
    }

    @Test
    fun disablingLoopExitsToNaturalEnd() {
        val data = SynthMusic.sine(5.0, 220.0)
        val r = LoopRenderer(factoryOf(data, 1))
        r.setLoop(LoopRegion(sr.toLong(), 3L * sr, 1024, 1.0), true)
        val out = FloatArray(sr)
        repeat(6) { r.render(out, sr) }
        r.setLoopEnabled(false)
        var total = 0L
        while (true) { val n = r.render(out, sr); total += n; if (n < sr) break }
        assertTrue("should end within one file length", total <= 5L * sr)
        assertEquals(5L * sr, r.sourcePosition)
    }

    @Test
    fun lateEngagementFadesBackToLoopStart() {
        val data = SynthMusic.sine(10.0, 441.0)
        val r = LoopRenderer(factoryOf(data, 1))
        r.seekTo(8L * sr)
        r.setLoop(LoopRegion(2L * sr, 5L * sr, 2205, 1.0), true)
        val out = FloatArray(sr * 4)
        assertEquals(out.size, r.render(out, out.size))
        val pos = r.sourcePosition
        assertTrue("position $pos should be back inside the loop", pos in 2L * sr..5L * sr)
    }

    @Test
    fun reportsJumpAtCrossfadeMidpoint() {
        val data = SynthMusic.sine(10.0, 441.0)
        val r = LoopRenderer(factoryOf(data, 1))
        val xf = 4410
        r.setLoop(LoopRegion(2L * sr, 6L * sr, xf, 1.0), true)
        val out = FloatArray(sr * 7)
        r.render(out, out.size)
        val jumps = r.drainJumps()
        assertEquals(1, jumps.size)
        assertEquals(6L * sr, jumps[0].outputFrame)
        assertEquals(2L * sr, jumps[0].sourceFrame)
    }

    @Test
    fun changingRegionMidPlaybackIsHonoured() {
        val data = SynthMusic.sine(20.0, 441.0)
        val r = LoopRenderer(factoryOf(data, 1))
        r.setLoop(LoopRegion(2L * sr, 10L * sr, 2205, 1.0), true)
        val out = FloatArray(sr)
        repeat(3) { r.render(out, sr) }
        r.setLoop(LoopRegion(1L * sr, 5L * sr, 2205, 1.0), true)
        repeat(20) { r.render(out, sr) }
        assertTrue(r.sourcePosition in 1L * sr..5L * sr)
    }

    @Test
    fun seekResetsTransitionsAndPosition() {
        val data = SynthMusic.sine(10.0, 441.0)
        val r = LoopRenderer(factoryOf(data, 1))
        r.seekTo(3L * sr)
        assertEquals(3L * sr, r.sourcePosition)
        assertFalse(r.drainJumps().isEmpty())
    }
}

class LoopAnalyzerTest {

    private fun wavFactory(samples: FloatArray, ch: Int): Pair<File, PcmSourceFactory> {
        val f = File.createTempFile("song", ".wav")
        f.deleteOnExit()
        WavWriter.write16(f, samples, ch, SynthMusic.SR)
        return f to PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(f)) }
    }

    @Test
    fun findsPhraseAlignedLoopsInStructuredMusic() {
        val song = SynthMusic.song()
        val (_, factory) = wavFactory(song.samples, song.channels)
        val t0 = System.nanoTime()
        val result = LoopAnalyzer().analyze(factory)
        val ms = (System.nanoTime() - t0) / 1_000_000
        println("Structured song (${song.samples.size / 2 / SynthMusic.SR}s): analysis $ms ms, tempo ${result.tempoBpm}")
        result.candidates.forEach { println("  ${it.startMs}..${it.endMs} score=${"%.3f".format(it.score)} beats=${it.beats} xf=${it.crossfadeMs} :: ${it.explanation}") }
        assertEquals(LoopAnalysisOutcome.FOUND, result.outcome)
        assertTrue(result.candidates.size in 1..3)
        val best = result.candidates.first()
        assertTrue("score ${best.score}", best.score > 0.7)
        val phraseMs = (song.phraseSec * 1000).roundToLong()
        val len = best.durationMs
        val k = (len.toDouble() / phraseMs).let { Math.round(it) }
        assertTrue("loop length $len should be a whole number of phrases", k >= 1 && abs(len - k * phraseMs) <= 60)
        assertTrue("loop must start after the intro: ${best.startMs}", best.startMs >= (song.introSec * 1000 - 500).toLong())
        val bodyEndMs = ((song.introSec + song.phrases * song.phraseSec) * 1000).toLong()
        assertTrue("loop must end before the fade-out", best.endMs <= bodyEndMs + 500)
        assertTrue(result.tempoBpm != null && abs(result.tempoBpm!! - 120.0) < 3.0)
        assertTrue(best.beats != null && best.beats!! % 4 == 0)
        assertTrue(best.explanation.isNotBlank())
        // candidates are distinct
        for (i in result.candidates.indices) for (j in i + 1 until result.candidates.size) {
            val a = result.candidates[i]; val b = result.candidates[j]
            assertFalse(a.startMs == b.startMs && a.endMs == b.endMs)
        }
        assertTrue(result.waveform.isNotEmpty())
    }

    @Test
    fun detectedLoopPlaysBackSeamlessly() {
        val song = SynthMusic.song()
        val (_, factory) = wavFactory(song.samples, song.channels)
        val best = LoopAnalyzer().analyze(factory).candidates.first()
        val sr = SynthMusic.SR
        val xf = best.crossfadeMs * sr / 1000
        val r = LoopRenderer(factory)
        r.setLoop(LoopRegion(best.startFrame, best.endFrame, xf, best.seamCorrelation), true)
        val total = (best.endFrame + 3 * (best.endFrame - best.startFrame)).toInt()
        val out = FloatArray(total * 2)
        assertEquals(total, r.render(out, total))
        assertTrue(r.transitionsCompleted >= 3)
        val mono = out.toMono(2)
        val orig = song.samples.toMono(2)
        // Loudness in 50 ms windows across each seam must track the original music closely.
        val win = sr / 20
        val loopLen = (best.endFrame - best.startFrame).toInt()
        for (cycle in 0 until 3) {
            val seamOut = (best.endFrame + cycle * loopLen).toInt()
            for (w in -4..3) {
                val o = seamOut + w * win
                val outDb = rmsDb(mono, o, win)
                // the corresponding original audio: before the seam = before B, after = after A
                val srcPos = if (w < 0) best.endFrame.toInt() + w * win else best.startFrame.toInt() + w * win
                val origDb = rmsDb(orig, srcPos, win)
                assertEquals("cycle $cycle window $w", origDb, outDb, 2.0)
            }
        }
        // No click: the largest sample-to-sample step near seams is not larger than in the music itself.
        var maxStepMusic = 0f
        for (i in 1 until orig.size) maxStepMusic = max(maxStepMusic, abs(orig[i] - orig[i - 1]))
        var maxStepSeam = 0f
        for (cycle in 0 until 3) {
            val s = (best.endFrame + cycle * loopLen).toInt()
            for (i in s - xf until s + xf) maxStepSeam = max(maxStepSeam, abs(mono[i] - mono[i - 1]))
        }
        assertTrue("seam step $maxStepSeam vs music $maxStepMusic", maxStepSeam <= maxStepMusic * 1.05f)
    }

    @Test
    fun worksAcrossTempos() {
        for (bpm in listOf(92.0, 141.0)) {
            val song = SynthMusic.song(bpm = bpm, phrases = 3, seed = bpm.toInt())
            val (_, factory) = wavFactory(song.samples, 2)
            val result = LoopAnalyzer().analyze(factory)
            val best = result.candidates.first()
            // The progression repeats its first two bars at bar 4 (C Am | C Am), so any whole number of
            // 4-bar sections is a musically valid loop, not just whole 8-bar phrases.
            val phraseMs = song.phraseSec * 1000 / 2
            val k = Math.round(best.durationMs / phraseMs)
            println("bpm $bpm -> tempo ${result.tempoBpm} best ${best.startMs}..${best.endMs} (${best.beats} beats) score ${"%.3f".format(best.score)}")
            assertTrue("bpm $bpm: ${best.durationMs} vs phrase $phraseMs", k >= 1 && abs(best.durationMs - k * phraseMs) <= 80)
            assertTrue(abs(result.tempoBpm!! - bpm) < 4)
        }
    }

    @Test
    fun reportsNoLoopForNonRepeatingAudio() {
        val (_, factory) = wavFactory(SynthMusic.nonRepeating(), 1)
        val result = LoopAnalyzer().analyze(factory)
        println("Non-repeating: outcome=${result.outcome} message=${result.message}")
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, result.outcome)
        assertTrue(result.candidates.isEmpty())
        assertTrue(result.message!!.isNotBlank())
    }

    @Test
    fun loopsStationaryAmbienceAsTexture() {
        val (_, factory) = wavFactory(SynthMusic.ambience(45.0), 1)
        val result = LoopAnalyzer().analyze(factory)
        println("Ambience: ${result.candidates.map { "${it.startMs}-${it.endMs} ${"%.2f".format(it.score)} xf=${it.crossfadeMs}" }}")
        assertEquals(LoopAnalysisOutcome.FOUND, result.outcome)
        // noise has no waveform correlation, so a long smoothing crossfade must be recommended
        assertTrue(result.candidates.first().crossfadeMs >= 120)
        assertTrue(result.tempoBpm == null)
    }

    @Test
    fun tooShortTrackHasNoLoop() {
        val (_, factory) = wavFactory(SynthMusic.sine(3.0, 300.0), 1)
        val result = LoopAnalyzer().analyze(factory)
        assertEquals(LoopAnalysisOutcome.NO_SUITABLE_LOOP, result.outcome)
    }

    @Test
    fun analysisCanBeCancelled() {
        val song = SynthMusic.song()
        val (_, factory) = wavFactory(song.samples, 2)
        var calls = 0
        try {
            LoopAnalyzer().analyze(factory, cancel = { ++calls > 20 })
            fail("expected cancellation")
        } catch (e: AnalysisCancelledException) { /* ok */ }
    }

    @Test
    fun analysisIsDeterministic() {
        val song = SynthMusic.song(phrases = 3)
        val (_, factory) = wavFactory(song.samples, 2)
        val a = LoopAnalyzer().analyze(factory).candidates.map { it.startFrame to it.endFrame }
        val b = LoopAnalyzer().analyze(factory).candidates.map { it.startFrame to it.endFrame }
        assertEquals(a, b)
    }

    @Test
    fun seamSignatureDetectsReplacedAudio() {
        val song = SynthMusic.song(phrases = 3)
        val src = ArrayPcmSource(song.samples, 2, SynthMusic.SR)
        val sigA = SeamSignature.compute(src, 20L * SynthMusic.SR)
        val same = SeamSignature.compute(ArrayPcmSource(song.samples.copyOf(), 2, SynthMusic.SR), 20L * SynthMusic.SR)
        val other = SeamSignature.compute(ArrayPcmSource(SynthMusic.nonRepeating(40.0).let { m -> FloatArray(m.size * 2) { m[it / 2] } }, 2, SynthMusic.SR), 20L * SynthMusic.SR)
        assertTrue(SeamSignature.similarity(sigA, same) > 0.95)
        assertTrue(SeamSignature.similarity(sigA, other) < 0.6)
        assertTrue(SeamSignature.decode(SeamSignature.encode(sigA)).contentEquals(sigA))
    }
}

class Mp3FrameIndexTest {
    private fun frame(padding: Boolean): ByteArray {
        val h = if (padding) 0xFFFB9200.toInt() else 0xFFFB9000.toInt() // MPEG-1 L3, 128 kbps, 44.1 kHz, stereo
        val len = 417 + if (padding) 1 else 0
        val b = ByteArray(len)
        b[0] = (h ushr 24).toByte(); b[1] = (h ushr 16).toByte(); b[2] = (h ushr 8).toByte(); b[3] = h.toByte()
        return b
    }

    @Test
    fun indexesFramesAfterId3AndIgnoresTrailingTag() {
        val id3 = byteArrayOf('I'.code.toByte(), 'D'.code.toByte(), '3'.code.toByte(), 4, 0, 0, 0, 0, 1, 0) + ByteArray(128)
        val frames = (0 until 50).map { frame(it % 3 == 0) }
        val tail = "TAG".toByteArray() + ByteArray(125)
        val data = id3 + frames.fold(ByteArray(0)) { a, b -> a + b } + tail
        val idx = Mp3FrameIndex.build(ByteArrayInput(data))!!
        assertEquals(50, idx.frameCount)
        assertEquals(44100, idx.sampleRate)
        assertEquals(2, idx.channels)
        assertEquals(1152, idx.samplesPerFrame)
        assertEquals(138L, idx.offset(0))
        assertEquals(418, idx.size(0))
        assertEquals(138L + 418, idx.offset(1))
        assertEquals(50L * 1152, idx.totalSamples)
    }

    @Test
    fun rejectsNonMp3() {
        assertEquals(null, Mp3FrameIndex.build(ByteArrayInput(ByteArray(5000) { (it * 7).toByte() })))
    }
}

class OggPageIndexTest {
    private fun input(): SeekableInput {
        val bytes = javaClass.getResourceAsStream("/vorbis6s.ogg")!!.readBytes()
        return ByteArrayInput(bytes)
    }

    /** Reference packet end positions from ffprobe (pts + duration per packet). */
    private fun ends(): List<Long> = javaClass.getResourceAsStream("/vorbis6s.packets.csv")!!.bufferedReader().readLines()
        .filter { it.isNotBlank() }.map { l -> l.split(",").let { it[0].trim().toLong() + it[1].trim().toLong() } }

    @Test
    fun packetsAndGranulesMatchReference() {
        val inp = input()
        val idx = OggPageIndex.build(inp)!!
        val ref = ends()
        val r = idx.reader(inp, 0)
        var n = 0
        var anchors = 0
        while (true) {
            val p = r.next() ?: break
            if (p.granule >= 0 && !p.pageIsLast) { assertEquals("packet $n", ref[n], p.granule); anchors++ }
            n++
        }
        assertEquals(ref.size, n)
        assertTrue(anchors > 3)
        assertEquals(6L * 44100, idx.totalSamples)
    }

    @Test
    fun readerFromSeekPageStartsAtPacketBoundary() {
        val inp = input()
        val idx = OggPageIndex.build(inp)!!
        val ref = ends()
        val target = 4L * 44100
        val page = idx.seekPage(target, 16384)
        assertTrue(page > idx.headerEndPage)
        assertTrue(idx.granule(page - 1) <= target - 16384)
        // the packets from this page must be a suffix of the full packet list
        val all = ArrayList<Int>()
        idx.reader(inp, 0).let { r -> while (true) all += (r.next() ?: break).data.size }
        val tail = ArrayList<Int>()
        idx.reader(inp, page).let { r -> while (true) tail += (r.next() ?: break).data.size }
        assertEquals(all.takeLast(tail.size), tail)
        assertTrue(tail.size < all.size)
        assertEquals(-1, idx.seekPage(1000, 16384))
        assertEquals(ref.size, all.size)
    }
}
