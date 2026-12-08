package com.seemless.app.smart

import android.content.Context
import androidx.core.net.toUri
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.SmartPlaylistEntity
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.ContentInput
import com.seemless.core.library.LoopState
import com.seemless.core.library.SmartField
import com.seemless.core.library.SmartPlaylist
import com.seemless.core.library.SmartPlaylists
import com.seemless.core.library.TrackFacts
import com.seemless.core.metadata.TagReader
import com.seemless.core.scan.AnalysisStatus
import com.seemless.loopengine.LOOP_ALGORITHM_VERSION
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import java.util.UUID

/**
 * Smart playlists: built-in ones plus the user's own, evaluated against the current library each
 * time they are opened (so they follow every change: plays, ratings, loops, new songs).
 */
class SmartPlaylistRepository(private val context: Context, private val db: SeemlessDatabase, private val settings: SettingsRepository) {

    val custom: Flow<List<SmartPlaylist>> = db.smart().observeAll().map { list -> list.mapNotNull { SmartPlaylists.fromJson(it.id, it.json) } }

    suspend fun get(id: String): SmartPlaylist? =
        SmartPlaylists.BUILT_IN.firstOrNull { it.id == id } ?: db.smart().get(id)?.let { SmartPlaylists.fromJson(it.id, it.json) }

    suspend fun save(p: SmartPlaylist): String = withContext(Dispatchers.IO) {
        val id = p.id.takeIf { it.isNotBlank() && !it.startsWith("b:") } ?: ("u:" + UUID.randomUUID())
        db.smart().upsert(SmartPlaylistEntity(id, SmartPlaylists.toJson(p), System.currentTimeMillis()))
        id
    }

    suspend fun delete(id: String) = db.smart().delete(id)

    /** The tracks of [p] right now. */
    suspend fun tracks(p: SmartPlaylist): List<TrackEntity> = withContext(Dispatchers.IO) {
        val all = db.tracks().allAvailable().filter { it.playable }
        if (p.rules.any { it.field == SmartField.HAS_LYRICS }) fillLyricsFlags(all)
        val fresh = if (p.rules.any { it.field == SmartField.HAS_LYRICS }) db.tracks().allAvailable().filter { it.playable } else all
        val byId = fresh.associateBy { it.id }
        SmartPlaylists.evaluate(p, facts(fresh)).mapNotNull { byId[it.id] }
    }

    suspend fun count(p: SmartPlaylist): Int = tracks(p).size

    suspend fun facts(tracks: List<TrackEntity>): List<TrackFacts> {
        val s = settings.current()
        val loopable = db.loops().loopableTrackIds(LOOP_ALGORITHM_VERSION, s.useDetectedLoopByDefault).toHashSet()
        val status = db.loops().statuses().associate { it.trackId to it.status }
        val manualArt = db.artwork().all().filter { it.filePath != null }.map { it.albumKey }.toHashSet()
        return tracks.map { t ->
            val ls = when {
                t.unloopable -> LoopState.UNLOOPABLE
                t.id in loopable -> LoopState.LOOPABLE
                status[t.id] == AnalysisStatus.NO_LOOP.name -> LoopState.NO_LOOP
                status[t.id] == AnalysisStatus.FAILED.name -> LoopState.FAILED
                else -> LoopState.AWAITING
            }
            TrackFacts(
                t.id, t.title, t.artist, t.album, t.albumArtist, t.genre, t.codec, t.sampleRate, t.bitDepth, t.rating, t.favorite, t.disliked,
                t.playCount, t.skipCount, t.dateAdded, t.lastPlayedAt, ls, t.hasLyrics,
                t.hasEmbeddedArt || t.albumKey in manualArt || "track:${t.id}" in manualArt,
            )
        }
    }

    /** Reads embedded lyrics presence for tracks scanned before it was recorded (once per track). */
    private suspend fun fillLyricsFlags(tracks: List<TrackEntity>) {
        for (t in tracks) if (t.hasLyrics == null) {
            val has = runCatching { ContentInput.open(context, t.uri.toUri()).use { TagReader.read(it).lyrics.isNotEmpty() } }.getOrNull() ?: continue
            db.tracks().setHasLyrics(t.id, has)
        }
    }
}
