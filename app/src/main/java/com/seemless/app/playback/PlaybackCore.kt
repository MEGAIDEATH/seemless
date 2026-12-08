package com.seemless.app.playback

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import android.content.Context
import android.os.Bundle
import androidx.annotation.OptIn
import androidx.core.net.toUri
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import com.seemless.app.AppContainer
import com.seemless.app.data.db.SavedQueueEntity
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.PlaybackSnapshot
import com.seemless.app.loop.LoopCoordinator
import com.seemless.app.playback.engine.PcmSources
import com.seemless.app.playback.engine.SeekCalibration
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.core.shuffle.ShuffleEngine
import com.seemless.core.shuffle.ShuffleItem
import com.seemless.core.stats.EndReason
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.launch

/** Builds Media3 items for library tracks (also used for Android Auto browsing). */
object MediaItems {
    fun track(t: TrackEntity, artworkUri: android.net.Uri?, mediaId: String = t.id.toString()): MediaItem {
        val extras = Bundle().apply { putLong(SeemlessPlayer.EXTRA_DURATION_MS, t.durationMs) }
        val md = MediaMetadata.Builder()
            .setTitle(t.title)
            .setArtist(t.displayArtist)
            .setAlbumTitle(t.album)
            .setAlbumArtist(t.albumArtist)
            .setTrackNumber(t.trackNumber)
            .setDiscNumber(t.discNumber)
            .setReleaseYear(t.year)
            .setGenre(t.genre)
            .setComposer(t.composer)
            .setArtworkUri(artworkUri)
            .setIsPlayable(t.playable)
            .setIsBrowsable(false)
            .setMediaType(MediaMetadata.MEDIA_TYPE_MUSIC)
            .setExtras(extras)
            .build()
        return MediaItem.Builder()
            .setMediaId(mediaId)
            .setUri(t.uri.toUri())
            .setMimeType(t.mimeType)
            .setMediaMetadata(md)
            .build()
    }

    fun folder(id: String, title: String, subtitle: String? = null, artworkUri: android.net.Uri? = null, type: Int = MediaMetadata.MEDIA_TYPE_FOLDER_MIXED, extras: Bundle? = null): MediaItem =
        MediaItem.Builder().setMediaId(id).setMediaMetadata(
            MediaMetadata.Builder().setTitle(title).setSubtitle(subtitle).setArtworkUri(artworkUri)
                .setIsBrowsable(true).setIsPlayable(false).setMediaType(type).setExtras(extras).build(),
        ).build()
}

/**
 * Owns the engine, the player and the loop coordinator for the lifetime of the process. The
 * playback service wraps the same player in a media session; the UI drives it directly.
 */
@OptIn(UnstableApi::class)
class PlaybackCore(context: Context, private val c: AppContainer) : PlaybackEvents {
    private val app = context.applicationContext
    val scope = MainScope()
    val engine = SeemlessAudioEngine(app)
    private val shuffleEngine = ShuffleEngine()

    val player: SeemlessPlayer = SeemlessPlayer(
        app, engine, scope, { ids, first -> shuffledOrder(ids, first) },
        gainFor = { id -> c.loudness.gainFor(id) },
        repeatOneAllowed = { loops.repeatOneAllowed() },
        finishInsteadOfNext = { loops.finishCurrentInsteadOfNext() },
        gapless = { gaplessOn },
    )

    @Volatile private var gaplessOn = true

    val loops = LoopCoordinator(
        c.db, c.settings, c.loops, c.analysisRunner, engine, scope,
        play = { player.play() },
        currentPositionMs = { player.currentPositionMsForSave() },
    )

    val equalizer = com.seemless.app.eq.EqualizerController(app, c.settings, engine, scope)

    private val _failures = MutableSharedFlow<String>(extraBufferCapacity = 4)
    /** User-facing playback problems (e.g. an undecodable file that was skipped). */
    val failures: SharedFlow<String> = _failures

    private var saveJob: Job? = null
    private var restored = false

    init {
        player.events = this
        scope.launch { c.settings.settings.collect { gaplessOn = it.gapless } }
        c.loudness.onGainChanged = { id ->
            scope.launch {
                val current = player.currentTrackId ?: return@launch
                if (id == null || id == current) engine.setGain(player.currentToken, c.loudness.gainFor(current))
            }
        }
    }

    suspend fun shuffledOrder(ids: List<Long>, first: Long?): List<Long> {
        val tracks = ids.distinct().chunked(500).flatMap { c.db.tracks().byIds(it) }.associateBy { it.id }
        val items = ids.mapNotNull { tracks[it] }.map { ShuffleItem(it.id, it.artist, it.album, it.skipCount, it.playCount, it.lastPlayedAt) }
        return shuffleEngine.shuffle(items, c.settings.current().shuffle, first).map { it.id }
    }

    /** Plays [tracks] starting at [startIndex]. With [shuffle], the chosen track plays first. */
    fun play(tracks: List<TrackEntity>, startIndex: Int = 0, shuffle: Boolean = false) {
        val playable = tracks.filter { it.playable }
        if (playable.isEmpty()) return
        val start = tracks.getOrNull(startIndex)?.takeIf { it.playable }
        scope.launch {
            if (shuffle) {
                val order = shuffledOrder(playable.map { it.id }, start?.id)
                val byId = playable.associateBy { it.id }
                val items = order.mapNotNull { byId[it] }.map(::item)
                player.setQueue(items, 0, 0, play = true, shuffled = true, originalItems = playable.map(::item))
            } else {
                val idx = start?.let { s -> playable.indexOfFirst { it.id == s.id } }?.coerceAtLeast(0) ?: 0
                player.setQueue(playable.map(::item), idx, 0, play = true, shuffled = false)
            }
        }
    }

    fun item(t: TrackEntity) = MediaItems.track(t, c.artwork.providerUri(t.id))

    /** Which of [tracks] can loop seamlessly (never unanalysed, unloopable or changed files). */
    suspend fun loopableSelection(tracks: List<TrackEntity>): com.seemless.core.playback.LoopableSelection {
        val ok = c.db.loops().loopableTrackIds(com.seemless.loopengine.LOOP_ALGORITHM_VERSION, c.settings.current().useDetectedLoopByDefault).toHashSet()
        return com.seemless.core.playback.LoopableShuffle.select(tracks.map {
            com.seemless.core.playback.LoopCandidate(it.id, it.unloopable, it.id in ok, it.available && it.playable)
        })
    }

    /**
     * "Loopable tracks only" shuffle: a shuffled queue of the songs in [tracks] that loop
     * seamlessly, with seamless looping switched on. Returns the selection so the caller can explain
     * when there are not enough songs (nothing is played then).
     */
    suspend fun playLoopable(tracks: List<TrackEntity>): com.seemless.core.playback.LoopableSelection {
        val sel = loopableSelection(tracks)
        if (!sel.enough) return sel
        val ids = sel.eligible.toHashSet()
        if (!c.settings.current().seamlessEnabled) c.settings.update { it.copy(seamlessEnabled = true) }
        play(tracks.filter { it.id in ids }, -1, shuffle = true)
        return sel
    }

    fun playNext(t: TrackEntity) {
        val at = if (player.mediaItemCount == 0) 0 else player.currentMediaItemIndex + 1
        player.addMediaItem(at, item(t))
        if (player.mediaItemCount == 1) player.prepare()
    }

    fun addToQueue(t: TrackEntity) {
        player.addMediaItem(item(t))
        if (player.mediaItemCount == 1) player.prepare()
    }

    // ------------------------------------------------------------ PlaybackEvents

    override fun onTrackStarted(token: Long, trackId: Long, durationMs: Long, playing: Boolean, previousEnd: EndReason) {
        c.listening.onTrackStarted(trackId, previousEnd) { engine.isPlaying || player.playWhenReady }
        loops.onTrackStarted(token, trackId)
        // an unmeasured track is measured in the background; its gain then glides in (no jump)
        if (!c.loudness.isMeasured(trackId)) scope.launch(c.analysisRunner.dispatcher) {
            val t = c.db.tracks().byId(trackId) ?: return@launch
            c.loudness.measureIfNeeded(t)
        }
        // Measure the decoder's seek offset in the background so loop transitions never wait for it.
        scope.launch(c.analysisRunner.dispatcher) {
            val uri = c.db.tracks().byId(trackId)?.uri?.toUri() ?: return@launch
            if (!SeekCalibration.isKnown(uri) && PcmSources.pathFor(app, uri) == PcmSources.Path.MEDIA_CODEC) SeekCalibration.offsetFor(app, uri)
        }
        scheduleSave()
    }

    override fun onPlayingChanged(playing: Boolean) {
        c.listening.onPlayingChanged(playing)
        if (!playing) scheduleSave(0)
    }

    override fun onQueueEnded(reason: EndReason) {
        c.listening.onSessionEnded(reason)
        scheduleSave(0)
    }

    override fun onQueueChanged() = scheduleSave()

    override fun onTrackFailed(trackId: Long, message: String) {
        _failures.tryEmit("Skipped a track: $message")
    }

    override fun onLoopTransition() {
        loops.onLoopTransition()
        c.listening.onLoopPass()
    }

    // ------------------------------------------------------------ queue persistence

    private fun scheduleSave(delayMs: Long = 1500) {
        if (!restored) return
        saveJob?.cancel()
        saveJob = scope.launch {
            delay(delayMs)
            saveNow()
        }
    }

    /** Saves queue and position. Player state is read on the main thread; storage happens off it. */
    suspend fun saveNow() {
        val (entries, snapshot, original) = withContext(Dispatchers.Main.immediate) {
            val e = player.queueEntries
            Triple(e, PlaybackSnapshot(player.currentIndexInQueue, player.currentPositionMsForSave(), player.repeatMode, player.shuffleModeEnabled),
                player.originalOrderUids ?: e.map { it.uid })
        }
        val originalPos = original.withIndex().associate { it.value to it.index }
        c.db.queue().replace(entries.mapIndexed { i, e -> SavedQueueEntity(i, e.trackId, originalPos[e.uid] ?: i) }.filter { it.trackId > 0 })
        c.settings.savePlayback(snapshot)
    }

    /** Restores the last queue (without starting playback) once per process. */
    fun restoreIfNeeded() {
        if (restored) return
        scope.launch {
            try {
                if (player.mediaItemCount > 0 || !c.settings.current().restoreQueue) return@launch
                val saved = c.db.queue().load()
                if (saved.isEmpty()) return@launch
                val tracks = saved.map { it.trackId }.distinct().chunked(500).flatMap { c.db.tracks().byIds(it) }.associateBy { it.id }
                val inOrder = saved.mapNotNull { s -> tracks[s.trackId]?.takeIf { it.available } }
                if (inOrder.isEmpty()) return@launch
                val snap = c.settings.playback()
                val original = saved.sortedBy { it.originalPosition }.mapNotNull { s -> tracks[s.trackId]?.takeIf { it.available } }
                player.setQueue(inOrder.map(::item), snap.index.coerceIn(0, inOrder.size - 1), snap.positionMs, play = false, shuffled = snap.shuffle,
                    originalItems = if (snap.shuffle) original.map(::item) else null, prepare = false)
                player.repeatMode = snap.repeatMode
            } finally {
                restored = true
            }
        }
    }
}
