package com.seemless.app.stats

import com.seemless.app.data.db.ListenEntity
import com.seemless.app.data.db.OpenListenEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.recap.RecapRepository
import com.seemless.app.scrobble.ScrobbleRepository
import com.seemless.core.recap.ListenRecord
import com.seemless.core.recap.ListenTracker
import com.seemless.core.recap.TrackSnapshot
import com.seemless.core.stats.EndReason
import com.seemless.core.stats.HistoryEntry
import com.seemless.core.stats.ListeningPatternAnalyzer
import com.seemless.core.stats.PatternResult
import com.seemless.core.text.TextKey
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Records what is actually heard. Every listen becomes one row in `listens` (the source of truth
 * for recaps, achievements and scrobbling); skip counts feed the shuffle engine. The listen in
 * progress is checkpointed every 15 seconds while playing, so after a crash or a killed process the
 * time heard is recovered on the next start instead of being lost or invented.
 *
 * All callbacks arrive on the main thread; storage happens on IO.
 */
class ListeningRepository(
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
    private val scope: CoroutineScope,
    private val recaps: RecapRepository,
    private val scrobbles: ScrobbleRepository,
) {
    private val tracker = ListenTracker()
    private val writeLock = Mutex()
    private var checkpointJob: Job? = null
    private var recovered = false

    init {
        scope.launch(Dispatchers.IO) { recoverOpenListen() }
    }

    private suspend fun recoverOpenListen() = writeLock.withLock {
        if (recovered) return@withLock
        recovered = true
        val open = db.listens().open() ?: return@withLock
        ListenTracker.recover(open.json)?.let { (r, pass) -> persistLocked(r, pass) }
        db.listens().clearOpen()
    }

    /**
     * A track was loaded. The previous listen closes at once; the new one opens when the track's
     * details have been read ([isPlaying] tells whether audio is playing by then).
     */
    fun onTrackStarted(trackId: Long, previousEnd: EndReason, isPlaying: () -> Boolean) {
        tracker.close(previousEnd)?.let(::persist)
        scope.launch(Dispatchers.Main.immediate) {
            val track = withContext(Dispatchers.IO) { db.tracks().byId(trackId) } ?: return@launch
            tracker.start(snapshot(track), isPlaying(), EndReason.STOPPED)?.let(::persist)
            checkpointSoon()
            if (isPlaying()) launch(Dispatchers.IO) { scrobbles.nowPlaying(track) }
        }
    }

    fun onPlayingChanged(playing: Boolean) {
        tracker.onPlayingChanged(playing)
        checkpointSoon()
    }

    /** A seamless loop jumped back to its start: one pass through the loop was heard. */
    fun onLoopPass() {
        tracker.onLoopPass()?.let(::persist)
        checkpointSoon()
    }

    fun onSessionEnded(reason: EndReason) {
        tracker.close(reason)?.let(::persist)
        scope.launch(Dispatchers.IO) { writeLock.withLock { db.listens().clearOpen() } }
    }

    private fun snapshot(t: TrackEntity) = TrackSnapshot(
        t.id, t.quickHash ?: TextKey.track(t.artist, t.title), t.title, t.artist, t.album, t.albumArtist, t.genre, t.trackNumber, t.durationMs,
    )

    private fun persist(closed: Pair<ListenRecord, Int>) {
        scope.launch(Dispatchers.IO) { writeLock.withLock { persistLocked(closed.first, closed.second) } }
    }

    private suspend fun persistLocked(r: ListenRecord, pass: Int) {
        if (r.skipped) r.localTrackId?.let { db.tracks().incrementSkip(it) }
        if (r.meaningful) r.localTrackId?.let { db.tracks().incrementPlay(it, r.startedAt + r.listenedMs) }
        val track = r.localTrackId?.let { db.tracks().byId(it) }
        scrobbles.enqueue(r, track?.trackNumber)
        if (!settings.current().historyEnabled) return
        val e = ListenEntity(
            id = r.id, trackId = r.localTrackId, trackKey = r.trackKey, title = r.title, artist = r.artist, album = r.album,
            albumArtist = r.albumArtist, genre = r.genre, trackNumber = track?.trackNumber, startedAt = r.startedAt,
            utcOffsetSeconds = r.utcOffsetSeconds, localDate = r.localDate.toString(), listenedMs = r.listenedMs,
            durationMs = r.durationMs, completed = r.completed, skipped = r.skipped, loopPass = pass, platform = "android",
        )
        if (db.listens().insert(e) != -1L) recaps.onListen(r)
    }

    /** Saves the open listen now and every 15 s while audio plays. */
    private fun checkpointSoon() {
        checkpointJob?.cancel()
        checkpointJob = scope.launch(Dispatchers.Main.immediate) {
            while (isActive) {
                val json = tracker.checkpoint()
                withContext(Dispatchers.IO) {
                    writeLock.withLock {
                        if (json == null) db.listens().clearOpen()
                        else if (settings.current().historyEnabled) db.listens().saveOpen(OpenListenEntity(0, json, System.currentTimeMillis()))
                    }
                }
                if (json == null) break
                delay(15_000)
            }
        }
    }

    suspend fun patterns(): PatternResult = withContext(Dispatchers.Default) {
        val since = System.currentTimeMillis() - 180L * 86_400_000
        val rows = db.listens().since(since)
        ListeningPatternAnalyzer().analyze(rows.mapNotNull { r -> r.trackId?.let { HistoryEntry(it, r.startedAt, r.listenedMs, r.completed, r.skipped) } })
    }

    /**
     * Clears the listening history. Daily, weekly and monthly recaps are derived from it and go with it.
     * Archived yearly recaps and unlocked achievements are kept unless [alsoArchives] is true.
     */
    suspend fun clearHistory(alsoArchives: Boolean) = withContext(Dispatchers.IO) {
        writeLock.withLock {
            db.listens().clear()
            db.listens().clearOpen()
            db.tracks().resetPlayStats()
            recaps.clearDerived(alsoArchives)
        }
    }

    suspend fun resetSkips(trackId: Long?) = withContext(Dispatchers.IO) {
        if (trackId == null) db.tracks().resetAllSkips() else db.tracks().resetSkips(trackId)
    }
}
