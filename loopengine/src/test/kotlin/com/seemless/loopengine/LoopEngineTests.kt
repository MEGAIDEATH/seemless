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

class SeamSignatureTest {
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
