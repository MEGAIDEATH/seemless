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
import com.seemless.loopengine.LoopAnalyzer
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

/** Loop memory, priority rules, file identity handling, playlists and the schema. */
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

    @Test
    fun manualLoopIsSavedRestoredAndNeverOverwrittenByAnalysis() = runBlocking {
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("song.flac"))
        val track = db.tracks().byId(id)!!
        db.loops().ensureRow(id)
        val sr = 44100
        loops.saveManual(track, 4L * sr, 54L * sr, sr) // over 70 % of the song
        // automatic analysis afterwards produces candidates but must not replace the manual loop
        val result = LoopAnalyzer().analyze(PcmSources.factory(ctx, android.net.Uri.parse(track.uri)))
        loops.storeAnalysis(track, result, "hash")
        val resolved = loops.resolveForPlayback(db.tracks().byId(id)!!)!!
        assertEquals(LoopSelectionType.MANUAL, resolved.type)
        assertEquals(4L * sr, resolved.startFrame)
        assertEquals(54L * sr, resolved.endFrame)
        assertTrue(resolved.saved)
        val sel = db.loops().selection(id)!!
        assertNotNull(sel.signatureA); assertNotNull(sel.signatureB)
        assertEquals(track.sizeBytes, sel.fileSize)
        // a "new database session" (fresh repository) restores the same loop without analysis
        val again = LoopRepository(ctx, db, SettingsRepository(ctx)).resolveForPlayback(db.tracks().byId(id)!!)!!
        assertEquals(resolved.startFrame, again.startFrame)
    }

    @Test
    fun priorityChosenCandidateThenDefaultThenNone() = runBlocking {
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("song.flac"))
        val t = db.tracks().byId(id)!!
        db.loops().ensureRow(id)
        assertNull(loops.resolveForPlayback(t))
        val result = LoopAnalyzer().analyze(PcmSources.factory(ctx, android.net.Uri.parse(t.uri)))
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
        loops.clearSelection(id)
        assertEquals(LoopSelectionType.AUTO_DEFAULT, loops.resolveForPlayback(t)!!.type)
    }

    @Test
    fun modifiedFileInvalidatesLoopInsteadOfApplyingOldTimestamps() = runBlocking {
        // Save a loop on one file, then "replace" the file's content with different audio.
        val f = File(ctx.cacheDir, "replaceable.flac")
        Fixtures.file("song.flac").copyTo(f, overwrite = true)
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("song.flac").copy(uri = android.net.Uri.fromFile(f).toString(), sizeBytes = f.length(), dateModified = f.lastModified()))
        var t = db.tracks().byId(id)!!
        loops.saveManual(t, 44100L * 4, 44100L * 54, 44100)
        Fixtures.file("nonrepeating.flac").copyTo(f, overwrite = true)
        t = t.copy(sizeBytes = f.length(), dateModified = f.lastModified() + 1000)
        db.tracks().update(t)
        assertNull("old loop points must not be applied to different audio", loops.resolveForPlayback(t))
        assertFalse(db.loops().selection(id)!!.valid)
        assertEquals(AnalysisStatus.NEEDS_REANALYSIS, loops.state(id).status)
    }

    @Test
    fun touchedButIdenticalFileKeepsLoop() = runBlocking {
        val f = File(ctx.cacheDir, "touched.flac")
        Fixtures.file("song.flac").copyTo(f, overwrite = true)
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("song.flac").copy(uri = android.net.Uri.fromFile(f).toString(), sizeBytes = f.length(), dateModified = 1000))
        var t = db.tracks().byId(id)!!
        loops.saveManual(t, 44100L * 4, 44100L * 54, 44100)
        t = t.copy(dateModified = 999_999) // e.g. a copy that changed the timestamp only
        db.tracks().update(t)
        assertNotNull(loops.resolveForPlayback(t))
    }

    @Test
    fun movedFileReconnectsSavedLoop() = runBlocking {
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("song.flac"))
        val t = db.tracks().byId(id)!!
        loops.saveManual(t, 44100L * 4, 44100L * 54, 44100)
        val moved = File(ctx.cacheDir, "moved/renamed.flac").apply { parentFile!!.mkdirs() }
        Fixtures.file("song.flac").copyTo(moved, overwrite = true)
        val t2 = t.copy(uri = android.net.Uri.fromFile(moved).toString(), dateModified = moved.lastModified())
        db.tracks().update(t2)
        val r = loops.resolveForPlayback(t2)
        assertNotNull(r)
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
     * Upgrading from Seemless 1.0 (schema 1): the loop tables are untouched, so the user's saved
     * loop keeps playing exactly as before; listening history moves to the new listens table with
     * its local day, and the schema validates.
     */
    @Test
    fun migrationFromOneZeroKeepsLoopsAndHistory() {
        val name = "migration-1-3"
        ctx.deleteDatabase(name)
        migrations.createDatabase(name, 1).apply {
            execSQL("INSERT INTO tracks (id, uri, displayName, folder, title, artist, album, durationMs, sizeBytes, dateModified, dateAdded, hasEmbeddedArt, playable, source, available, skipCount, playCount, lastScannedAt) " +
                "VALUES (1, 'file:///x.flac', 'x.flac', '', 'X', 'Artist', 'Album', 200000, 1, 1, 1, 0, 1, 'TEST', 1, 0, 0, 0)")
            execSQL("INSERT INTO loop_analysis (trackId, status, algorithmVersion, truncated, updatedAt) VALUES (1, 'COMPLETED', 1, 0, 0)")
            execSQL("INSERT INTO loop_selections (trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                "VALUES (1, 'MANUAL', 441000, 7938000, 44100, 60, 0.5, 0, 'file:///x.flac', 1, 1, 200000, 1)") // 10 s → 180 s
            execSQL("INSERT INTO listening_events (trackId, startedAt, endedAt, listenedMs, durationMs, completed, skipped, meaningful, localHour, dayOfWeek) " +
                "VALUES (1, 1767225600000, 1767225800000, 200000, 200000, 1, 0, 1, 12, 4)")
            close()
        }
        val v3 = migrations.runMigrationsAndValidate(name, 3, true, *SeemlessDatabase.MIGRATIONS)
        v3.query("SELECT unloopable FROM tracks WHERE id = 1").use { it.moveToFirst(); assertEquals(0, it.getInt(0)) }
        v3.close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, name).addMigrations(*SeemlessDatabase.MIGRATIONS).build().useDb { d ->
            runBlocking {
                val loop = LoopRepository(ctx, d, SettingsRepository(ctx)).resolveForPlayback(d.tracks().byId(1)!!)
                assertNotNull("the 1.0 loop still plays", loop)
                assertEquals(441000L, loop!!.startFrame); assertEquals(7938000L, loop.endFrame); assertEquals(LoopSelectionType.MANUAL, loop.type)
                // the 1.0 analysis is redone with the Smart Loop rules
                assertEquals(AnalysisStatus.NEEDS_REANALYSIS.name, d.loops().analysis(1)!!.status)
                val l = d.listens().all().single()
                assertEquals("X", l.title); assertEquals("Artist", l.artist); assertEquals(200000L, l.listenedMs)
                assertEquals(java.time.Instant.ofEpochMilli(1767225600000).atZone(java.time.ZoneId.systemDefault()).toLocalDate().toString(), l.localDate)
            }
        }
    }

    /**
     * Upgrading from the withdrawn 2.0 (schema 2): 2.0's own section loops (1.0 layout) are kept and
     * play; its full-song transitions are dropped and never read as loops.
     */
    @Test
    fun migrationFromTwoZeroKeepsSectionLoopsAndDropsFullSongData() {
        val name = "migration-2-3"
        ctx.deleteDatabase(name)
        migrations.createDatabase(name, 2).apply {
            for (id in 1..2) execSQL("INSERT INTO tracks (id, uri, displayName, folder, title, durationMs, sizeBytes, dateModified, dateAdded, hasEmbeddedArt, playable, source, available, skipCount, playCount, lastScannedAt) " +
                "VALUES ($id, 'file:///x$id.flac', 'x$id.flac', '', 'X$id', 200000, 1, 1, 1, 0, 1, 'TEST', 1, 0, 0, 0)")
            // track 1: a 1.0 section loop kept by 2.0; track 2: a 2.0 full-song transition
            execSQL("INSERT INTO loop_analysis (trackId, status, kind, algorithmVersion, truncated, updatedAt) VALUES (1, 'COMPLETED', 'LEGACY_SECTION', 1, 0, 0)")
            execSQL("INSERT INTO loop_selections (trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                "VALUES (1, 'AUTO_SELECTED', 441000, 7938000, 44100, 60, 0.5, 0, 'file:///x1.flac', 1, 1, 200000, 1)")
            execSQL("INSERT INTO loop_analysis (trackId, status, kind, outcome, algorithmVersion, truncated, updatedAt) VALUES (2, 'COMPLETED', 'FULL_SONG', 'SEAMLESS', 2, 0, 0)")
            execSQL("INSERT INTO transition_selections (trackId, selectionType, sampleRate, outStartFrame, inStartFrame, crossfadeFrames, shape, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                "VALUES (2, 'MANUAL', 44100, 8000000, 4410, 88200, 'EQUAL_POWER', 0.0, 0, 'file:///x2.flac', 1, 1, 200000, 1)")
            close()
        }
        migrations.runMigrationsAndValidate(name, 3, true, *SeemlessDatabase.MIGRATIONS).close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, name).addMigrations(*SeemlessDatabase.MIGRATIONS).build().useDb { d ->
            runBlocking {
                val repo = LoopRepository(ctx, d, SettingsRepository(ctx))
                val loop = repo.resolveForPlayback(d.tracks().byId(1)!!)
                assertNotNull("the section loop still plays", loop); assertEquals(441000L, loop!!.startFrame)
                assertNull("full-song analysis dropped", d.loops().analysis(2))
                assertNull("a transition never becomes a loop", d.loops().selection(2))
                assertNull(repo.resolveForPlayback(d.tracks().byId(2)!!))
            }
        }
    }

    /**
     * Upgrading from 1.1 (schema 3) to 1.2: a saved loop shorter than 70 % of the song is kept in the
     * database but no longer played; a long one keeps playing; 1.1 analyses are marked for reanalysis
     * and their old recommendations removed.
     */
    @Test
    fun migrationFromOneOneKeepsSavedLoopsAndAppliesTheSeventyPercentRule() {
        val name = "migration-3-4"
        ctx.deleteDatabase(name)
        migrations.createDatabase(name, 3).apply {
            for (id in 1..2) execSQL("INSERT INTO tracks (id, uri, displayName, folder, title, durationMs, sizeBytes, dateModified, dateAdded, hasEmbeddedArt, playable, source, available, skipCount, playCount, lastScannedAt, unloopable, favorite, rating, disliked) " +
                "VALUES ($id, 'file:///y$id.flac', 'y$id.flac', '', 'Y$id', 100000, 1, 1, 1, 0, 1, 'TEST', 1, 0, 0, 0, 0, 0, 0, 0)")
            execSQL("INSERT INTO loop_analysis (trackId, status, algorithmVersion, truncated, updatedAt) VALUES (1, 'COMPLETED', 1, 0, 0)")
            execSQL("INSERT INTO loop_candidates (trackId, rank, startFrame, endFrame, sampleRate, score, timbre, harmony, energy, seam, beat, lengthScore, penalty, correlation, crossfadeMs, beats, explanation, algorithmVersion) " +
                "VALUES (1, 0, 441000, 882000, 44100, 0.9, 1, 1, 1, 1, 1, 1, 1, 0.9, 30, 16, 'old', 1)")
            // track 1: a 10 s loop of a 100 s song (1.1 allowed it); track 2: an 80 s loop
            execSQL("INSERT INTO loop_selections (trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                "VALUES (1, 'MANUAL', 441000, 882000, 44100, 30, 0.9, 0, 'file:///y1.flac', 1, 1, 100000, 1)")
            execSQL("INSERT INTO loop_selections (trackId, selectionType, startFrame, endFrame, sampleRate, crossfadeMs, correlation, createdAt, fileUri, fileSize, fileModified, trackDurationMs, valid) " +
                "VALUES (2, 'MANUAL', 220500, 3748500, 44100, 30, 0.9, 0, 'file:///y2.flac', 1, 1, 100000, 1)")
            close()
        }
        migrations.runMigrationsAndValidate(name, 4, true, *SeemlessDatabase.MIGRATIONS).close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, name).addMigrations(*SeemlessDatabase.MIGRATIONS).build().useDb { d ->
            runBlocking {
                val repo = LoopRepository(ctx, d, SettingsRepository(ctx))
                assertNotNull("the short loop is kept", d.loops().selection(1))
                assertNull("but not played", repo.resolveForPlayback(d.tracks().byId(1)!!))
                assertTrue(repo.state(1).selectionTooShort)
                val long = repo.resolveForPlayback(d.tracks().byId(2)!!)
                assertNotNull("an 80 % loop keeps playing", long); assertEquals(220500L, long!!.startFrame)
                assertEquals(AnalysisStatus.NEEDS_REANALYSIS.name, d.loops().analysis(1)!!.status)
                assertTrue("old recommendations removed", d.loops().candidates(1).isEmpty())
                assertFalse(1L in d.loops().loopableTrackIds(com.seemless.loopengine.LOOP_ALGORITHM_VERSION, true))
                assertTrue(2L in d.loops().loopableTrackIds(com.seemless.loopengine.LOOP_ALGORITHM_VERSION, true))
            }
        }
    }

    @Test
    fun unloopableFlagPersistsAcrossRestart() = runBlocking {
        val file = File(ctx.cacheDir, "restart-unloopable.db").apply { delete() }
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, file.absolutePath).build().useDb { d1 ->
            val id = d1.tracks().insert(Fixtures.trackWithPlainUri("song.flac")); d1.tracks().setUnloopable(id, true)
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
