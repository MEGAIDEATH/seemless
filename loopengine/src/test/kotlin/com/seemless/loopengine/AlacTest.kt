package com.seemless.loopengine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The ALAC decoder against the PCM that was encoded (lossless, so the output must be identical):
 * 16 and 24-bit, mono, stereo and 5.1, 22.05-96 kHz, silence (zero runs), full-scale noise
 * (escaped frames), partial last frames, and sample-accurate seeking.
 */
class AlacTest {
    private val dir = File(javaClass.getResource("/alac/s16_stereo_44k.m4a")!!.toURI()).parentFile
    private val cases = listOf("s16_stereo_44k", "s24_stereo_96k", "s16_mono_22k_gaps", "s24_51_48k", "s16_stereo_48k_silence_noise")

    private fun wav(name: String) = RawPcmSource.open(FileChannelInput.open(File(dir, "$name.wav")))
    private fun alac(name: String) = AlacPcmSource.openIfAlac(FileChannelInput.open(File(dir, "$name.m4a")))!!

    @Test
    fun containerReportsTheRealCodec() {
        for (c in cases) {
            val t = FileChannelInput.open(File(dir, "$c.m4a")).use { Mp4Reader.readAudioTrack(it) }
            assertEquals("alac", t.codec)
            assertEquals("Apple Lossless (ALAC)", t.codecName)
        }
    }

    @Test
    fun decodesBitExactly() {
        for (c in cases) {
            val ref = wav(c); val dec = alac(c)
            assertEquals("$c rate", ref.sampleRate, dec.sampleRate)
            assertEquals("$c channels", ref.channels, dec.channels)
            assertEquals("$c length", ref.totalFrames, dec.totalFrames)
            val a = ref.readRegion(0, ref.totalFrames.toInt())
            val b = dec.readRegion(0, dec.totalFrames.toInt())
            assertEquals(a.size, b.size)
            var maxDiff = 0f
            for (i in a.indices) maxDiff = maxOf(maxDiff, kotlin.math.abs(a[i] - b[i]))
            assertEquals("$c must be lossless", 0f, maxDiff, 0f)
            ref.close(); dec.close()
        }
    }

    @Test
    fun seeksToTheExactSample() {
        for (c in cases) {
            val ref = wav(c); val dec = alac(c)
            for (frame in listOf(0L, 1L, 4095L, 4096L, 4097L, 12345L, ref.totalFrames - 100)) {
                val a = ref.readRegion(frame, 64); val b = dec.readRegion(frame, 64)
                assertTrue("$c @$frame", a.contentEquals(b))
                assertEquals(frame + 64, dec.position)
            }
            ref.close(); dec.close()
        }
    }

    @Test
    fun aacInM4aIsNotTakenForAlac() {
        val f = File(dir, "s16_stereo_44k.m4a")
        // same container, different codec: the sniffing reads the sample entry, not the extension
        val bytes = f.readBytes()
        val i = String(bytes, Charsets.ISO_8859_1).indexOf("alac")
        val patched = bytes.copyOf().also { "mp4a".toByteArray().copyInto(it, i) }
        assertNull(AlacPcmSource.openIfAlac(ByteArrayInput(patched)))
    }
}
