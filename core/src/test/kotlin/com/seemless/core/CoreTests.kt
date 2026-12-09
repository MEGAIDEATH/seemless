package com.seemless.core

import com.seemless.core.identity.FileIdentity
import com.seemless.core.identity.IdentityMatch
import com.seemless.core.identity.IdentityMatcher
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.identity.LoopValidity
import com.seemless.core.identity.StoredIdentity
import com.seemless.core.lyrics.Bidi
import com.seemless.core.lyrics.LrcParser
import com.seemless.core.lyrics.LyricsPriority
import com.seemless.core.lyrics.LyricsSourceType
import com.seemless.core.lyrics.SyltDecoder
import com.seemless.core.metadata.TagReader
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.scan.AnalysisThrottle
import com.seemless.core.scan.DeviceConditions
import com.seemless.core.scan.ScanCounts
import com.seemless.core.scan.ScanMode
import com.seemless.core.scan.ScanPlanner
import com.seemless.core.scan.ScanPreferences
import com.seemless.core.scan.ThrottleDecision
import com.seemless.core.scan.TrackAnalysisState
import com.seemless.core.shuffle.ShuffleEngine
import com.seemless.core.shuffle.ShuffleItem
import com.seemless.core.shuffle.ShuffleMode
import com.seemless.core.shuffle.ShuffleSettings
import com.seemless.core.stats.EndReason
import com.seemless.core.stats.HistoryEntry
import com.seemless.core.stats.ListeningPatternAnalyzer
import com.seemless.core.stats.PatternResult
import com.seemless.core.stats.PlaybackSessionTracker
import com.seemless.loopengine.ByteArrayInput
import com.seemless.loopengine.LOOP_ALGORITHM_VERSION
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Base64
import kotlin.random.Random

class ShuffleEngineTest {
    private val items = (1L..200L).map { ShuffleItem(it, "Artist ${it % 20}", "Album ${it % 40}") }

    @Test
    fun producesCompleteUniquePermutation() {
        val e = ShuffleEngine(Random(1))
        for (mode in ShuffleMode.entries) {
            val out = e.shuffle(items + items.take(10), ShuffleSettings(mode = mode))
            assertEquals(200, out.size)
            assertEquals(items.map { it.id }.toSet(), out.map { it.id }.toSet())
        }
    }

    @Test
    fun isActuallyRandomised() {
        val a = ShuffleEngine(Random(1)).shuffle(items, ShuffleSettings(mode = ShuffleMode.STANDARD))
        val b = ShuffleEngine(Random(2)).shuffle(items, ShuffleSettings(mode = ShuffleMode.STANDARD))
        assertFalse(a == b)
        assertFalse(a.map { it.id } == items.map { it.id })
    }

    @Test
    fun startsWithChosenTrack() {
        val out = ShuffleEngine(Random(3)).shuffle(items, ShuffleSettings(), first = 77)
        assertEquals(77L, out.first().id)
        assertEquals(200, out.size)
    }

    @Test
    fun skippedTracksTendToComeLaterButAreNeverExcluded() {
        val skipped = (1L..20L).toSet()
        val withSkips = items.map { if (it.id in skipped) it.copy(skipCount = 15, playCount = 1) else it }
        val settings = ShuffleSettings(skipAware = true, skipBiasStrength = 1f, diversityStrength = 0f, deprioritizeRecent = false)
        var meanSkipped = 0.0
        var meanOthers = 0.0
        var firstPositions = 0
        repeat(200) { run ->
            val out = ShuffleEngine(Random(run)).shuffle(withSkips, settings)
            assertEquals(200, out.size) // never excluded
            val pos = out.withIndex().associate { it.value.id to it.index }
            meanSkipped += skipped.sumOf { pos[it]!! }.toDouble() / skipped.size
            meanOthers += (21L..200L).sumOf { pos[it]!! }.toDouble() / 180
            if (out.take(20).any { it.id in skipped }) firstPositions++
        }
        meanSkipped /= 200; meanOthers /= 200
        assertTrue("skipped mean $meanSkipped vs others $meanOthers", meanSkipped > meanOthers + 40)
        // still a shuffle: skipped tracks are not simply sorted to the very end
        assertTrue("skipped tracks should still sometimes appear early ($firstPositions)", firstPositions > 0)
    }

    @Test
    fun disablingSkipAwarenessRemovesBias() {
        val e = ShuffleEngine()
        val item = ShuffleItem(1, null, null, skipCount = 50)
        assertEquals(1.0, e.weightOf(item, ShuffleSettings(skipAware = false, deprioritizeRecent = false), 0), 1e-9)
        assertTrue(e.weightOf(item, ShuffleSettings(skipAware = true, skipBiasStrength = 1f), 0) < 0.1)
        assertTrue(e.weightOf(item, ShuffleSettings(skipAware = true, skipBiasStrength = 1f), 0) >= ShuffleEngine.MIN_WEIGHT)
        // strength scales the effect
        assertTrue(e.weightOf(item, ShuffleSettings(skipBiasStrength = 0.2f), 0) > e.weightOf(item, ShuffleSettings(skipBiasStrength = 0.9f), 0))
    }

    @Test
    fun diversityAvoidsSameArtistBackToBack() {
        val clustered = (1L..60L).map { ShuffleItem(it, "A${it % 3}", "X${it % 3}") }
        val out = ShuffleEngine(Random(9)).shuffle(clustered, ShuffleSettings(mode = ShuffleMode.SMART, diversityStrength = 1f, skipAware = false))
        val repeats = out.zipWithNext().count { it.first.artist == it.second.artist }
        assertTrue("repeats=$repeats", repeats <= 2)
    }

    @Test
    fun recentlyPlayedIsDeprioritised() {
        val now = 1_000_000_000L
        val e = ShuffleEngine()
        val recent = ShuffleItem(1, null, null, lastPlayedAt = now - 60_000)
        val old = ShuffleItem(2, null, null, lastPlayedAt = now - 7 * 86_400_000L)
        assertTrue(e.weightOf(recent, ShuffleSettings(), now) < e.weightOf(old, ShuffleSettings(), now))
    }

    @Test
    fun reshuffleKeepsCurrentTrack() {
        val e = ShuffleEngine(Random(4))
        val out = e.reshuffleUpcoming(items[5], items, ShuffleSettings())
        assertEquals(items[5].id, out.first().id)
        assertEquals(200, out.size)
    }
}

class PlaybackSessionTrackerTest {
    private var now = 0L
    private val tracker = PlaybackSessionTracker { now }

    @Test
    fun userNextEarlyIsSkip() {
        tracker.onTrackStarted(1, 200_000, playing = true)
        now += 19_000
        val ev = tracker.close(EndReason.USER_NEXT)!!
        assertTrue(ev.skipped)
        assertFalse(ev.completed)
        assertEquals(19_000, ev.listenedMs)
        // at or after 20 seconds Next is not a skip
        tracker.onTrackStarted(2, 200_000, playing = true)
        now += 20_000
        assertFalse(tracker.close(EndReason.USER_NEXT)!!.skipped)
    }

    @Test
    fun naturalCompletionIsNotSkip() {
        tracker.onTrackStarted(1, 200_000, playing = true)
        now += 200_000
        val ev = tracker.close(EndReason.COMPLETED)!!
        assertFalse(ev.skipped)
        assertTrue(ev.completed && ev.meaningful)
    }

    @Test
    fun pauseAndInterruptionsAreNotSkipsAndAreExcludedFromListenTime() {
        tracker.onTrackStarted(1, 200_000, playing = true)
        now += 10_000
        tracker.onPlayingChanged(false)
        now += 600_000 // long pause
        tracker.onPlayingChanged(true)
        now += 5_000
        val ev = tracker.close(EndReason.STOPPED)!!
        assertFalse(ev.skipped)
        assertEquals(15_000, ev.listenedMs)
    }

    @Test
    fun duplicateCallbacksCountOnce() {
        tracker.onTrackStarted(1, 200_000, playing = true)
        now += 5_000
        assertNotNull(tracker.close(EndReason.USER_NEXT))
        assertNull(tracker.close(EndReason.USER_NEXT))
        assertNull(tracker.close(EndReason.COMPLETED))
    }

    @Test
    fun startingNextTrackClosesPreviousWithReason() {
        tracker.onTrackStarted(1, 200_000, playing = true)
        now += 3_000
        val ev = tracker.onTrackStarted(2, 100_000, playing = true, previousEndReason = EndReason.USER_NEXT)!!
        assertEquals(1L, ev.trackId)
        assertTrue(ev.skipped)
        assertEquals(2L, tracker.currentTrackId)
    }

    @Test
    fun previousAndManualSelectionAreNotSkips() {
        for (r in listOf(EndReason.USER_PREVIOUS, EndReason.USER_SELECTED)) {
            tracker.onTrackStarted(1, 200_000, playing = true)
            now += 3_000
            assertFalse(tracker.close(r)!!.skipped)
        }
    }

    @Test
    fun loopedTrackIsNotSkippedWhenAdvancing() {
        tracker.onTrackStarted(1, 120_000, playing = true)
        now += 30 * 60_000 // looped for 30 minutes
        val ev = tracker.close(EndReason.USER_NEXT)!!
        assertFalse(ev.skipped)
        assertTrue(ev.completed)
    }
}

class ListeningPatternTest {
    private val zone = ZoneId.of("UTC")
    private fun at(day: Int, hour: Int) = LocalDateTime.of(2026, 1, 1, hour, 0).plusDays(day.toLong()).toInstant(ZoneOffset.UTC).toEpochMilli()

    @Test
    fun coldStartReportsInsufficientData() {
        val r = ListeningPatternAnalyzer(zone).analyze(List(5) { HistoryEntry(it.toLong(), at(it, 8), 120_000, true, false) })
        assertTrue(r is PatternResult.InsufficientData)
        assertEquals(5, (r as PatternResult.InsufficientData).meaningfulListens)
    }

    @Test
    fun detectsLateNightHabit() {
        val h = ArrayList<HistoryEntry>()
        for (d in 0 until 14) {
            for (t in 1L..4L) h += HistoryEntry(t, at(d, 23), 180_000, true, false)      // night tracks
            for (t in 10L..14L) h += HistoryEntry(t, at(d, 13), 180_000, true, false)    // afternoon tracks
        }
        val now = at(15, 12)
        val r = ListeningPatternAnalyzer(zone).analyze(h, now) as PatternResult.Ready
        val night = r.sections.first { it.key == "part:LATE_NIGHT" }
        assertEquals(setOf(1L, 2L, 3L, 4L), night.trackIds.toSet())
        val afternoon = r.sections.first { it.key == "part:AFTERNOON" }
        assertTrue(afternoon.trackIds.none { it in 1L..4L })
        assertTrue(r.sections.none { it.key == "part:MORNING" })
    }

    @Test
    fun singleDayBingeIsNotAHabit() {
        val h = ArrayList<HistoryEntry>()
        repeat(40) { h += HistoryEntry((it % 5).toLong(), at(0, 23) + it * 60_000L, 180_000, true, false) }
        val r = ListeningPatternAnalyzer(zone).analyze(h, at(1, 0))
        assertTrue(r is PatternResult.Ready && r.sections.isEmpty())
    }

    @Test
    fun skipsDoNotBuildPatterns() {
        val h = ArrayList<HistoryEntry>()
        for (d in 0 until 10) for (t in 1L..5L) h += HistoryEntry(t, at(d, 8), 2_000, false, true)
        for (d in 0 until 10) for (t in 6L..8L) h += HistoryEntry(t, at(d, 14), 200_000, true, false)
        val r = ListeningPatternAnalyzer(zone).analyze(h, at(11, 0)) as PatternResult.Ready
        assertTrue(r.sections.none { it.key == "part:MORNING" })
    }
}

class LyricsTest {
    @Test
    fun parsesLrcWithMultipleTagsOffsetAndMetadata() {
        val lrc = "\uFEFF[ti:Song]\r\n[ar:Someone]\r\n[offset:500]\r\n[00:12.00][01:02.5]Chorus line\r\n[00:05.123]First <00:05.50>word\r\n[00:20]Third\r\nnot a lyric"
        val doc = LrcParser.parse(lrc)
        assertTrue(doc.synced)
        assertEquals("Song", doc.metadata["ti"])
        assertEquals(listOf(4623L, 11500L, 19500L, 62000L), doc.lines.map { it.timeMs })
        assertEquals("First word", doc.lines[0].text)
        assertEquals(-1, doc.indexAt(1000))
        assertEquals(0, doc.indexAt(5000))
        assertEquals(1, doc.indexAt(15_000))
        assertEquals(3, doc.indexAt(999_999))
    }

    @Test
    fun hoursAndThreeDigitMillis() {
        val doc = LrcParser.parse("[01:02:03.456]x")
        assertEquals(3_723_456L, doc.lines[0].timeMs)
    }

    @Test
    fun plainTextFallback() {
        val doc = LrcParser.parse("Line one\n\n\nLine two")
        assertFalse(doc.synced)
        assertEquals(LyricsSourceType.EXTERNAL_TXT, doc.source)
        assertEquals(listOf("Line one", "", "Line two"), doc.lines.map { it.text })
    }

    @Test
    fun arabicIsDetectedAsRtlAndPreserved() {
        val doc = LrcParser.parse("[00:01.00]يا ليل يا عين\n[00:04.00]قلبي معك")
        assertTrue(doc.isRtl)
        assertEquals("يا ليل يا عين", doc.lines[0].text)
        assertFalse(Bidi.isPredominantlyRtl("Hello يا"))
        assertTrue(LrcParser.parse("[00:01.00]日本語の歌詞 🎵").lines[0].text.contains("🎵"))
    }

    @Test
    fun decodesSylt() {
        val out = ByteArrayOutputStream()
        out.write(3) // UTF-8
        out.write("eng".toByteArray())
        out.write(2) // ms
        out.write(1) // lyrics
        out.write(0) // empty descriptor
        fun entry(t: String, ms: Int) { out.write(t.toByteArray()); out.write(0); out.write(ByteBuffer.allocate(4).putInt(ms).array()) }
        entry("مرحبا", 1000); entry("World", 2500)
        val doc = SyltDecoder.decode(out.toByteArray())!!
        assertEquals(listOf(1000L, 2500L), doc.lines.map { it.timeMs })
        assertEquals("مرحبا", doc.lines[0].text)
    }

    @Test
    fun sourcePriority() {
        val all = LyricsSourceType.entries
        assertEquals(LyricsSourceType.EXTERNAL_LRC, LyricsPriority.choose(all, null))
        assertEquals(LyricsSourceType.EXTERNAL_TXT, LyricsPriority.choose(all, LyricsSourceType.EXTERNAL_TXT))
        assertEquals(LyricsSourceType.EMBEDDED_PLAIN, LyricsPriority.choose(listOf(LyricsSourceType.EMBEDDED_PLAIN, LyricsSourceType.EXTERNAL_TXT), LyricsSourceType.EXTERNAL_LRC))
        assertNull(LyricsPriority.choose(emptyList(), null))
    }
}

object TagFixtures {
    fun syncsafe(n: Int) = byteArrayOf(((n shr 21) and 0x7f).toByte(), ((n shr 14) and 0x7f).toByte(), ((n shr 7) and 0x7f).toByte(), (n and 0x7f).toByte())

    fun id3v24(frames: List<Pair<String, ByteArray>>): ByteArray {
        val body = ByteArrayOutputStream()
        for ((id, data) in frames) { body.write(id.toByteArray()); body.write(syncsafe(data.size)); body.write(byteArrayOf(0, 0)); body.write(data) }
        val b = body.toByteArray()
        return byteArrayOf('I'.code.toByte(), 'D'.code.toByte(), '3'.code.toByte(), 4, 0, 0) + syncsafe(b.size) + b
    }

    fun id3v23(frames: List<Pair<String, ByteArray>>): ByteArray {
        val body = ByteArrayOutputStream()
        for ((id, data) in frames) { body.write(id.toByteArray()); body.write(ByteBuffer.allocate(4).putInt(data.size).array()); body.write(byteArrayOf(0, 0)); body.write(data) }
        val b = body.toByteArray()
        return byteArrayOf('I'.code.toByte(), 'D'.code.toByte(), '3'.code.toByte(), 3, 0, 0) + syncsafe(b.size) + b
    }

    fun text(s: String, enc: Int = 3): ByteArray = byteArrayOf(enc.toByte()) + when (enc) {
        1 -> byteArrayOf(0xFF.toByte(), 0xFE.toByte()) + s.toByteArray(Charsets.UTF_16LE)
        0 -> s.toByteArray(Charsets.ISO_8859_1)
        else -> s.toByteArray(Charsets.UTF_8)
    }

    fun vorbisComment(fields: List<String>): ByteArray {
        val bb = ByteArrayOutputStream()
        fun le(n: Int) = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(n).array()
        val vendor = "test".toByteArray()
        bb.write(le(vendor.size)); bb.write(vendor); bb.write(le(fields.size))
        for (f in fields) { val b = f.toByteArray(); bb.write(le(b.size)); bb.write(b) }
        return bb.toByteArray()
    }

    fun flacPictureBlock(data: ByteArray): ByteArray {
        val bb = ByteBuffer.allocate(32 + 10 + data.size)
        bb.putInt(3); bb.putInt(10); bb.put("image/jpeg".toByteArray()); bb.putInt(0); bb.putInt(1); bb.putInt(1); bb.putInt(24); bb.putInt(0)
        bb.putInt(data.size); bb.put(data)
        return bb.array()
    }

    fun flac(comments: List<String>, picture: ByteArray?): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("fLaC".toByteArray())
        val si = ByteArray(34)
        // 96000 Hz, 2 ch, 24 bit, 960000 samples
        val sr = 96000; val ch = 2 - 1; val bps = 24 - 1; val total = 960000L
        si[10] = (sr shr 12).toByte(); si[11] = (sr shr 4).toByte()
        si[12] = (((sr and 0xf) shl 4) or (ch shl 1) or (bps shr 4)).toByte()
        si[13] = (((bps and 0xf) shl 4) or ((total shr 32).toInt() and 0xf)).toByte()
        ByteBuffer.wrap(si, 14, 4).putInt(total.toInt())
        fun block(type: Int, last: Boolean, d: ByteArray) {
            out.write((if (last) 0x80 else 0) or type); out.write(d.size shr 16); out.write(d.size shr 8); out.write(d.size)
            out.write(d)
        }
        block(0, false, si)
        block(4, picture == null, vorbisComment(comments))
        if (picture != null) block(6, true, flacPictureBlock(picture))
        out.write(ByteArray(64))
        return out.toByteArray()
    }

    /** Packs packets into Ogg pages, splitting packets across pages when long. */
    fun ogg(packets: List<ByteArray>, maxSegmentsPerPage: Int = 8): ByteArray {
        val out = ByteArrayOutputStream()
        var seq = 0
        val pending = ArrayList<Pair<ByteArray, Boolean>>() // segment bytes, ends packet
        for (p in packets) {
            var off = 0
            while (true) {
                val n = minOf(255, p.size - off)
                pending += p.copyOfRange(off, off + n) to (n < 255)
                off += n
                if (n < 255) break
            }
        }
        var i = 0
        var continued = false
        while (i < pending.size) {
            val segs = pending.subList(i, minOf(pending.size, i + maxSegmentsPerPage))
            val hdr = ByteBuffer.allocate(27 + segs.size).order(ByteOrder.LITTLE_ENDIAN)
            hdr.put("OggS".toByteArray()); hdr.put(0); hdr.put((if (continued) 1 else 0).toByte()); hdr.putLong(0); hdr.putInt(1234); hdr.putInt(seq++); hdr.putInt(0)
            hdr.put(segs.size.toByte())
            for ((s, _) in segs) hdr.put(s.size.toByte())
            out.write(hdr.array())
            for ((s, _) in segs) out.write(s)
            continued = !segs.last().second
            i += segs.size
        }
        return out.toByteArray()
    }

    fun atom(type: String, body: ByteArray): ByteArray = ByteBuffer.allocate(8 + body.size).putInt(8 + body.size).put(type.toByteArray(Charsets.ISO_8859_1)).put(body).array()
    fun dataAtom(type: Int, payload: ByteArray) = atom("data", ByteBuffer.allocate(8).putInt(type).putInt(0).array() + payload)
}

class TagReaderTest {
    @Test
    fun id3v24Utf8AndLyrics() {
        val uslt = byteArrayOf(3) + "eng".toByteArray() + byteArrayOf(0) + "[00:01.00]أهلا\n[00:03.00]Second".toByteArray()
        val tag = TagFixtures.id3v24(listOf(
            "TIT2" to TagFixtures.text("Ünïcödé — عنوان"), "TPE1" to TagFixtures.text("Artist"), "TALB" to TagFixtures.text("Album"),
            "TPE2" to TagFixtures.text("Various"), "TRCK" to TagFixtures.text("3/12"), "TPOS" to TagFixtures.text("2/2"),
            "TDRC" to TagFixtures.text("2019-05-01"), "TCON" to TagFixtures.text("(17)"), "TCOM" to TagFixtures.text("Composer"),
            "USLT" to uslt, "APIC" to (byteArrayOf(0) + "image/png".toByteArray() + byteArrayOf(0, 3, 0) + byteArrayOf(1, 2, 3, 4)),
        ))
        val file = tag + ByteArray(256)
        val t = TagReader.read(ByteArrayInput(file))
        assertEquals("Ünïcödé — عنوان", t.title)
        assertEquals("Artist", t.artist); assertEquals("Album", t.album); assertEquals("Various", t.albumArtist)
        assertEquals(3, t.trackNumber); assertEquals(2, t.discNumber); assertEquals(2019, t.year)
        assertEquals("Rock", t.genre); assertEquals("Composer", t.composer)
        assertTrue(t.hasPicture); assertNull(t.picture)
        assertEquals(1, t.lyrics.size)
        assertTrue(t.lyrics[0].synced)
        assertEquals(LyricsSourceType.EMBEDDED_SYNCED, t.lyrics[0].source)
        val withPic = TagReader.read(ByteArrayInput(file), includePicture = true)
        assertEquals("image/png", withPic.picture!!.mimeType)
        assertTrue(withPic.picture!!.data.contentEquals(byteArrayOf(1, 2, 3, 4)))
    }

    @Test
    fun replayGainTagsFromId3AndVorbis() {
        fun txxx(desc: String, v: String) = byteArrayOf(3) + desc.toByteArray() + byteArrayOf(0) + v.toByteArray()
        val tag = TagFixtures.id3v24(listOf("TIT2" to TagFixtures.text("RG"), "TXXX" to txxx("replaygain_track_gain", "-6.48 dB"), "TXXX" to txxx("REPLAYGAIN_ALBUM_GAIN", "+1,25 dB"), "TXXX" to txxx("REPLAYGAIN_TRACK_PEAK", "0.988")))
        val t = TagReader.read(ByteArrayInput(tag + ByteArray(64))).replayGain!!
        assertEquals(-6.48, t.trackGainDb!!, 1e-9); assertEquals(1.25, t.albumGainDb!!, 1e-9); assertEquals(0.988, t.trackPeak!!, 1e-9); assertNull(t.albumPeak)
        val f = TagFixtures.flac(listOf("TITLE=x", "REPLAYGAIN_ALBUM_GAIN=-3.10 dB", "REPLAYGAIN_ALBUM_PEAK=1.02"), null)
        val v = TagReader.read(ByteArrayInput(f)).replayGain!!
        assertNull(v.trackGainDb); assertEquals(-3.10, v.albumGainDb!!, 1e-9); assertEquals(1.02, v.albumPeak!!, 1e-9)
        assertNull(TagReader.read(ByteArrayInput(TagFixtures.flac(listOf("TITLE=none"), null))).replayGain)
    }

    @Test
    fun id3v23Utf16() {
        val tag = TagFixtures.id3v23(listOf("TIT2" to TagFixtures.text("Title UTF16 ñ", enc = 1), "TYER" to TagFixtures.text("1999", 0)))
        val t = TagReader.read(ByteArrayInput(tag + ByteArray(32)))
        assertEquals("Title UTF16 ñ", t.title)
        assertEquals(1999, t.year)
    }

    @Test
    fun id3v1Fallback() {
        val v1 = ByteArray(128)
        "TAG".toByteArray().copyInto(v1)
        "Old Title".toByteArray().copyInto(v1, 3)
        "Old Artist".toByteArray().copyInto(v1, 33)
        v1[126] = 7; v1[127] = 8
        val t = TagReader.read(ByteArrayInput(ByteArray(500) { 0x11 } + v1))
        assertEquals("Old Title", t.title)
        assertEquals(7, t.trackNumber)
        assertEquals("Jazz", t.genre)
    }

    @Test
    fun flacStreamInfoCommentsAndPicture() {
        val f = TagFixtures.flac(listOf("TITLE=Flac Song", "ARTIST=Band", "ALBUMARTIST=Band", "TRACKNUMBER=5", "DATE=2021", "LYRICS=Plain line\nAnother", "GENRE=Ambient"), byteArrayOf(9, 9, 9))
        val t = TagReader.read(ByteArrayInput(f), includePicture = true)
        assertEquals("Flac Song", t.title); assertEquals(5, t.trackNumber); assertEquals(2021, t.year)
        assertEquals(96000, t.tech!!.sampleRate); assertEquals(24, t.tech!!.bitsPerSample); assertEquals(2, t.tech!!.channels)
        assertEquals(960000L, t.tech!!.totalSamples)
        assertFalse(t.lyrics[0].synced)
        assertTrue(t.picture!!.data.contentEquals(byteArrayOf(9, 9, 9)))
    }

    @Test
    fun flacWithLeadingId3() {
        val f = TagFixtures.id3v24(listOf("TIT2" to TagFixtures.text("From ID3"))) + TagFixtures.flac(listOf("TITLE=From Vorbis", "ARTIST=X"), null)
        val t = TagReader.read(ByteArrayInput(f))
        assertEquals("From ID3", t.title)
        assertEquals("X", t.artist)
        assertEquals(96000, t.tech!!.sampleRate)
    }

    @Test
    fun oggVorbisCommentsSpanningPagesWithPicture() {
        val id = ByteBuffer.allocate(30).order(ByteOrder.LITTLE_ENDIAN)
        id.put(1); id.put("vorbis".toByteArray()); id.putInt(0); id.put(2); id.putInt(44100)
        val pic = Base64.getEncoder().encodeToString(TagFixtures.flacPictureBlock(ByteArray(3000) { 7 }))
        val comments = byteArrayOf(3) + "vorbis".toByteArray() + TagFixtures.vorbisComment(listOf("TITLE=Ogg Title", "METADATA_BLOCK_PICTURE=$pic", "ARTIST=Ogg Artist", "LYRICS=[00:02.00]Synced in ogg")) + byteArrayOf(1)
        val file = TagFixtures.ogg(listOf(id.array(), comments, ByteArray(100)))
        val t = TagReader.read(ByteArrayInput(file))
        assertEquals("Ogg Title", t.title)
        assertEquals("Ogg Artist", t.artist)
        assertTrue(t.hasPicture)
        assertEquals(44100, t.tech!!.sampleRate); assertEquals("Vorbis", t.tech!!.codec)
        assertTrue(t.lyrics.first().synced)
        val withPic = TagReader.read(ByteArrayInput(file), includePicture = true)
        assertEquals(3000, withPic.picture!!.data.size)
    }

    @Test
    fun opusTags() {
        val head = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN)
        head.put("OpusHead".toByteArray()); head.put(1); head.put(2); head.putShort(312); head.putInt(44100); head.putShort(0); head.put(0)
        val tags = "OpusTags".toByteArray() + TagFixtures.vorbisComment(listOf("title=Opus Song"))
        val t = TagReader.read(ByteArrayInput(TagFixtures.ogg(listOf(head.array(), tags))))
        assertEquals("Opus Song", t.title)
        assertEquals("Opus", t.tech!!.codec)
        assertEquals(48000, t.tech!!.sampleRate)
    }

    @Test
    fun mp4Atoms() {
        val ilst = TagFixtures.atom("ilst",
            TagFixtures.atom("©nam", TagFixtures.dataAtom(1, "M4A Title".toByteArray())) +
                TagFixtures.atom("©ART", TagFixtures.dataAtom(1, "M4A Artist".toByteArray())) +
                TagFixtures.atom("trkn", TagFixtures.dataAtom(0, byteArrayOf(0, 0, 0, 4, 0, 10, 0, 0))) +
                TagFixtures.atom("©lyr", TagFixtures.dataAtom(1, "Lyric line".toByteArray())) +
                TagFixtures.atom("covr", TagFixtures.dataAtom(13, byteArrayOf(5, 5))))
        val meta = TagFixtures.atom("meta", ByteArray(4) + ilst)
        val moov = TagFixtures.atom("moov", TagFixtures.atom("udta", meta))
        val ftyp = TagFixtures.atom("ftyp", "M4A ".toByteArray() + ByteArray(4))
        val t = TagReader.read(ByteArrayInput(ftyp + moov), includePicture = true)
        assertEquals("M4A Title", t.title); assertEquals("M4A Artist", t.artist); assertEquals(4, t.trackNumber)
        assertEquals("Lyric line", t.lyrics.first().lines.first().text)
        assertTrue(t.picture!!.data.contentEquals(byteArrayOf(5, 5)))
    }

    @Test
    fun corruptDataNeverThrows() {
        val r = Random(5)
        repeat(300) {
            val junk = ByteArray(r.nextInt(0, 2000)) { r.nextInt().toByte() }
            val prefix = listOf("ID3", "fLaC", "OggS", "RIFF", "FORM", "\u0000\u0000\u0000 ftyp").random(r).toByteArray(Charsets.ISO_8859_1)
            TagReader.read(ByteArrayInput(prefix + junk), includePicture = true)
        }
    }
}

class IdentityTest {
    @Test
    fun quickHashChangesWithContentAndIgnoresNothingSampled() {
        val a = ByteArray(1_000_000) { (it % 251).toByte() }
        val b = a.copyOf().also { it[500_000] = 99 } // middle sample changed
        val c = a.copyOf().also { it[300_000] = 99 } // unsampled region changed
        assertEquals(FileIdentity.quickHash(ByteArrayInput(a)), FileIdentity.quickHash(ByteArrayInput(a.copyOf())))
        assertFalse(FileIdentity.quickHash(ByteArrayInput(a)) == FileIdentity.quickHash(ByteArrayInput(b)))
        // documented limitation: edits outside sampled windows with identical size are not detected
        assertEquals(FileIdentity.quickHash(ByteArrayInput(a)), FileIdentity.quickHash(ByteArrayInput(c)))
    }

    @Test
    fun matcher() {
        val s = StoredIdentity("content://a", 100, 5, "h1")
        var hashed = 0
        assertEquals(IdentityMatch.SAME, IdentityMatcher.compare(s, "content://a", 100, 5) { hashed++; "x" })
        assertEquals(0, hashed) // cheap path, no hashing
        assertEquals(IdentityMatch.SAME, IdentityMatcher.compare(s, "content://a", 100, 9) { "h1" })
        assertEquals(IdentityMatch.MODIFIED, IdentityMatcher.compare(s, "content://a", 120, 9) { "h2" })
        assertEquals(IdentityMatch.MOVED, IdentityMatcher.compare(s, "content://b", 100, 7) { "h1" })
        assertEquals(IdentityMatch.DIFFERENT, IdentityMatcher.compare(s, "content://b", 101, 7) { "h1" })
        assertEquals(IdentityMatch.DIFFERENT, IdentityMatcher.compare(s, "content://b", 100, 7) { "zz" })
    }

    @Test
    fun loopValidityAndPriority() {
        assertTrue(LoopValidity.stillValid(200_000, 200_020, 0.97, 0.93))
        assertFalse(LoopValidity.stillValid(200_000, 210_000, 0.97, 0.93))
        assertFalse(LoopValidity.stillValid(200_000, 200_000, 0.97, 0.40))
        assertFalse(LoopSelectionType.mayReplace(LoopSelectionType.MANUAL, LoopSelectionType.AUTO_DEFAULT, userInitiated = false))
        assertFalse(LoopSelectionType.mayReplace(LoopSelectionType.AUTO_SELECTED, LoopSelectionType.AUTO_DEFAULT, userInitiated = false))
        assertTrue(LoopSelectionType.mayReplace(LoopSelectionType.MANUAL, LoopSelectionType.AUTO_SELECTED, userInitiated = true))
        assertTrue(LoopSelectionType.mayReplace(null, LoopSelectionType.AUTO_DEFAULT, userInitiated = false))
    }
}

class ScanPolicyTest {
    @Test
    fun defaultScanSkipsValidAnalysis() {
        val v = LOOP_ALGORITHM_VERSION
        val states = listOf(
            TrackAnalysisState(1, AnalysisStatus.COMPLETED, v),
            TrackAnalysisState(2, AnalysisStatus.NO_LOOP, v),
            TrackAnalysisState(3, AnalysisStatus.NOT_ANALYZED, null),
            TrackAnalysisState(4, AnalysisStatus.FAILED, v),
            TrackAnalysisState(5, AnalysisStatus.COMPLETED, v, fileChanged = true),
            TrackAnalysisState(6, AnalysisStatus.COMPLETED, v - 1),
            TrackAnalysisState(7, AnalysisStatus.NEEDS_REANALYSIS, v),
            TrackAnalysisState(3, AnalysisStatus.NOT_ANALYZED, null),
        )
        assertEquals(listOf(3L, 4L, 5L, 6L, 7L), ScanPlanner.plan(states, ScanMode.MISSING_ONLY))
        assertEquals(listOf(1L, 2L, 3L, 4L, 5L, 6L, 7L), ScanPlanner.plan(states, ScanMode.REANALYZE_ALL))
    }

    @Test
    fun countsAndEstimate() {
        val c = ScanCounts(total = 100, waiting = 60, analyzing = 1, completed = 30, noLoop = 5, failed = 4)
        assertEquals(39, c.done)
        assertEquals(0.39f, c.progress, 1e-6f)
        assertEquals(61_000L, c.estimateRemainingMs(1000))
        assertNull(ScanCounts(10, 9, 1, 0, 0, 0).estimateRemainingMs(1000))
    }

    @Test
    fun throttleRespectsBatteryPlaybackAndPreferences() {
        val base = DeviceConditions(80, charging = false, powerSaveMode = false, musicPlaying = false, appInForeground = true, cpuCores = 8)
        assertTrue(AnalysisThrottle.decide(base.copy(batteryPercent = 10), ScanPreferences()) is ThrottleDecision.Defer)
        assertTrue(AnalysisThrottle.decide(base.copy(batteryPercent = 10, charging = true), ScanPreferences()) is ThrottleDecision.Run)
        assertTrue(AnalysisThrottle.decide(base.copy(powerSaveMode = true), ScanPreferences()) is ThrottleDecision.Defer)
        assertTrue(AnalysisThrottle.decide(base, ScanPreferences(onlyWhileCharging = true)) is ThrottleDecision.Defer)
        assertTrue(AnalysisThrottle.decide(base.copy(musicPlaying = true), ScanPreferences(pauseDuringPlayback = true)) is ThrottleDecision.Defer)
        assertTrue(AnalysisThrottle.decide(base.copy(musicPlaying = true), ScanPreferences(), userInitiated = false) is ThrottleDecision.Defer)
        val playing = AnalysisThrottle.decide(base.copy(musicPlaying = true), ScanPreferences(pauseDuringPlayback = false)) as ThrottleDecision.Run
        assertEquals(1, playing.workers)
        assertTrue(playing.lowPriority)
        val fast = AnalysisThrottle.decide(base.copy(charging = true), ScanPreferences(mode = com.seemless.core.scan.ScanPerformanceMode.FAST_WHEN_CHARGING)) as ThrottleDecision.Run
        assertEquals(2, fast.workers)
        assertTrue(AnalysisThrottle.decide(base.copy(appInForeground = false), ScanPreferences(allowBackground = false)) is ThrottleDecision.Defer)
    }
}
