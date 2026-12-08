package com.seemless.app

import android.content.ComponentName
import android.os.Process
import android.os.SystemClock
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.session.MediaBrowser
import androidx.media3.session.SessionToken
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.work.ListenableWorker
import androidx.work.testing.TestListenableWorkerBuilder
import com.seemless.app.playback.PlaybackService
import com.seemless.app.data.db.LoopAnalysisEntity
import com.seemless.app.scan.LoopScanWorker
import com.seemless.loopengine.SongTransition
import com.seemless.app.scan.ScanScope
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.scan.ScanMode
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.TimeUnit

/** Library-wide transition scanning with the real worker, database and decoders. */
@RunWith(AndroidJUnit4::class)
class ScanWorkerTest {
    private val ctx = Fixtures.targetContext
    private val c get() = (ctx.applicationContext as SeemlessApp).container

    private fun runWorker(): ListenableWorker.Result = runBlocking {
        TestListenableWorkerBuilder<LoopScanWorker>(ctx.applicationContext).build().doWork()
    }

    private suspend fun status(id: Long) = AnalysisStatus.valueOf(c.db.loops().analysis(id)!!.status)

    @Test
    fun scansSelectedTracksSkipsValidAnalysisAndClassifiesOutcomes() = runBlocking {
        c.scanManager.cancel()
        val good = c.db.tracks().insert(Fixtures.trackWithPlainUri("t_pop_fade_out.mp3").copy(uri = Fixtures.uri("t_pop_fade_out.mp3").toString() + "?a=" + System.nanoTime()))
        val noLoop = c.db.tracks().insert(Fixtures.trackWithPlainUri("short.flac").copy(uri = Fixtures.uri("short.flac").toString() + "?n=" + System.nanoTime()))
        val broken = c.db.tracks().insert(Fixtures.track("corrupt.mp3"))
        val ids = listOf(good, noLoop, broken)
        val queued = c.scanManager.start(ScanScope.Tracks(ids), ScanMode.MISSING_ONLY, schedule = false)
        assertEquals(3, queued)
        ids.forEach { assertEquals(AnalysisStatus.WAITING, status(it)) }
        val t0 = SystemClock.elapsedRealtime()
        assertEquals(ListenableWorker.Result.success(), runWorker())
        Fixtures.perf("scan of 3 tracks (one corrupt): ${SystemClock.elapsedRealtime() - t0} ms")
        assertEquals(AnalysisStatus.COMPLETED, status(good))
        assertEquals(AnalysisStatus.NO_LOOP, status(noLoop))
        // the scan found end → beginning transitions, not sections inside the song
        val info = Fixtures.info("t_pop_fade_out")
        val cands = c.db.loops().candidates(good)
        assertTrue(cands.isNotEmpty())
        for (cand in cands) {
            assertTrue("starts in the ending", cand.outStartMs / 1000.0 > info.seconds / 2)
            assertTrue("enters the introduction", cand.inStartMs / 1000.0 < info.introStart + 4.1)
        }
        assertEquals(LoopAnalysisEntity.KIND_FULL_SONG, c.db.loops().analysis(good)!!.kind)
        assertEquals(AnalysisStatus.FAILED, status(broken))
        val analysedAt = c.db.loops().analysis(good)!!.analyzedAt
        // A default scan of the same tracks only re-queues the failed one.
        assertEquals(1, c.scanManager.start(ScanScope.Tracks(ids), ScanMode.MISSING_ONLY, schedule = false))
        runWorker()
        assertEquals("completed analysis must not be repeated", analysedAt, c.db.loops().analysis(good)!!.analyzedAt)
        // Explicit reanalysis does repeat it.
        assertEquals(3, c.scanManager.start(ScanScope.Tracks(ids), ScanMode.REANALYZE_ALL, schedule = false))
        c.scanManager.cancel()
    }

    @Test
    fun savedTransitionsAreNotReanalysedByADefaultScan() = runBlocking {
        c.scanManager.cancel()
        val id = c.db.tracks().insert(Fixtures.trackWithPlainUri("t_pop_fade_out.flac").copy(uri = Fixtures.uri("t_pop_fade_out.flac").toString() + "?s=" + System.nanoTime(), durationMs = 60_000))
        val t = c.db.tracks().byId(id)!!
        c.loops.saveManual(t, SongTransition(55L * 44100, 4410, 2 * 44100), 44100)
        c.loops.setStatus(id, AnalysisStatus.NEEDS_REANALYSIS)
        assertEquals("a valid saved transition is skipped", 0, c.scanManager.start(ScanScope.Tracks(listOf(id)), ScanMode.MISSING_ONLY, schedule = false))
        assertEquals("unless reanalysis is asked for", 1, c.scanManager.start(ScanScope.Tracks(listOf(id)), ScanMode.REANALYZE_ALL, schedule = false))
        runWorker()
        assertEquals("and even then the manual transition stays", "MANUAL", c.db.loops().selection(id)!!.selectionType)
        c.scanManager.cancel()
    }

    @Test
    fun pauseResumeCancelAndRecoveryAfterInterruption() = runBlocking {
        c.scanManager.cancel()
        val ids = (1..4).map { c.db.tracks().insert(Fixtures.track("t_pop_fade_out.ogg", "Q$it")) }
        c.scanManager.start(ScanScope.Tracks(ids), ScanMode.MISSING_ONLY, schedule = false)
        val job = c.db.scans().activeJob()!!
        // Simulate a process death in the middle: one item finished, one left RUNNING/ANALYZING.
        c.db.scans().setItemState(job.id, ids[0], "DONE")
        c.loops.setStatus(ids[0], AnalysisStatus.NO_LOOP)
        c.db.scans().setItemState(job.id, ids[1], "RUNNING")
        c.loops.setStatus(ids[1], AnalysisStatus.ANALYZING)
        c.scanManager.pause()
        assertEquals("PAUSED", c.db.scans().job(job.id)!!.state)
        assertEquals(AnalysisStatus.WAITING, status(ids[1]))
        assertEquals("a paused scan does no work", ListenableWorker.Result.success(), runWorker())
        assertEquals(AnalysisStatus.WAITING, status(ids[2]))
        c.scanManager.resume(schedule = false)
        runWorker()
        assertEquals("finished item from before the interruption is kept, not redone", AnalysisStatus.NO_LOOP, status(ids[0]))
        ids.drop(1).forEach { assertEquals(AnalysisStatus.COMPLETED, status(it)) }
        assertEquals("COMPLETED", c.db.scans().job(job.id)!!.state)

        // cancel: queued tracks return to an honest status
        val more = (1..2).map { c.db.tracks().insert(Fixtures.track("song.flac", "C$it")) }
        c.scanManager.start(ScanScope.Tracks(more), ScanMode.MISSING_ONLY, schedule = false)
        c.scanManager.cancel()
        more.forEach { assertEquals(AnalysisStatus.NOT_ANALYZED, status(it)) }
    }
}

/** The media session that notification, Bluetooth and Android Auto use. */
@RunWith(AndroidJUnit4::class)
class MediaSessionTest {
    private val ctx = Fixtures.targetContext
    private val c get() = (ctx.applicationContext as SeemlessApp).container

    @Test
    fun browseTreeAndPlaybackThroughSession() {
        val id = runBlocking { c.db.tracks().insert(Fixtures.trackWithPlainUri("song.m4a", "Session Song").copy(uri = Fixtures.uri("song.m4a").toString() + "?s=" + System.nanoTime())) }
        val browser = MediaBrowser.Builder(ctx, SessionToken(ctx, ComponentName(ctx, PlaybackService::class.java))).buildAsync().get(20, TimeUnit.SECONDS)
        val main = InstrumentationRegistry.getInstrumentation()
        fun <T> onMain(block: () -> T): T { var r: T? = null; main.runOnMainSync { r = block() }; @Suppress("UNCHECKED_CAST") return r as T }
        try {
            val root = onMain { browser.getLibraryRoot(null) }.get(10, TimeUnit.SECONDS)
            val rootId = root.value!!.mediaId
            val sections = onMain { browser.getChildren(rootId, 0, 50, null) }.get(10, TimeUnit.SECONDS).value!!
            assertEquals(listOf("Songs", "Albums", "Artists", "Playlists", "Seamless repeats"), sections.map { it.mediaMetadata.title.toString() })
            assertTrue(sections.all { it.mediaMetadata.isBrowsable == true })
            val songs = onMain { browser.getChildren("songs", 0, 500, null) }.get(10, TimeUnit.SECONDS).value!!
            val item = songs.first { it.mediaId.startsWith("t:$id:") }
            assertEquals("Session Song", item.mediaMetadata.title.toString())
            assertTrue(item.mediaMetadata.isPlayable == true)
            // play it through the session, like Android Auto does
            main.runOnMainSync {
                browser.setMediaItem(MediaItem.Builder().setMediaId(item.mediaId).build())
                browser.prepare()
                browser.play()
            }
            val deadline = SystemClock.elapsedRealtime() + 10_000
            var playing = false
            while (SystemClock.elapsedRealtime() < deadline && !playing) {
                Thread.sleep(200)
                main.runOnMainSync { playing = browser.isPlaying && browser.playbackState == Player.STATE_READY }
            }
            assertTrue("session playback did not start", playing)
            val cpu0 = Process.getElapsedCpuTime(); val t0 = SystemClock.elapsedRealtime()
            Thread.sleep(8000)
            Fixtures.perf("session playback CPU: ${Process.getElapsedCpuTime() - cpu0} ms over ${SystemClock.elapsedRealtime() - t0} ms wall")
            var pos = 0L
            var title = ""
            main.runOnMainSync { pos = browser.currentPosition; title = browser.mediaMetadata.title.toString(); browser.pause() }
            assertTrue("position $pos", pos > 5000)
            assertEquals("Session Song", title)
        } finally {
            main.runOnMainSync { browser.stop(); browser.release() }
        }
    }
}
