package com.seemless.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import com.seemless.app.library.MetadataExtractor
import com.seemless.app.playback.engine.ContentInput
import com.seemless.app.playback.engine.PcmSources
import com.seemless.core.lyrics.LyricsSourceType
import com.seemless.core.metadata.TagReader
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** Every supported format is actually decoded by the device's decoders, not just listed. */
@RunWith(AndroidJUnit4::class)
class DecodingTest {
    private val ctx = Fixtures.targetContext

    private fun decodeAll(name: String): Triple<Int, Int, Long> {
        PcmSources.open(ctx, Fixtures.uri(name)).use { src ->
            val buf = FloatArray(4096 * src.channels)
            var frames = 0L
            var peak = 0f
            while (true) {
                val n = src.read(buf, 4096)
                if (n <= 0) break
                for (i in 0 until n * src.channels) peak = maxOf(peak, abs(buf[i]))
                frames += n
            }
            assertTrue("$name decoded silence", peak > 0.05f)
            assertTrue("$name is not clipped garbage", peak <= 1.01f)
            return Triple(src.sampleRate, src.channels, frames)
        }
    }

    @Test
    fun decodesEveryFormat() {
        val expected = mapOf(
            "song.wav" to 44100, "song_24.wav" to 44100, "song_f32.wav" to 44100, "song.aiff" to 44100, "song.flac" to 44100,
            "song_24_96.flac" to 96000, "song.mp3" to 44100, "song.ogg" to 44100, "song.opus" to 48000, "song.m4a" to 44100,
        )
        for ((name, rate) in expected) {
            val t0 = System.nanoTime()
            val (sr, ch, frames) = decodeAll(name)
            val ms = (System.nanoTime() - t0) / 1_000_000
            val durationMs = frames * 1000 / sr
            Fixtures.perf("decode $name: ${durationMs} ms of audio in $ms ms (${sr} Hz, $ch ch)")
            assertEquals("$name sample rate", rate, sr)
            assertEquals("$name channels", 2, ch)
            assertTrue("$name duration $durationMs", abs(durationMs - Fixtures.SONG_MS) < 400)
        }
    }

    @Test
    fun seekingIsSampleAccurateAcrossDecoders() {
        // Reading a region after a seek must equal the same region reached by linear decoding.
        val failures = ArrayList<String>()
        for (name in listOf("song.flac", "song.mp3", "song.ogg", "song.m4a", "song.opus", "song.aiff")) {
            PcmSources.open(ctx, Fixtures.uri(name)).use { src ->
                val target = src.sampleRate * 20L + 12345
                val linear = FloatArray(2048 * src.channels)
                val buf = FloatArray(4096 * src.channels)
                var pos = 0L
                while (pos + 4096 <= target) { pos += src.read(buf, 4096) }
                var need = (target - pos).toInt()
                while (need > 0) { val n = src.read(buf, need); need -= n; pos += n; if (n == 0) break }
                src.read(linear, 2048)
                src.seekTo(target)
                assertEquals(target, src.position)
                val seeked = FloatArray(2048 * src.channels)
                src.read(seeked, 2048)
                var corr = 0.0; var ea = 0.0; var eb = 0.0
                for (i in linear.indices) { corr += linear[i] * seeked[i]; ea += linear[i] * linear[i]; eb += seeked[i] * seeked[i] }
                val rho = corr / Math.sqrt(ea * eb + 1e-12)
                // diagnostics: which frame offset would have matched best
                var bestLag = 0; var bestRho = -2.0
                val wide = run { src.seekTo(target - 3000); FloatArray((2048 + 6000) * src.channels).also { src.read(it, 2048 + 6000) } }
                for (lag in -3000..3000 step 1) {
                    var c2 = 0.0; var e2 = 0.0
                    for (i in 0 until 512) { val a = linear[i * 2]; val b = wide[(3000 + lag + i) * 2]; c2 += a * b; e2 += b * b }
                    var e1 = 0.0; for (i in 0 until 512) e1 += linear[i * 2] * linear[i * 2]
                    val r = c2 / Math.sqrt(e1 * e2 + 1e-12)
                    if (r > bestRho) { bestRho = r; bestLag = lag }
                }
                Fixtures.perf("seek accuracy $name: correlation $rho; best lag $bestLag frames (rho $bestRho)")
                if (rho <= 0.98 || abs(bestLag) > 1) failures += "$name rho=$rho lag=$bestLag"
            }
        }
        assertTrue("seek mismatch: $failures", failures.isEmpty())
    }

    @Test
    fun corruptFilesFailGracefully() {
        try {
            PcmSources.open(ctx, Fixtures.uri("corrupt.mp3")).use { it.read(FloatArray(8192), 4096) }
            fail("random bytes must not decode")
        } catch (e: Exception) { /* expected: IOException with a message, no crash */ }
        val meta = MetadataExtractor(ctx).extract(Fixtures.uri("corrupt.mp3"), null)
        assertFalse(meta.playable)
        assertTrue(meta.unsupportedReason!!.isNotBlank())
        // a truncated FLAC decodes what exists and then ends cleanly
        PcmSources.open(ctx, Fixtures.uri("truncated.flac")).use { src ->
            val buf = FloatArray(4096 * 2)
            var total = 0L
            while (true) { val n = runCatching { src.read(buf, 4096) }.getOrDefault(0); if (n <= 0) break; total += n }
            assertTrue(total > 0)
        }
    }

    @Test
    fun metadataAndTechnicalInfo() {
        val ex = MetadataExtractor(ctx)
        val flac = ex.extract(Fixtures.uri("song.flac"), null)
        assertTrue(flac.playable)
        assertEquals("Fixture Song", flac.tags.title)
        assertEquals("Seemless Tests", flac.tags.artist)
        assertEquals("Fixture Album", flac.tags.album)
        assertEquals(2026, flac.tags.year)
        assertEquals(16, flac.bitDepth)
        assertEquals(44100, flac.sampleRate)
        val hi = ex.extract(Fixtures.uri("song_24_96.flac"), null)
        assertEquals(96000, hi.sampleRate)
        assertEquals(24, hi.bitDepth)
        val mp3 = ex.extract(Fixtures.uri("song.mp3"), null)
        assertEquals("Fixture Song MP3", mp3.tags.title)
        assertTrue(mp3.bitrate!! in 150_000..260_000)
        for (n in listOf("song.ogg", "song.opus", "song.m4a", "song.aiff", "song_24.wav")) {
            assertTrue("$n playable", ex.extract(Fixtures.uri(n), null).playable)
        }
        val wav24 = ex.extract(Fixtures.uri("song_24.wav"), null)
        assertEquals(24, wav24.bitDepth)
    }

    @Test
    fun embeddedLyricsFromFlac() {
        val tags = ContentInput.open(ctx, Fixtures.uri("song.flac")).use { TagReader.read(it) }
        val doc = tags.lyrics.first()
        assertEquals(LyricsSourceType.EMBEDDED_SYNCED, doc.source)
        assertEquals(1000L, doc.lines.first().timeMs)
    }
}
