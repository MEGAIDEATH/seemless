package com.seemless.app.stats

import com.seemless.app.data.db.ListeningEventEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.core.stats.EndReason
import com.seemless.core.stats.HistoryEntry
import com.seemless.core.stats.ListeningEvent
import com.seemless.core.stats.ListeningPatternAnalyzer
import com.seemless.core.stats.PatternResult
import com.seemless.core.stats.PlaybackSessionTracker
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId

/**
 * Turns playback into skip counts and (optionally) a local listening history. Nothing here ever
 * leaves the device. Skip counts feed the shuffle engine; the history feeds time-of-day patterns
 * and can be switched off and cleared in Settings.
 */
class ListeningRepository(
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
    private val scope: CoroutineScope,
) {
    private val tracker = PlaybackSessionTracker()

    fun onTrackStarted(trackId: Long, durationMs: Long, playing: Boolean, previousEnd: EndReason) {
        tracker.onTrackStarted(trackId, durationMs, playing, previousEnd)?.let(::persist)
    }

    fun onPlayingChanged(playing: Boolean) = tracker.onPlayingChanged(playing)

    fun onSessionEnded(reason: EndReason) {
        tracker.close(reason)?.let(::persist)
    }

    private fun persist(e: ListeningEvent) {
        scope.launch(Dispatchers.IO) {
            if (e.skipped) db.tracks().incrementSkip(e.trackId)
            if (!settings.current().historyEnabled) return@launch
            if (e.meaningful || e.completed) db.tracks().incrementPlay(e.trackId, e.endedAt)
            if (e.listenedMs <= 0 && !e.skipped) return@launch
            val dt = Instant.ofEpochMilli(e.startedAt).atZone(ZoneId.systemDefault())
            runCatching {
                db.stats().insert(
                    ListeningEventEntity(
                        trackId = e.trackId, startedAt = e.startedAt, endedAt = e.endedAt, listenedMs = e.listenedMs,
                        durationMs = e.trackDurationMs, completed = e.completed, skipped = e.skipped, meaningful = e.meaningful,
                        localHour = dt.hour, dayOfWeek = dt.dayOfWeek.value,
                    ),
                )
            }
        }
    }

    suspend fun patterns(): PatternResult = withContext(Dispatchers.Default) {
        val since = System.currentTimeMillis() - 180L * 86_400_000
        val rows = db.stats().since(since)
        ListeningPatternAnalyzer().analyze(rows.map { HistoryEntry(it.trackId, it.startedAt, it.listenedMs, it.completed, it.skipped) })
    }

    suspend fun clearHistory() = withContext(Dispatchers.IO) {
        db.stats().clear()
        db.tracks().resetPlayStats()
    }

    suspend fun resetSkips(trackId: Long?) = withContext(Dispatchers.IO) {
        if (trackId == null) db.tracks().resetAllSkips() else db.tracks().resetSkips(trackId)
    }
}
