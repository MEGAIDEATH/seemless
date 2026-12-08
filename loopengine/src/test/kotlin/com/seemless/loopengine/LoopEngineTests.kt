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
