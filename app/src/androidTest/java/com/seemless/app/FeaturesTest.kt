package com.seemless.app

import android.content.ComponentName
import android.net.Uri
import androidx.media3.common.Player
import androidx.media3.session.MediaBrowser
import androidx.media3.session.SessionToken
import androidx.room.Room
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.library.MetadataExtractor
import com.seemless.app.loop.LoopRepository
import com.seemless.app.playback.PlaybackService
import com.seemless.app.playback.engine.ContentInput
import com.seemless.app.playback.engine.PcmSources
import com.seemless.app.portable.ExportScope
import com.seemless.app.portable.LoopPortability
import com.seemless.app.recap.RecapRepository
import com.seemless.app.scrobble.ScrobbleRepository
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.metadata.TagReader
import com.seemless.core.portable.ImportAction
import com.seemless.core.portable.ImportMatch
import com.seemless.core.recap.ListenRecord
import com.seemless.core.recap.RecapPeriod
import com.seemless.loopengine.LoudnessMeter
import com.seemless.loopengine.LoudnessNormalization
import com.seemless.loopengine.LoopAnalysisOutcome
import com.seemless.loopengine.LoopAnalyzer
import com.seemless.loopengine.readRegion
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.net.ServerSocket
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.math.abs

/**
 * Seemless 1.1 features on a real Android system: ALAC through the production decoder,
 * normalisation, export/import, unloopable tracks, loopable-only shuffle, recaps and achievements,
 * Last.fm and ListenBrainz against a local server, Android Auto browsing and background playback.
 */
@RunWith(AndroidJUnit4::class)
class FeaturesTest {
    private val ctx = Fixtures.targetContext
    private val app get() = ctx.applicationContext as SeemlessApp

    // ------------------------------------------------------------------ ALAC

    @Test
    fun alacPlaysThroughTheProductionDecoderBitExactly() = runBlocking {
        val m4a = Fixtures.uri("song_alac.m4a")
        assertEquals(PcmSources.Path.ALAC, PcmSources.pathFor(ctx, m4a))
        // an AAC file in the same container is not taken for ALAC
        assertEquals(PcmSources.Path.MEDIA_CODEC, PcmSources.pathFor(ctx, Fixtures.uri("song.m4a")))
        val alac = PcmSources.open(ctx, m4a)
        val wav = PcmSources.open(ctx, Fixtures.uri("song.wav"))
        assertEquals(wav.totalFrames, alac.totalFrames)
        val a = alac.readRegion(0, alac.totalFrames.toInt()); val b = wav.readRegion(0, wav.totalFrames.toInt())
        var max = 0f; for (i in a.indices) max = maxOf(max, abs(a[i] - b[i]))
        assertEquals("lossless", 0f, max, 0f)
        for (f in listOf(1L, 44_099L, 1_000_000L, alac.totalFrames - 10)) {
            assertTrue("seek to $f", alac.readRegion(f, 8).contentEquals(wav.readRegion(f, 8)))
        }
        alac.close(); wav.close()
        // metadata, duration, artwork and lyrics as the library scanner sees them
        val meta = MetadataExtractor(ctx).extract(m4a, null)
        assertTrue(meta.playable); assertEquals("ALAC", meta.codec); assertEquals((wav.totalFrames * 1000 / wav.sampleRate).toDouble(), meta.durationMs.toDouble(), 30.0)
        val tags = ContentInput.open(ctx, m4a).use { TagReader.read(it, includePicture = true) }
        assertEquals("Fixture ALAC Song", tags.title); assertEquals("Seemless Tests", tags.artist); assertEquals("ALAC Album", tags.album)
        assertNotNull("embedded artwork", tags.picture); assertTrue("embedded lyrics", tags.lyrics.isNotEmpty())
        // the other variants
        for ((name, rate, ch) in listOf(Triple("song_alac_24_96.m4a", 96_000, 2), Triple("song_alac_mono.m4a", 22_050, 1), Triple("song_alac_51.m4a", 48_000, 6))) {
            val s = PcmSources.open(ctx, Fixtures.uri(name))
            assertEquals(name, rate, s.sampleRate); assertEquals(name, ch, s.channels)
            val n = s.readRegion(0, s.totalFrames.toInt()).size / ch
            assertEquals(name, s.totalFrames, n.toLong())
            s.close()
        }
        val t0 = System.currentTimeMillis()
        PcmSources.open(ctx, Fixtures.uri("song_alac_long.m4a")).use { s -> val buf = FloatArray(8192 * 2); while (s.read(buf, 8192) > 0) Unit }
        Fixtures.perf("ALAC 190 s 16-bit stereo full decode: ${System.currentTimeMillis() - t0} ms")
        Unit
    }

    @Test
    fun alacSongGetsTheSameLoopAndLoudnessAsItsFlac() {
        val alac = LoopAnalyzer().analyze(PcmSources.factory(ctx, Fixtures.uri("song_alac.m4a")))
        val flac = LoopAnalyzer().analyze(PcmSources.factory(ctx, Fixtures.uri("song.flac")))
        assertEquals(LoopAnalysisOutcome.FOUND, alac.outcome)
        assertEquals(flac.candidates.first().startFrame, alac.candidates.first().startFrame)
        assertEquals(flac.candidates.first().endFrame, alac.candidates.first().endFrame)
        assertEquals(flac.loudness!!.integratedLufs, alac.loudness!!.integratedLufs, 0.05)
    }

    // ------------------------------------------------------------------ normalisation

    @Test
    fun normalisationBringsQuietAndLoudVersionsToTheSameLoudness() {
        val loud = PcmSources.open(ctx, Fixtures.uri("song.flac")).use { LoudnessMeter.measure(it) }
        val quiet = PcmSources.open(ctx, Fixtures.uri("song_quiet.flac")).use { LoudnessMeter.measure(it) }
        assertEquals("the fixture is 10 dB quieter", 10.0, loud.integratedLufs - quiet.integratedLufs, 0.3)
        val gl = LoudnessNormalization.gainDb(loud); val gq = LoudnessNormalization.gainDb(quiet)
        // after the playback gain both play at the target (or as close as their peaks allow)
        val afterLoud = loud.integratedLufs + gl; val afterQuiet = quiet.integratedLufs + gq
        Fixtures.perf("normalisation: loud ${"%.1f".format(loud.integratedLufs)} LUFS gain ${"%.1f".format(gl)} dB, quiet ${"%.1f".format(quiet.integratedLufs)} LUFS gain ${"%.1f".format(gq)} dB")
        assertEquals(afterLoud, afterQuiet, 0.5)
        assertTrue("no clipping: true peak after gain ≤ -1 dBTP", loud.truePeakDb + gl <= -0.99 && quiet.truePeakDb + gq <= -0.99)
    }

    @Test
    fun normalisationGainIsStoredAndUsedForPlayback() = runBlocking {
        val c = app.container
        onMain { c.playback }
        val id = c.db.tracks().insert(Fixtures.trackWithPlainUri("song_quiet.flac", "Quiet"))
        val t = c.db.tracks().byId(id)!!
        c.settings.update { it.copy(normalizationEnabled = true) }
        delay(300)
        val g = c.loudness.measureIfNeeded(t)!!
        assertTrue("quiet track is raised", g > 1.5f)
        assertEquals(g, c.loudness.gainFor(id), 1e-6f)
        assertNotNull(c.db.loudness().forTrack(id))
        c.settings.update { it.copy(normalizationEnabled = false) }
        delay(300)
        assertEquals(1f, c.loudness.gainFor(id), 0f)
        c.settings.update { it.copy(normalizationEnabled = true) }
    }

    // ------------------------------------------------------------------ export / import

    @Test
    fun exportAndImportMoveLoopsAndFlagsToAnotherLibrary() = runBlocking {
        val settings = SettingsRepository(ctx)
        val db1 = Room.inMemoryDatabaseBuilder(ctx, SeemlessDatabase::class.java).build()
        val loops1 = LoopRepository(ctx, db1, settings)
        val id1 = db1.tracks().insert(Fixtures.trackWithPlainUri("song.flac", "Pop"))
        val t1 = db1.tracks().byId(id1)!!
        val manualA = 4L * 44100; val manualB = 54L * 44100
        loops1.saveManual(t1, manualA, manualB, 44100)
        val id2 = db1.tracks().insert(Fixtures.trackWithPlainUri("short.flac", "Short").copy(durationMs = 5_000))
        db1.tracks().setUnloopable(id2, true)
        val zip = File(ctx.cacheDir, "export-test.zip").apply { delete() }
        val n = LoopPortability(ctx, db1, loops1).export(ExportScope.All, Uri.fromFile(zip))
        assertEquals(2, n)
        db1.close()

        // another library: same files under other locations and ids
        val db2 = Room.inMemoryDatabaseBuilder(ctx, SeemlessDatabase::class.java).build()
        val loops2 = LoopRepository(ctx, db2, settings)
        db2.tracks().insert(Fixtures.track("song.mp3", "Unrelated"))
        val p2 = db2.tracks().insert(Fixtures.trackWithPlainUri("song.flac", "Pop").copy(uri = Fixtures.uri("song.flac").toString() + "?moved"))
        val s2 = db2.tracks().insert(Fixtures.trackWithPlainUri("short.flac", "Short").copy(uri = Fixtures.uri("short.flac").toString() + "?moved", durationMs = 5_000))
        val port2 = LoopPortability(ctx, db2, loops2)
        val archive = port2.read(Uri.fromFile(zip))
        val plan = port2.plan(archive, replaceManual = false)
        assertTrue(plan.items.all { it.action == ImportAction.APPLY })
        assertTrue(plan.items.all { it.match == ImportMatch.EXACT })
        val result = port2.apply(plan)
        assertEquals(1, result.applied); assertEquals(1, result.unloopableChanged)
        val r = loops2.resolveForPlayback(db2.tracks().byId(p2)!!)!!
        assertEquals(LoopSelectionType.MANUAL, r.type); assertEquals(manualA, r.startFrame); assertEquals(manualB, r.endFrame)
        assertTrue(db2.tracks().byId(s2)!!.unloopable)
        // importing again changes nothing
        assertEquals(0, port2.plan(archive, false).count(ImportAction.APPLY))
        db2.close()
    }

    // ------------------------------------------------------------------ unloopable and loopable shuffle

    private suspend fun onMain(block: () -> Unit) = withContext(Dispatchers.Main) { block() }

    @Test
    fun unloopableTrackPlaysToItsEndAndTheQueueMovesOnEvenWithRepeatOne() = runBlocking {
        val c = app.container
        onMain { c.playback }
        val a = c.db.tracks().byId(c.db.tracks().insert(Fixtures.trackWithPlainUri("short.flac", "Unloopable").copy(durationMs = 5_000)))!!
        val b = c.db.tracks().byId(c.db.tracks().insert(Fixtures.trackWithPlainUri("song.flac", "Next").copy(durationMs = 66_000)))!!
        c.db.tracks().setUnloopable(a.id, true)
        c.settings.update { it.copy(seamlessEnabled = true) }
        onMain { c.playback.player.repeatMode = Player.REPEAT_MODE_ONE; c.playback.play(listOf(a, b), 0) }
        var moved = false
        for (i in 0 until 60) { delay(250); if (withContext(Dispatchers.Main) { c.playback.player.currentTrackId } == b.id) { moved = true; break } }
        onMain { c.playback.player.stop(); c.playback.player.repeatMode = Player.REPEAT_MODE_OFF }
        assertTrue("the unloopable song ended and the next one started", moved)
        assertEquals(com.seemless.core.playback.EndBehavior.PLAY_THROUGH, com.seemless.core.playback.RepeatPolicy.behavior(true,
            com.seemless.core.playback.LoopStatus(unloopable = true, loopApplied = true)))
    }

    @Test
    fun normalisationTargetAndManualCorrectionPersist() = runBlocking {
        val c = app.container
        val t = c.db.tracks().byId(c.db.tracks().insert(Fixtures.trackWithPlainUri("song_quiet.flac", "Quiet").copy(uri = Fixtures.uri("song_quiet.flac").toString() + "?gain=" + System.nanoTime())))!!
        c.loudness.measureIfNeeded(t)
        val auto = c.loudness.decision(t.id)
        c.loudness.setManual(t.id, -1.5)
        val withManual = c.loudness.decision(t.id)
        assertEquals(-1.5, withManual.manualDb, 1e-9)
        assertEquals(auto.appliedDb - 1.5, withManual.appliedDb, 1e-6)
        assertEquals(-1.5, c.db.loudness().allManual().first { it.trackId == t.id }.manualDb, 1e-9)
        // the quiet file is close to the +12 dB boost limit, so check the target in the other direction
        c.settings.update { it.copy(normalizationTargetLufs = -23.0) }
        delay(500)
        assertEquals(auto.automaticDb - 5.0, c.loudness.decision(t.id).automaticDb, 1e-6)
        c.settings.update { it.copy(normalizationTargetLufs = -18.0) }
        c.loudness.resetManual(t.id)
        assertNull(c.loudness.manualDb(t.id))
        assertTrue(c.db.loudness().allManual().none { it.trackId == t.id })
    }

    @Test
    fun nextWhileLoopingLetsTheSongFinishThenMovesOn() = runBlocking {
        val c = app.container
        onMain { c.playback }
        fun fresh(name: String, title: String) = Fixtures.trackWithPlainUri(name, title).copy(uri = Fixtures.uri(name).toString() + "?next=" + System.nanoTime())
        val a = c.db.tracks().byId(c.db.tracks().insert(fresh("short.flac", "Looping").copy(durationMs = 5_000)))!!
        val b = c.db.tracks().byId(c.db.tracks().insert(fresh("song.flac", "Following")))!!
        c.loops.saveManual(a, 13_230L, 185_220L, 44100) // 0.3 s → 4.2 s of 5 s (Smart Loop needs at least 70 %)
        c.settings.update { it.copy(seamlessEnabled = true, playIntroOnce = true) }
        val queue = listOf(c.db.tracks().byId(a.id)!!, c.db.tracks().byId(b.id)!!)
        onMain { c.playback.play(queue, 0) }
        // wait until it has looped at least once
        for (i in 0 until 40) { delay(250); if (c.playback.loops.state.value.transitions >= 1) break }
        assertTrue("looped", c.playback.loops.state.value.transitions >= 1)
        val skipsBefore = c.db.tracks().byId(a.id)!!.skipCount
        onMain { c.playback.player.seekToNext() }
        delay(300)
        assertEquals("Next did not cut the song off", a.id, withContext(Dispatchers.Main) { c.playback.player.currentTrackId })
        assertTrue("finishing shown", c.playback.loops.state.value.finishing)
        assertEquals(com.seemless.core.playback.EndBehavior.PLAY_THROUGH, c.playback.loops.state.value.behavior)
        // the song reaches its real end, then the next one starts with looping back on
        var moved = false
        for (i in 0 until 40) { delay(250); if (withContext(Dispatchers.Main) { c.playback.player.currentTrackId } == b.id) { moved = true; break } }
        assertTrue("moved on after the song ended", moved)
        assertFalse(c.playback.loops.state.value.finishing)
        delay(500)
        onMain { c.playback.player.stop() }
        assertEquals("not counted as a skip", skipsBefore, c.db.tracks().byId(a.id)!!.skipCount)
    }

    @Test
    fun loopableShuffleOnlyUsesSongsWithValidLoops() = runBlocking {
        val c = app.container
        onMain { c.playback }
        fun fresh(name: String, title: String) = Fixtures.trackWithPlainUri(name, title).copy(uri = Fixtures.uri(name).toString() + "?shuffle=" + System.nanoTime())
        val withT = c.db.tracks().byId(c.db.tracks().insert(fresh("song.flac", "Loops")))!!
        c.loops.saveManual(withT, 4L * 44100, 54L * 44100, 44100)
        val second = c.db.tracks().byId(c.db.tracks().insert(fresh("song.mp3", "Loops too")))!!
        c.loops.saveManual(second, 4L * 44100, 54L * 44100, 44100)
        val unloopable = c.db.tracks().byId(c.db.tracks().insert(fresh("song.ogg", "Marked")))!!
        c.loops.saveManual(unloopable, 4L * 44100, 54L * 44100, 44100)
        c.db.tracks().setUnloopable(unloopable.id, true)
        val unanalysed = c.db.tracks().byId(c.db.tracks().insert(fresh("song.opus", "Never analysed")))!!
        val all = listOf(withT, second, c.db.tracks().byId(unloopable.id)!!, unanalysed)
        val sel = c.playback.loopableSelection(all)
        assertEquals(setOf(withT.id, second.id), sel.eligible.toSet())
        assertEquals(1, sel.unloopable); assertEquals(1, sel.withoutLoop)
        val none = c.playback.loopableSelection(listOf(unanalysed))
        assertFalse(none.enough); assertTrue(none.summary.contains("None"))
        assertTrue(c.playback.playLoopable(all).enough)
        delay(500)
        onMain {
            val q = c.playback.player.queueEntries.map { it.trackId }
            assertEquals(setOf(withT.id, second.id), q.toSet())
            c.playback.player.stop()
        }
    }

    // ------------------------------------------------------------------ gapless

    @Test
    fun gaplessPlaybackJoinsTwoTracksSampleExactly() = runBlocking {
        val frames = 44100 * 3
        fun value(i: Int) = ((i.toLong() * 37) % 20000 - 10000).toInt()
        fun wav(name: String, from: Int): File {
            val f = File(ctx.cacheDir, name)
            val data = java.nio.ByteBuffer.allocate(frames * 4).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            for (i in from until from + frames) { val v = value(i).toShort(); data.putShort(v); data.putShort(v) }
            val h = java.nio.ByteBuffer.allocate(44).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            h.put("RIFF".toByteArray()).putInt(36 + frames * 4).put("WAVE".toByteArray()).put("fmt ".toByteArray()).putInt(16)
                .putShort(1).putShort(2).putInt(44100).putInt(44100 * 4).putShort(4).putShort(16).put("data".toByteArray()).putInt(frames * 4)
            f.writeBytes(h.array() + data.array())
            return f
        }
        val a = wav("gapless_a.wav", 0)
        val b = wav("gapless_b.wav", frames)
        val engine = com.seemless.app.playback.engine.SeemlessAudioEngine(ctx)
        val heard = FloatArray(frames * 2 + 44100)
        var count = 0
        val lock = Object()
        engine.visualize = true
        engine.tap = { d, n -> synchronized(lock) { var k = 0; while (k < n && count < heard.size) { heard[count++] = d[k]; k += 2 } } }
        val pauses = CopyOnWriteArrayList<Boolean>()
        var player: com.seemless.app.playback.SeemlessPlayer? = null
        onMain {
            val p = com.seemless.app.playback.SeemlessPlayer(ctx, engine, kotlinx.coroutines.MainScope(), { ids, _ -> ids })
            p.addListener(object : Player.Listener { override fun onIsPlayingChanged(isPlaying: Boolean) { pauses += isPlaying } })
            p.setMediaItems(listOf(androidx.media3.common.MediaItem.fromUri(Uri.fromFile(a)), androidx.media3.common.MediaItem.fromUri(Uri.fromFile(b))))
            p.prepare(); p.play()
            player = p
        }
        val deadline = System.currentTimeMillis() + 20_000
        while (synchronized(lock) { count } < frames * 2 && System.currentTimeMillis() < deadline) delay(100)
        var index = -1
        onMain { index = player!!.currentMediaItemIndex }
        val bands = engine.spectrumLevels()
        delay(800)
        onMain { player!!.stop(); player!!.release() }
        engine.release()
        assertTrue("only ${count} of ${frames * 2} frames played", count >= frames * 2)
        assertEquals("the second track is current", 1, index)
        assertTrue("visualizer levels while playing: ${bands?.toList()}", bands != null && bands.any { it > 0.1f })
        for (i in 0 until frames * 2) {
            val expected = value(i) / 32768f
            assertTrue("frame $i: ${heard[i]} instead of $expected (gap or skipped samples at the join)", abs(heard[i] - expected) < 1e-3f)
        }
        val firstPlay = pauses.indexOf(true)
        assertTrue("playback paused between the tracks: $pauses", firstPlay >= 0 && pauses.drop(firstPlay + 1).dropLast(1).none { !it })
    }

    /** AutoMix through the real engine: the next song blends in at the planned point, with no gap, and takes over. */
    @Test
    fun autoMixBlendsIntoTheNextSongAndTakesOver() = runBlocking {
        val fa = com.seemless.app.playback.engine.PcmSources.factory(ctx, Fixtures.uri("song.flac"))
        val fb = com.seemless.app.playback.engine.PcmSources.factory(ctx, Fixtures.uri("song.ogg"))
        val ma = com.seemless.loopengine.MixAnalyzer.analyze(fa)
        val mb = com.seemless.loopengine.MixAnalyzer.analyze(fb)
        Fixtures.perf("automix analysis: A ${"%.2f".format(ma.bpm)} BPM, B ${"%.2f".format(mb.bpm)} BPM, key ${ma.keyRoot}/${mb.keyRoot}")
        assertEquals(120.0, ma.bpm, 1.0)
        val plan = com.seemless.loopengine.MixPlanner.plan(ma, mb, sameAlbumInOrder = false)
        Fixtures.perf("automix plan: ${plan.explanation} out ${plan.outStartSec} in ${plan.inStartSec} overlap ${plan.overlapSec}")
        assertEquals(com.seemless.loopengine.MixStyle.BEAT_MATCHED, plan.style)
        val engine = com.seemless.app.playback.engine.SeemlessAudioEngine(ctx)
        val sr = 44100
        val lead = 2.0
        val heard = FloatArray(((lead + plan.overlapSec + 3) * sr).toInt())
        var count = 0
        val lock = Object()
        engine.tap = { d, n -> synchronized(lock) { var k = 0; while (k < n && count < heard.size) { heard[count++] = d[k]; k += 2 } } }
        val advances = CopyOnWriteArrayList<Pair<Long, Long>>()
        engine.listener = object : com.seemless.app.playback.engine.SeemlessAudioEngine.Listener {
            override fun onPlayingChanged(playing: Boolean) {}
            override fun onEnded(token: Long) {}
            override fun onError(token: Long, error: Throwable) {}
            override fun onGaplessAdvance(from: Long, to: Long) { advances += from to to }
        }
        engine.load(1, fa, ((plan.outStartSec - lead) * 1000).toLong(), play = true)
        engine.setNextMix(1, 2, fb, 1f, plan, mb.beatSec)
        val deadline = System.currentTimeMillis() + 60_000
        var sawMixing = false
        while (synchronized(lock) { count } < heard.size && System.currentTimeMillis() < deadline) { if (engine.mixing) sawMixing = true; delay(20) }
        val pos = engine.positionMs()
        engine.release()
        assertTrue("only $count of ${heard.size} frames played", count >= heard.size)
        assertTrue("the engine reported mixing", sawMixing)
        assertEquals("the incoming song took over", listOf(1L to 2L), advances.toList())
        // B plays from its mix-in point: by now it is past the end of the overlap
        val expectedB = (plan.inStartSec + plan.overlapSec) * 1000
        assertTrue("position $pos ms, expected after ${expectedB.toLong()} ms", pos > expectedB - 500 && pos < expectedB + 5_000)
        // no gap anywhere: never 50 ms of near-silence
        val win = sr / 20
        for (w in 0 until heard.size / win) {
            var e = 0.0
            for (i in w * win until (w + 1) * win) e += heard[i].toDouble() * heard[i]
            assertTrue("silence at ${w * 50} ms of the recording", e / win > 1e-6)
        }
    }

    // ------------------------------------------------------------------ recaps and achievements

    @Test
    fun recapsAchievementsAndYearlyArchives() = runBlocking {
        val db = Room.inMemoryDatabaseBuilder(ctx, SeemlessDatabase::class.java).build()
        val recaps = RecapRepository(db)
        var n = 0
        fun rec(day: LocalDate, artist: String, title: String, ms: Long) = ListenRecord("r${n++}", "$artist/$title", title, artist, "Album $artist", null, "Genre ${artist.length % 3}",
            day.atTime(20, 0).toInstant(ZoneOffset.ofHours(3)).toEpochMilli(), 3 * 3600, ms, 200_000, ms >= 180_000, false, null)
        val records = (0 until 400).flatMap { d ->
            val day = LocalDate.of(2024, 12, 1).plusDays(d.toLong())
            listOf(rec(day, "Artist ${d % 12}", "Song ${d % 30}", 200_000), rec(day, "Regular", "Favourite", 190_000))
        }
        for (r in records) {
            db.listens().insert(com.seemless.app.data.db.ListenEntity(r.id, null, r.trackKey, r.title, r.artist, r.album, null, r.genre, null, r.startedAt,
                r.utcOffsetSeconds, r.localDate.toString(), r.listenedMs, r.durationMs, r.completed, false, 0, "android"))
            recaps.onListen(r)
        }
        val day = recaps.day(LocalDate.of(2025, 3, 1))!!
        assertEquals(390_000L, day.listenedMs)
        val month = recaps.period(RecapPeriod.MONTH, LocalDate.of(2025, 3, 10))
        assertEquals(31 * 390_000L, month.listenedMs); assertEquals("Favourite", month.topTracks.first().label)
        val week = recaps.period(RecapPeriod.WEEK, LocalDate.of(2025, 3, 10))
        assertEquals(7, week.activeDays)
        recaps.finalizeCompletedYears()
        assertTrue("years ${recaps.years()}", recaps.years().containsAll(listOf(2024, 2025)))
        val y2025 = recaps.period(RecapPeriod.YEAR, LocalDate.of(2025, 6, 1))
        assertEquals(365 * 390_000L, y2025.listenedMs)
        // the archive is permanent: inserting again does not replace it
        assertEquals(-1L, db.recaps().insertYear(com.seemless.app.data.db.YearlyRecapEntity(2025, "{}", 0)))
        val cmp = recaps.compare(2024, 2025)
        assertTrue("2025 has more listening than 2024", cmp.listenedMore)
        // achievements unlock as the listens arrive, each once, with the day it was earned
        val unlocked = db.achievements().all().associateBy { it.id }
        assertTrue("min-2500 in ${unlocked.keys}", "min-2500" in unlocked); assertTrue("streak-30 in ${unlocked.keys}", "streak-30" in unlocked)
        assertEquals("30th consecutive day", LocalDate.of(2024, 12, 30).toString(), unlocked["streak-30"]!!.unlockedDate)
        assertTrue("no duplicate unlocks", recaps.checkAchievements().isEmpty())
        // listening calendar: every day of March 2025 has listening
        val cal = recaps.calendar(java.time.YearMonth.of(2025, 3))
        assertEquals(31, cal.activeDays); assertEquals(31 * 390_000L, cal.totalMs)
        // shareable card
        val card = com.seemless.app.recap.RecapCard.render(month, 0xFF3366CC.toInt())
        assertEquals(1080, card.width); assertEquals(1350, card.height)
        assertTrue("card has text", (0 until 1080 step 7).map { card.getPixel(it, 300) }.distinct().size > 3)
        db.close()
    }

    // ------------------------------------------------------------------ scrobbling

    /** Tiny HTTP server standing in for Last.fm and ListenBrainz. */
    private class FakeServices : AutoCloseable {
        val server = ServerSocket(0)
        val requests = CopyOnWriteArrayList<Pair<String, String>>()
        @Volatile var down = false
        val port get() = server.localPort
        private val t = thread(isDaemon = true) {
            while (!server.isClosed) {
                val s = runCatching { server.accept() }.getOrNull() ?: break
                runCatching {
                    s.use { sock ->
                        val input = sock.getInputStream().bufferedReader()
                        val line = input.readLine() ?: return@use
                        var len = 0
                        while (true) { val h = input.readLine() ?: break; if (h.isEmpty()) break; if (h.lowercase().startsWith("content-length:")) len = h.substringAfter(':').trim().toInt() }
                        val body = CharArray(len).also { var got = 0; while (got < len) { val r = input.read(it, got, len - got); if (r < 0) break; got += r } }.concatToString()
                        val path = line.split(' ')[1]
                        requests += path to body
                        val resp = when {
                            down -> "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\n\r\n"
                            path.startsWith("/1/validate-token") -> ok("""{"code":200,"valid":true,"user_name":"lb-user"}""")
                            path.startsWith("/1/submit-listens") -> ok("""{"status":"ok"}""")
                            body.contains("method=track.scrobble") -> ok("""{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}""")
                            else -> ok("""{}""")
                        }
                        sock.getOutputStream().write(resp.toByteArray()); sock.getOutputStream().flush()
                    }
                }
            }
        }
        private fun ok(json: String) = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${json.toByteArray().size}\r\n\r\n$json"
        override fun close() { server.close() }
    }

    @Test
    fun scrobblesAreQueuedOfflineAndSentOnceToBothServices() = runBlocking {
        FakeServices().use { fake ->
            val db = Room.inMemoryDatabaseBuilder(ctx, SeemlessDatabase::class.java).build()
            val settings = SettingsRepository(ctx)
            val repo = ScrobbleRepository(ctx, db, settings, ScrobbleRepository.Endpoints("http://127.0.0.1:${fake.port}/2.0/", "http://127.0.0.1:${fake.port}"))
            repo.setLastFmApiKey("key", "secret")
            repo.credentials.put("lastfm_session", "sk"); repo.credentials.put("lastfm_user", "lf-user")
            assertEquals("lb-user", repo.connectListenBrainz("token").getOrThrow())
            settings.update { it.copy(lastFmEnabled = true, listenBrainzEnabled = true) }
            fun listen(i: Int, ms: Long) = ListenRecord("listen-$i", "k$i", "Track $i", "Artist", "Album", null, null, 1_700_000_000_000 + i * 300_000L, 0, ms, 200_000, ms >= 180_000, false, null)
            fake.down = true
            repo.enqueue(listen(1, 200_000), 1)
            repo.enqueue(listen(2, 10_000), 2) // not eligible: never queued
            repo.enqueue(listen(1, 200_000), 1) // the same listen again: queued once
            assertEquals(2, db.scrobbles().due("LASTFM", Long.MAX_VALUE, 10).size + db.scrobbles().due("LISTENBRAINZ", Long.MAX_VALUE, 10).size)
            val next = repo.flushNow()
            assertNotNull("offline: kept for retry", next)
            fake.down = false
            // pretend the backoff passed
            db.openHelper.writableDatabase.execSQL("UPDATE scrobble_queue SET nextAttemptAt = 0")
            assertNull(repo.flushNow())
            val lastFm = fake.requests.filter { it.second.contains("method=track.scrobble") && !it.second.isEmpty() }
            val lb = fake.requests.filter { it.first.startsWith("/1/submit-listens") }
            assertTrue(lastFm.any { it.second.contains("artist%5B0%5D=Artist") || it.second.contains("artist[0]=Artist") })
            assertTrue(lb.last().second.contains("\"listened_at\":1700000300"))
            val sentBefore = fake.requests.size
            assertNull(repo.flushNow())
            assertEquals("nothing is sent twice", sentBefore, fake.requests.size)
            repo.disconnect(com.seemless.core.scrobble.ScrobbleService.LISTENBRAINZ)
            assertNull(repo.accounts.value.listenBrainzUser)
            db.close()
        }
    }

    // ------------------------------------------------------------------ Android Auto and background playback

    @Test
    fun androidAutoBrowsesTheLibraryAndPlaysInTheBackground() = runBlocking {
        val c = app.container
        onMain { c.playback }
        val id = c.db.tracks().insert(Fixtures.trackWithPlainUri("song.flac", "Auto Song").copy(uri = Fixtures.uri("song.flac").toString() + "?auto", album = "Auto Album", artist = "Auto Artist"))
        val pl = c.db.playlists().insert(com.seemless.app.data.db.PlaylistEntity(name = "Auto Playlist", createdAt = 0, updatedAt = 0))
        c.db.playlists().append(pl, listOf(id))
        val token = SessionToken(ctx, ComponentName(ctx, PlaybackService::class.java))
        val browser = withContext(Dispatchers.Main) { MediaBrowser.Builder(ctx, token).buildAsync() }.get(15, TimeUnit.SECONDS)
        try {
            val root = withContext(Dispatchers.Main) { browser.getLibraryRoot(null) }.get(10, TimeUnit.SECONDS).value!!
            val top = withContext(Dispatchers.Main) { browser.getChildren(root.mediaId, 0, 50, null) }.get(10, TimeUnit.SECONDS).value!!.map { it.mediaMetadata.title.toString() }
            assertTrue(top.containsAll(listOf("Songs", "Albums", "Artists", "Playlists")))
            val albumsId = withContext(Dispatchers.Main) { browser.getChildren(root.mediaId, 0, 50, null) }.get().value!!.first { it.mediaMetadata.title.toString() == "Albums" }.mediaId
            val album = withContext(Dispatchers.Main) { browser.getChildren(albumsId, 0, 500, null) }.get().value!!.first { it.mediaMetadata.title.toString() == "Auto Album" }
            val tracks = withContext(Dispatchers.Main) { browser.getChildren(album.mediaId, 0, 50, null) }.get().value!!
            assertEquals("Auto Song", tracks.first().mediaMetadata.title.toString())
            val playlistsId = withContext(Dispatchers.Main) { browser.getChildren(root.mediaId, 0, 50, null) }.get().value!!.first { it.mediaMetadata.title.toString() == "Playlists" }.mediaId
            assertTrue(withContext(Dispatchers.Main) { browser.getChildren(playlistsId, 0, 50, null) }.get().value!!.any { it.mediaMetadata.title.toString() == "Auto Playlist" })
            val artistsId = withContext(Dispatchers.Main) { browser.getChildren(root.mediaId, 0, 50, null) }.get().value!!.first { it.mediaMetadata.title.toString() == "Artists" }.mediaId
            assertTrue(withContext(Dispatchers.Main) { browser.getChildren(artistsId, 0, 500, null) }.get().value!!.any { it.mediaMetadata.title.toString() == "Auto Artist" })
            // play from the car, with no activity running: background playback in the service
            c.settings.update { it.copy(seamlessEnabled = true) }
            withContext(Dispatchers.Main) { browser.setMediaItems(tracks, 0, 0); browser.prepare(); browser.play() }
            var playing = false
            for (i in 0 until 40) { delay(250); if (withContext(Dispatchers.Main) { browser.isPlaying }) { playing = true; break } }
            assertTrue("plays when controlled from the car", playing)
            val p0 = withContext(Dispatchers.Main) { browser.currentPosition }
            delay(3000)
            val p1 = withContext(Dispatchers.Main) { browser.currentPosition }
            assertTrue("position advances in the background ($p0 → $p1)", p1 - p0 > 2000)
            assertEquals("Auto Song", withContext(Dispatchers.Main) { browser.mediaMetadata.title.toString() })
            assertEquals("the seamless repeat follows the song chosen in the car", id, c.playback.loops.state.value.trackId)
            withContext(Dispatchers.Main) { browser.seekToNext(); browser.pause() }
            assertFalse(withContext(Dispatchers.Main) { browser.isPlaying })
        } finally {
            withContext(Dispatchers.Main) { browser.stop(); browser.release() }
        }
    }

    @Suppress("unused") private fun unused(t: TrackEntity) = InstrumentationRegistry.getInstrumentation()
}
