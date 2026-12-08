package com.seemless.app

import androidx.room.Room
import androidx.room.testing.MigrationTestHelper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.PlaylistEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.loop.LoopRepository
import com.seemless.app.playback.engine.PcmSources
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.scan.AnalysisStatus
import com.seemless.app.data.db.LoopAnalysisEntity
import com.seemless.loopengine.FadeShape
import com.seemless.loopengine.SongTransition
import com.seemless.loopengine.TransitionAnalyzer
import com.seemless.loopengine.TransitionOutcome
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Transition memory, priority rules, file identity handling, playlists, schema and migration. */
@RunWith(AndroidJUnit4::class)
class PersistenceTest {
    private val ctx = Fixtures.targetContext
    private lateinit var db: SeemlessDatabase
    private lateinit var loops: LoopRepository

    @get:Rule
    val migrations = MigrationTestHelper(InstrumentationRegistry.getInstrumentation(), SeemlessDatabase::class.java)

    @Before
    fun setUp() {
        db = Room.inMemoryDatabaseBuilder(ctx, SeemlessDatabase::class.java).build()
        loops = LoopRepository(ctx, db, SettingsRepository(ctx))
    }

    @After
    fun tearDown() = db.close()

    private val sr = 44100
    private val song = "t_pop_fade_out.flac"
    private fun manual() = SongTransition(outStartFrame = 55L * sr, inStartFrame = sr / 10L, crossfadeFrames = 2 * sr, shape = FadeShape.EQUAL_POWER)
    private fun analyse(uri: String) = TransitionAnalyzer().analyze(PcmSources.factory(ctx, android.net.Uri.parse(uri)))
    private fun songTrack() = Fixtures.trackWithPlainUri(song).copy(durationMs = 60_000)

    @Test
    fun manualTransitionIsSavedRestoredAfterRestartAndNeverOverwrittenByAnalysis() = runBlocking {
        val id = db.tracks().insert(songTrack())
        val track = db.tracks().byId(id)!!
        db.loops().ensureRow(id)
        loops.saveManual(track, manual(), sr)
        // automatic analysis afterwards produces candidates but must not replace the manual transition
        loops.storeAnalysis(track, analyse(track.uri), "hash")
        val resolved = loops.resolveForPlayback(db.tracks().byId(id)!!)!!
        assertEquals(LoopSelectionType.MANUAL, resolved.type)
        assertEquals(manual().outStartFrame, resolved.transition!!.outStartFrame)
        assertEquals(manual().inStartFrame, resolved.transition!!.inStartFrame)
        assertEquals(manual().crossfadeFrames, resolved.transition!!.crossfadeFrames)
        assertTrue(resolved.saved)
        val sel = db.loops().selection(id)!!
        assertNotNull(sel.signatureOut); assertNotNull(sel.signatureIn)
        assertEquals(track.sizeBytes, sel.fileSize)
        // an app restart: a new database connection and repository restore it without analysis
        val file = File(ctx.cacheDir, "restart-test.db").apply { delete() }
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d1 ->
            val tid = d1.tracks().insert(songTrack())
            LoopRepository(ctx, d1, SettingsRepository(ctx)).saveManual(d1.tracks().byId(tid)!!, manual(), sr)
        }
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d2 ->
            val t2 = d2.tracks().allAvailable().first()
            val again = LoopRepository(ctx, d2, SettingsRepository(ctx)).resolveForPlayback(t2)!!
            assertEquals(LoopSelectionType.MANUAL, again.type)
            assertEquals(manual().outStartFrame, again.transition!!.outStartFrame)
            assertNull("no analysis was needed", d2.loops().analysis(t2.id)?.analyzedAt)
        }
    }

    @Test
    fun automaticTransitionIsStoredAndRestoredAfterRestart() = runBlocking {
        val file = File(ctx.cacheDir, "restart-auto.db").apply { delete() }
        var expected = 0L
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d1 ->
            val tid = d1.tracks().insert(songTrack())
            val repo = LoopRepository(ctx, d1, SettingsRepository(ctx))
            val t = d1.tracks().byId(tid)!!
            repo.storeAnalysis(t, analyse(t.uri), null)
            expected = repo.resolveForPlayback(t)!!.transition!!.outStartFrame
        }
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d2 ->
            val t2 = d2.tracks().allAvailable().first()
            val r = LoopRepository(ctx, d2, SettingsRepository(ctx)).resolveForPlayback(t2)!!
            assertEquals(LoopSelectionType.AUTO_DEFAULT, r.type)
            assertEquals(expected, r.transition!!.outStartFrame)
            assertEquals(AnalysisStatus.COMPLETED.name, d2.loops().analysis(t2.id)!!.status)
        }
    }

    @Test
    fun priorityChosenCandidateThenDefaultThenPlainRepeat() = runBlocking {
        val id = db.tracks().insert(songTrack())
        val t = db.tracks().byId(id)!!
        db.loops().ensureRow(id)
        assertNull(loops.resolveForPlayback(t))
        val result = analyse(t.uri)
        loops.storeAnalysis(t, result, null)
        assertEquals(AnalysisStatus.COMPLETED, loops.state(id).status)
        val def = loops.resolveForPlayback(t)!!
        assertEquals(LoopSelectionType.AUTO_DEFAULT, def.type)
        assertFalse(def.saved)
        val lastRank = result.candidates.size - 1
        loops.selectCandidate(t, lastRank)
        val chosen = loops.resolveForPlayback(t)!!
        assertEquals(LoopSelectionType.AUTO_SELECTED, chosen.type)
        assertEquals(lastRank, chosen.candidateRank)
        loops.choosePlainRepeat(t)
        val plain = loops.resolveForPlayback(t)!!
        assertEquals(LoopSelectionType.PLAIN_REPEAT, plain.type)
        assertNull(plain.transition)
        loops.clearSelection(id)
        assertEquals(LoopSelectionType.AUTO_DEFAULT, loops.resolveForPlayback(t)!!.type)
    }

    @Test
    fun lowerConfidenceTransitionsAreNotAppliedWithoutTheUser() = runBlocking {
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("t_tempo_key_clash.flac"))
        val t = db.tracks().byId(id)!!
        val r = analyse(t.uri)
        loops.storeAnalysis(t, r, null)
        assertTrue(r.outcome != TransitionOutcome.SEAMLESS)
        assertNull("best-available transitions wait for the user's choice", loops.resolveForPlayback(t))
        if (r.candidates.isNotEmpty()) {
            loops.selectCandidate(t, 0)
            assertEquals(LoopSelectionType.AUTO_SELECTED, loops.resolveForPlayback(t)!!.type)
        }
    }

    @Test
    fun manualTransitionsMustJoinTheEndToTheBeginning() = runBlocking {
        val id = db.tracks().insert(songTrack())
        val t = db.tracks().byId(id)!!
        val internal = SongTransition(outStartFrame = 30L * sr, inStartFrame = 20L * sr, crossfadeFrames = sr)
        var rejected = false
        try { loops.saveManual(t, internal, sr) } catch (e: IllegalArgumentException) { rejected = true }
        assertTrue("an internal section loop is refused", rejected)
        assertNull(db.loops().selection(id))
    }

    @Test
    fun modifiedFileInvalidatesTransitionInsteadOfApplyingOldTimestamps() = runBlocking {
        // Save a transition on one file, then "replace" the file's content with different audio.
        val f = File(ctx.cacheDir, "replaceable.flac")
        Fixtures.file(song).copyTo(f, overwrite = true)
        val id = db.tracks().insert(songTrack().copy(uri = android.net.Uri.fromFile(f).toString(), sizeBytes = f.length(), dateModified = f.lastModified()))
        var t = db.tracks().byId(id)!!
        loops.saveManual(t, manual(), sr)
        Fixtures.file("t_tempo_key_clash.flac").copyTo(f, overwrite = true)
        t = t.copy(sizeBytes = f.length(), dateModified = f.lastModified() + 1000)
        db.tracks().update(t)
        assertNull("old transition points must not be applied to different audio", loops.resolveForPlayback(t))
        assertFalse(db.loops().selection(id)!!.valid)
        assertEquals(AnalysisStatus.NEEDS_REANALYSIS, loops.state(id).status)
    }

    @Test
    fun touchedButIdenticalFileKeepsTransition() = runBlocking {
        val f = File(ctx.cacheDir, "touched.flac")
        Fixtures.file(song).copyTo(f, overwrite = true)
        val id = db.tracks().insert(songTrack().copy(uri = android.net.Uri.fromFile(f).toString(), sizeBytes = f.length(), dateModified = 1000))
        var t = db.tracks().byId(id)!!
        loops.saveManual(t, manual(), sr)
        t = t.copy(dateModified = 999_999) // e.g. a copy that changed the timestamp only
        db.tracks().update(t)
        assertNotNull(loops.resolveForPlayback(t))
    }

    @Test
    fun movedFileReconnectsSavedTransition() = runBlocking {
        val id = db.tracks().insert(songTrack())
        val t = db.tracks().byId(id)!!
        loops.saveManual(t, manual(), sr)
        val moved = File(ctx.cacheDir, "moved/renamed.flac").apply { parentFile!!.mkdirs() }
        Fixtures.file(song).copyTo(moved, overwrite = true)
        val t2 = t.copy(uri = android.net.Uri.fromFile(moved).toString(), dateModified = moved.lastModified())
        db.tracks().update(t2)
        assertNotNull(loops.resolveForPlayback(t2))
        assertEquals(t2.uri, db.loops().selection(id)!!.fileUri)
    }

    @Test
    fun playlistsCreateEditReorder() = runBlocking {
        val ids = (1..4).map { db.tracks().insert(Fixtures.track("song.flac", "T$it")) }
        val p = db.playlists().insert(PlaylistEntity(name = "Mix", createdAt = 0, updatedAt = 0))
        db.playlists().append(p, ids)
        db.playlists().rename(p, "Evening")
        var entries = db.playlists().entries(p)
        db.playlists().reorder(p, entries.map { it.id }.reversed())
        assertEquals(ids.reversed(), db.playlists().tracks(p).map { it.id })
        entries = db.playlists().entries(p)
        db.playlists().removeAndCompact(p, entries[1].id)
        assertEquals(listOf(0, 1, 2), db.playlists().entries(p).map { it.position })
        assertEquals("Evening", db.playlists().playlists().first().name)
        db.playlists().delete(p)
        assertTrue(db.playlists().playlists().isEmpty())
        assertEquals(4, db.tracks().allAvailable().size) // tracks stay
    }

    @Test
    fun missingFilesAreMarkedNotDeleted() = runBlocking {
        val id = db.tracks().insert(Fixtures.track("song.flac", "Gone"))
        db.playlists().insert(PlaylistEntity(name = "P", createdAt = 0, updatedAt = 0)).also { db.playlists().append(it, listOf(id)) }
        db.tracks().markUnavailable(listOf(id))
        assertTrue(db.tracks().allAvailable().none { it.id == id })
        assertNotNull(db.tracks().byId(id))
    }

    @Test
    fun skipCountsPersistAndReset() = runBlocking {
        val id = db.tracks().insert(Fixtures.track("song.flac"))
        repeat(3) { db.tracks().incrementSkip(id) }
        assertEquals(3, db.tracks().byId(id)!!.skipCount)
        db.tracks().resetSkips(id)
        assertEquals(0, db.tracks().byId(id)!!.skipCount)
    }

    /**
     * Upgrading from Seemless 1.0 (schema 1): section loops are never read as transitions (their
     * saved loops move to legacy_section_loops), every song starts unanalysed, listening history moves to the
     * new listens table with its local day, and the schema validates.
     */
    @Test
    fun migrationFromOneZeroRetiresSectionLoopsAndKeepsHistory() {
        val name = "migration-1-3"
        ctx.deleteDatabase(name)
        migrations.createDatabase(name, 1).apply {
            execSQL("INSERT INTO tracks (id, uri, displayName, folder, title, artist, album, durationMs, sizeBytes, dateModified, dateAdded, hasEmbeddedArt, playable, source, available, skipCount, playCount, lastScannedAt) " +
                "VALUES (1, 'file:///x.flac', 'x.flac', '', 'X', 'Artist', 'Album', 200000, 1, 1, 1, 0, 1, 'TEST', 1, 0, 0, 0)")
            execSQL("INSERT INTO loop_analysis (trackId, status, algorithmVersion, truncated, updatedAt) VALUES (1, 'COMPLETED', 1, 0, 0)")
            execSQL("INSERT INTO loop_selections (trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                "VALUES (1, 'MANUAL', 441000, 1146600, 44100, 60, 0.5, 0, 'file:///x.flac', 1, 1, 200000, 1)")
            execSQL("INSERT INTO listening_events (trackId, startedAt, endedAt, listenedMs, durationMs, completed, skipped, meaningful, localHour, dayOfWeek) " +
                "VALUES (1, 1767225600000, 1767225800000, 200000, 200000, 1, 0, 1, 12, 4)")
            close()
        }
        val v3 = migrations.runMigrationsAndValidate(name, 3, true, *SeemlessDatabase.MIGRATIONS)
        v3.query("SELECT COUNT(*) FROM legacy_section_loops").use { it.moveToFirst(); assertEquals("the old section loop is kept apart", 1, it.getInt(0)) }
        v3.query("SELECT COUNT(*) FROM transition_selections").use { it.moveToFirst(); assertEquals("and never becomes a transition", 0, it.getInt(0)) }
        v3.query("SELECT unloopable FROM tracks WHERE id = 1").use { it.moveToFirst(); assertEquals(0, it.getInt(0)) }
        v3.close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, name).addMigrations(*SeemlessDatabase.MIGRATIONS).build().useDb { d ->
            runBlocking {
                assertNull("no analysis carried over", d.loops().analysis(1))
                assertNull(d.loops().selection(1))
                assertNull("nothing is played from the old data", LoopRepository(ctx, d, SettingsRepository(ctx)).resolveForPlayback(d.tracks().byId(1)!!))
                val l = d.listens().all().single()
                assertEquals("X", l.title); assertEquals("Artist", l.artist); assertEquals(200000L, l.listenedMs)
                assertEquals(java.time.Instant.ofEpochMilli(1767225600000).atZone(java.time.ZoneId.systemDefault()).toLocalDate().toString(), l.localDate)
            }
        }
    }

    /**
     * Upgrading from the withdrawn 2.0 (schema 2): its automatic analyses (made with the beat
     * tracker that failed on real recordings) are dropped for re-analysis; transitions the user made
     * by hand and plain-repeat choices are kept and still play.
     */
    @Test
    fun migrationFromTwoZeroKeepsManualChoicesOnly() {
        val name = "migration-2-3"
        ctx.deleteDatabase(name)
        migrations.createDatabase(name, 2).apply {
            for (id in 1..3) execSQL("INSERT INTO tracks (id, uri, displayName, folder, title, durationMs, sizeBytes, dateModified, dateAdded, hasEmbeddedArt, playable, source, available, skipCount, playCount, lastScannedAt) " +
                "VALUES ($id, 'file:///x$id.flac', 'x$id.flac', '', 'X$id', 200000, 1, 1, 1, 0, 1, 'TEST', 1, 0, 0, 0)")
            execSQL("INSERT INTO loop_analysis (trackId, status, kind, outcome, algorithmVersion, truncated, updatedAt) VALUES (1, 'COMPLETED', 'FULL_SONG', 'SEAMLESS', 2, 0, 0)")
            execSQL("INSERT INTO transition_candidates (trackId, rank, sampleRate, outStartFrame, inStartFrame, crossfadeFrames, shape, correlation, quality, confidence, beatMatched, timbre, harmony, loudness, rhythm, transients, completeness, stereo, clarity, rendered, skippedEndSeconds, skippedIntroSeconds, explanation, algorithmVersion) " +
                "VALUES (1, 0, 44100, 8000000, 0, 44100, 'EQUAL_POWER', 0.1, 0.8, 0.8, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 'x', 2)")
            for ((id, type) in listOf(1 to "AUTO_SELECTED", 2 to "MANUAL", 3 to "PLAIN_REPEAT")) execSQL(
                "INSERT INTO transition_selections (trackId, selectionType, sampleRate, outStartFrame, inStartFrame, crossfadeFrames, shape, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                    "VALUES ($id, '$type', 44100, 8000000, 4410, 88200, 'EQUAL_POWER', 0.0, 0, 'file:///x$id.flac', 1, 1, 200000, 1)")
            close()
        }
        migrations.runMigrationsAndValidate(name, 3, true, *SeemlessDatabase.MIGRATIONS).close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, name).addMigrations(*SeemlessDatabase.MIGRATIONS).build().useDb { d ->
            runBlocking {
                assertNull("2.0 automatic choice dropped", d.loops().selection(1))
                assertTrue("2.0 candidates dropped", d.loops().candidates(1).isEmpty())
                assertEquals(LoopSelectionType.MANUAL.name, d.loops().selection(2)!!.selectionType)
                assertEquals(LoopSelectionType.PLAIN_REPEAT.name, d.loops().selection(3)!!.selectionType)
                assertNull("re-analysis needed", d.loops().analysis(1))
            }
        }
    }

    @Test
    fun unloopableFlagPersistsAcrossRestart() = runBlocking {
        val file = File(ctx.cacheDir, "restart-unloopable.db").apply { delete() }
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d1 ->
            val id = d1.tracks().insert(songTrack()); d1.tracks().setUnloopable(id, true)
        }
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d2 ->
            assertTrue(d2.tracks().allAvailable().first().unloopable)
        }
    }

    /** The exported schema of the current version opens and validates (migration baseline). */
    @Test
    fun currentSchemaOpensFromVersionOne() {
        ctx.deleteDatabase("migration-test-2")
        migrations.createDatabase("migration-test-2", 1).close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, "migration-test-2").addMigrations(*SeemlessDatabase.MIGRATIONS).build().apply {
            openHelper.writableDatabase
            close()
        }
    }
}

/** Opens, runs [block], and always closes the database (a fresh open models an app restart). */
inline fun <T> SeemlessDatabase.useDb(block: (SeemlessDatabase) -> T): T = try { block(this) } finally { close() }
