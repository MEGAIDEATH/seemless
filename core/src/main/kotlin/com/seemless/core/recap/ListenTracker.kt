package com.seemless.core.recap

import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import com.seemless.core.stats.EndReason
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

/** What is known about the playing track when a listen starts (copied into the record). */
data class TrackSnapshot(
    val trackId: Long?, val trackKey: String, val title: String, val artist: String?, val album: String?,
    val albumArtist: String?, val genre: String?, val trackNumber: Int?, val durationMs: Long,
)

/**
 * Turns playback events into [ListenRecord]s. Time accumulates only while audio plays (pauses and
 * buffering are excluded; seeking adds nothing), each pass of a seamless loop is its own listen,
 * and the open listen can be saved as JSON at any moment so a killed app loses at most the time
 * since the last checkpoint.
 */
class ListenTracker(
    private val clock: () -> Long = System::currentTimeMillis,
    private val zone: () -> ZoneId = ZoneId::systemDefault,
) {
    private class Open(
        val id: String, val track: TrackSnapshot, val startedAt: Long, val offset: Int, var listened: Long,
        var playingSince: Long?, val loopPass: Int,
    )

    private var open: Open? = null

    val isOpen: Boolean get() = open != null
    val currentLoopPass: Int get() = open?.loopPass ?: 0

    /** A new track starts: closes the previous listen with [previousEnd] and returns it. */
    fun start(track: TrackSnapshot, playing: Boolean, previousEnd: EndReason): Pair<ListenRecord, Int>? {
        val closed = close(previousEnd)
        open = newOpen(track, playing, 0)
        return closed
    }

    fun onPlayingChanged(playing: Boolean) {
        val o = open ?: return
        val now = clock()
        if (playing && o.playingSince == null) o.playingSince = now
        if (!playing && o.playingSince != null) { o.listened += now - o.playingSince!!; o.playingSince = null }
    }

    /** The seamless loop jumped back to its start: the pass just heard is a complete listen. */
    fun onLoopPass(): Pair<ListenRecord, Int>? {
        val o = open ?: return null
        val playing = o.playingSince != null
        val closed = close(EndReason.COMPLETED)
        open = newOpen(o.track, playing, o.loopPass + 1)
        return closed
    }

    /** Closes the open listen; returns it with its loop pass, or null if nothing was heard. */
    fun close(reason: EndReason): Pair<ListenRecord, Int>? {
        val o = open ?: return null
        open = null
        val now = clock()
        val listened = o.listened + (o.playingSince?.let { now - it } ?: 0)
        if (listened <= 0) return null
        val dur = o.track.durationMs
        val completed = reason == EndReason.COMPLETED || (dur > 0 && listened >= dur * 9 / 10)
        // only Next pressed within the first 20 seconds of listening abandons the song as a skip;
        // Previous, choosing another song, pausing, seeking and interruptions never count
        val skipped = reason == EndReason.USER_NEXT && !completed && o.loopPass == 0 && listened < SkipRule.THRESHOLD_MS
        val t = o.track
        return ListenRecord(o.id, t.trackKey, t.title, t.artist, t.album, t.albumArtist, t.genre, o.startedAt, o.offset, listened, dur, completed, skipped, t.trackId) to o.loopPass
    }

    private fun newOpen(track: TrackSnapshot, playing: Boolean, pass: Int): Open {
        val now = clock()
        return Open(UUID.randomUUID().toString(), track, now, zone().rules.getOffset(Instant.ofEpochMilli(now)).totalSeconds, 0, if (playing) now else null, pass)
    }

    /** The open listen as JSON (time heard so far included), or null. */
    fun checkpoint(): String? {
        val o = open ?: return null
        val listened = o.listened + (o.playingSince?.let { clock() - it } ?: 0)
        val t = o.track
        return Json.write(linkedMapOf(
            "id" to o.id, "startedAt" to o.startedAt, "offset" to o.offset, "listened" to listened, "pass" to o.loopPass,
            "trackId" to t.trackId, "trackKey" to t.trackKey, "title" to t.title, "artist" to t.artist, "album" to t.album,
            "albumArtist" to t.albumArtist, "genre" to t.genre, "trackNumber" to t.trackNumber, "durationMs" to t.durationMs,
        ), indent = null)
    }

    companion object {
        /** A listen left open by a process that died: recorded with the time heard up to its last checkpoint. */
        @Suppress("UNCHECKED_CAST")
        fun recover(json: String): Pair<ListenRecord, Int>? = runCatching {
            val o = JsonObj(Json.parse(json) as Map<String, Any?>)
            val listened = o.long("listened") ?: 0
            if (listened <= 0) return null
            val dur = o.long("durationMs") ?: 0
            ListenRecord(o.str("id")!!, o.str("trackKey")!!, o.str("title") ?: "", o.str("artist"), o.str("album"), o.str("albumArtist"), o.str("genre"),
                o.long("startedAt")!!, o.int("offset") ?: 0, listened, dur, dur > 0 && listened >= dur * 9 / 10, false, o.long("trackId")) to (o.int("pass") ?: 0)
        }.getOrNull()
    }
}

/** When leaving a song counts as a skip (same on every platform). */
object SkipRule {
    const val THRESHOLD_MS = 20_000L
}
