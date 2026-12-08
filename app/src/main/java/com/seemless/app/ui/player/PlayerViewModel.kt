package com.seemless.app.ui.player

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.Player
import com.seemless.app.AppContainer
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.loop.LoopPlaybackState
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.stateIn

data class QueueRow(val index: Int, val uid: Long, val trackId: Long, val title: String, val artist: String)

data class PlayerSnapshot(
    val hasMedia: Boolean = false,
    val trackId: Long? = null,
    val title: String = "",
    val artist: String = "",
    val album: String? = null,
    val isPlaying: Boolean = false,
    val playWhenReady: Boolean = false,
    val durationMs: Long = 0,
    val shuffle: Boolean = false,
    val repeatMode: Int = Player.REPEAT_MODE_OFF,
    val index: Int = 0,
    val queue: List<QueueRow> = emptyList(),
    val error: String? = null,
)

/**
 * UI-side view of the player. Updates are event-driven (Player.Listener); only the position is
 * sampled, and only while a screen that shows it is visible and music is playing.
 */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class PlayerViewModel(private val c: AppContainer) : ViewModel() {
    private val player = c.playback.player
    private val _state = MutableStateFlow(PlayerSnapshot())
    val state: StateFlow<PlayerSnapshot> = _state.asStateFlow()

    val loop: StateFlow<LoopPlaybackState> = c.playback.loops.state

    @OptIn(ExperimentalCoroutinesApi::class)
    val currentTrack: StateFlow<TrackEntity?> = _state
        .flatMapLatest { s -> s.trackId?.let { c.db.tracks().observe(it) } ?: flowOf(null) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) = refresh()
    }

    init {
        player.addListener(listener)
        c.playback.restoreIfNeeded()
        refresh()
    }

    private fun refresh() {
        val item = player.currentMediaItem
        val md = item?.mediaMetadata
        val entries = c.playback.player.queueEntries
        _state.value = PlayerSnapshot(
            hasMedia = item != null,
            trackId = c.playback.player.currentTrackId,
            title = md?.title?.toString().orEmpty(),
            artist = md?.artist?.toString().orEmpty(),
            album = md?.albumTitle?.toString(),
            isPlaying = player.isPlaying,
            playWhenReady = player.playWhenReady,
            durationMs = player.duration.takeIf { it > 0 } ?: 0,
            shuffle = player.shuffleModeEnabled,
            repeatMode = player.repeatMode,
            index = player.currentMediaItemIndex,
            queue = entries.mapIndexed { i, e ->
                QueueRow(i, e.uid, e.trackId, e.item.mediaMetadata.title?.toString().orEmpty(), e.item.mediaMetadata.artist?.toString().orEmpty())
            },
            error = player.playerError?.message,
        )
    }

    fun position(): Long = player.currentPosition

    fun playPause() { if (player.playWhenReady) player.pause() else { if (player.playbackState == Player.STATE_ENDED) player.seekTo(0, 0); player.play() } }
    fun next() = player.seekToNext()
    fun previous() = player.seekToPrevious()
    fun seekTo(ms: Long) = player.seekTo(ms)
    fun toggleShuffle() { player.shuffleModeEnabled = !player.shuffleModeEnabled }
    fun cycleRepeat() {
        player.repeatMode = when (player.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
            Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
            else -> Player.REPEAT_MODE_OFF
        }
        // repeating the whole song and Smart Loop are separate modes: one at a time
        if (player.repeatMode == Player.REPEAT_MODE_ONE && loop.value.enabled) c.playback.loops.setEnabled(false)
    }

    /** How the current song plays: Smart Loop, repeat the whole song, or normally (once, then the queue). */
    fun setSongMode(mode: SongMode) {
        when (mode) {
            SongMode.SMART_LOOP -> { if (player.repeatMode == Player.REPEAT_MODE_ONE) player.repeatMode = Player.REPEAT_MODE_OFF; c.playback.loops.setEnabled(true) }
            SongMode.REPEAT_TRACK -> { c.playback.loops.setEnabled(false); player.repeatMode = Player.REPEAT_MODE_ONE }
            SongMode.NORMAL -> { c.playback.loops.setEnabled(false); if (player.repeatMode == Player.REPEAT_MODE_ONE) player.repeatMode = Player.REPEAT_MODE_OFF }
        }
    }

    /** Plays the current song through once, whatever the mode; the mode applies again from the next song. */
    fun playOnce() = c.playback.loops.playCurrentOnce()
    fun reanalyzeThorough() = c.playback.loops.analyzeCurrent(thorough = true)
    fun playQueueIndex(i: Int) { player.seekTo(i, 0); player.play() }
    fun removeFromQueue(i: Int) = player.removeMediaItem(i)
    fun moveInQueue(from: Int, to: Int) = player.moveMediaItem(from, to)
    fun clearUpcoming() {
        val idx = player.currentMediaItemIndex
        if (idx + 1 < player.mediaItemCount) player.removeMediaItems(idx + 1, player.mediaItemCount)
    }
    fun clearQueue() = player.clearMediaItems()

    // loops
    fun setSeamless(enabled: Boolean) {
        if (enabled && player.repeatMode == Player.REPEAT_MODE_ONE) player.repeatMode = Player.REPEAT_MODE_OFF
        c.playback.loops.setEnabled(enabled)
    }
    fun selectCandidate(rank: Int) = c.playback.loops.selectCandidate(rank)
    fun previewCandidate(rank: Int) = c.playback.loops.previewCandidate(rank)
    fun stopPreview() = c.playback.loops.stopPreview()
    fun revertToAutomatic() = c.playback.loops.revertToAutomatic()
    fun setUnloopable(unloopable: Boolean) = c.playback.loops.setUnloopable(null, unloopable)
    fun reanalyze() = c.playback.loops.analyzeCurrent()
    val upcomingMix: StateFlow<com.seemless.app.playback.PlaybackCore.UpcomingMix?> = c.playback.upcomingMix
    fun previewMix() = c.playback.previewUpcomingMix()
    fun skipMix() = c.playback.skipUpcomingMix()

    override fun onCleared() {
        player.removeListener(listener)
    }
}

enum class SongMode(val label: String, val description: String) {
    SMART_LOOP("Smart Loop", "The intro plays once, then the long loop repeats seamlessly"),
    REPEAT_TRACK("Repeat song", "The whole song plays and starts again from the beginning"),
    NORMAL("Normal", "The whole song plays once, then the next song"),
    ;
    companion object {
        fun of(smartLoop: Boolean, repeatMode: Int) = when {
            smartLoop -> SMART_LOOP
            repeatMode == Player.REPEAT_MODE_ONE -> REPEAT_TRACK
            else -> NORMAL
        }
    }
}

