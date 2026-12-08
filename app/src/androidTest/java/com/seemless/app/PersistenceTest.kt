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
        loops.saveManual(track, 10L * sr, 26L * sr, sr)
        // automatic analysis afterwards produces candidates but must not replace the manual loop
        val result = LoopAnalyzer().analyze(PcmSources.factory(ctx, android.net.Uri.parse(track.uri)))
        loops.storeAnalysis(track, result, "hash")
        val resolved = loops.resolveForPlayback(db.tracks().byId(id)!!)!!
        assertEquals(LoopSelectionType.MANUAL, resolved.type)
        assertEquals(10L * sr, resolved.startFrame)
        assertEquals(26L * sr, resolved.endFrame)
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
        loops.saveManual(t, 44100L * 10, 44100L * 26, 44100)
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
        loops.saveManual(t, 44100L * 10, 44100L * 26, 44100)
        t = t.copy(dateModified = 999_999) // e.g. a copy that changed the timestamp only
        db.tracks().update(t)
        assertNotNull(loops.resolveForPlayback(t))
    }

    @Test
    fun movedFileReconnectsSavedLoop() = runBlocking {
        val id = db.tracks().insert(Fixtures.trackWithPlainUri("song.flac"))
        val t = db.tracks().byId(id)!!
        loops.saveManual(t, 44100L * 10, 44100L * 26, 44100)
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

    /** The exported schema of the current version opens and validates (migration baseline). */
    @Test
    fun schemaVersionOneValidates() {
        migrations.createDatabase("migration-test", 1).close()
        Room.databaseBuilder(ctx, SeemlessDatabase::class.java, "migration-test").addMigrations(*SeemlessDatabase.MIGRATIONS).build().apply {
            openHelper.writableDatabase
            close()
        }
    }
}
