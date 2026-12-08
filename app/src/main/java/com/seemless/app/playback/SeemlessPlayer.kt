package com.seemless.app.playback

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.os.Looper
import androidx.annotation.OptIn
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import com.seemless.app.playback.engine.PcmSources
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.core.stats.EndReason
import com.seemless.loopengine.PcmSourceFactory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Events the rest of the app reacts to (statistics, loops, queue persistence). */
interface PlaybackEvents {
    fun onTrackStarted(token: Long, trackId: Long, durationMs: Long, playing: Boolean, previousEnd: EndReason)
    fun onPlayingChanged(playing: Boolean)
    fun onQueueEnded(reason: EndReason)
    fun onQueueChanged()
    fun onTrackFailed(trackId: Long, message: String)
    fun onLoopTransition() {}
}

/** Supplies a shuffled order of track ids (uses skip statistics; may hit the database). */
typealias ShuffleProvider = suspend (trackIds: List<Long>, firstTrackId: Long?) -> List<Long>

/**
 * Media3 [Player] backed by [SeemlessAudioEngine]. Implementing it as a [SimpleBasePlayer] gives the
 * custom engine first-class MediaSession support: notification, lock screen, Bluetooth/headset
 * buttons, Android Auto and in-app controllers all drive the same player.
 *
 * The queue is kept in play order. Turning shuffle on physically reorders the upcoming tracks with
 * Seemless's shuffle engine (keeping the current track) and remembers the original order, so turning
 * shuffle off restores it.
 */
@OptIn(UnstableApi::class)
class SeemlessPlayer(
    private val context: Context,
    private val engine: SeemlessAudioEngine,
    private val scope: CoroutineScope,
    private val shuffler: ShuffleProvider,
    /** Loudness-normalisation gain for a track, known before it starts (in-memory, main thread safe). */
    private val gainFor: (trackId: Long) -> Float = { 1f },
    /** False when the current song is marked unloopable: repeat-one then moves on instead. */
    private val repeatOneAllowed: () -> Boolean = { true },
    /**
     * Called for Next while the current song is looping seamlessly. Returns true when it took the
     * command (the loop is released so the song finishes, then the queue moves on); false to skip
     * normally. Every Next path (app, notification, headset, Bluetooth, Android Auto) lands here.
     */
    private val finishInsteadOfNext: () -> Boolean = { false },
    /** Gapless playback: the next track starts at the exact last sample of the current one. */
    private val gapless: () -> Boolean = { true },
) : SimpleBasePlayer(Looper.getMainLooper()) {

    data class Entry(val uid: Long, val trackId: Long, val item: MediaItem, val durationMs: Long)

    var events: PlaybackEvents? = null

    private val queue = ArrayList<Entry>()
    private var originalOrder: List<Long>? = null // uids before shuffle
    private var index = 0
    private var playWhenReady = false
    private var playbackState = Player.STATE_IDLE
    private var repeat = Player.REPEAT_MODE_OFF
    private var shuffle = false
    private var error: PlaybackException? = null
    private var loadToken = 0L
    private var tokenSeq = 0L
    /** The track offered to the engine for a gapless start: (token, queue uid). */
    private var offeredNext: Pair<Long, Long>? = null
    private var pendingPositionMs = 0L
    private var nextUid = 1L
    private var consecutiveFailures = 0

    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var focusRequest: AudioFocusRequest? = null
    private var hasFocus = false
    private var pausedByTransientLoss = false
    private var noisyRegistered = false

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            if (i.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) setPlayWhenReady(false)
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> { pausedByTransientLoss = false; hasFocus = false; applyPlayWhenReady(false) }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> { if (playWhenReady) { pausedByTransientLoss = true; applyPlayWhenReady(false, keepIntent = true) } }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> engine.setVolume(0.2f)
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasFocus = true
                engine.setVolume(1f)
                if (pausedByTransientLoss) { pausedByTransientLoss = false; applyPlayWhenReady(true) }
            }
        }
    }

    init {
        engine.listener = object : SeemlessAudioEngine.Listener {
            override fun onPlayingChanged(playing: Boolean) {
                events?.onPlayingChanged(playing)
                invalidateState()
            }

            override fun onEnded(token: Long) {
                if (token == loadToken) onTrackCompleted()
            }

            override fun onError(token: Long, error: Throwable) {
                if (token == loadToken) onTrackError(error)
            }

            override fun onLoopTransition(token: Long) {
                if (token == loadToken) events?.onLoopTransition()
            }

            override fun onNearEnd(token: Long) {
                if (token == loadToken) offerNext()
            }

            override fun onGaplessAdvance(from: Long, to: Long) {
                val o = offeredNext
                offeredNext = null
                if (from != loadToken || o == null || o.first != to) return
                val i = queue.indexOfFirst { it.uid == o.second }
                if (i < 0) return
                consecutiveFailures = 0
                index = i
                loadToken = to
                pendingPositionMs = 0
                val e = queue[i]
                events?.onTrackStarted(to, e.trackId, e.durationMs, true, EndReason.COMPLETED)
                invalidateState()
            }
        }
    }

    // ------------------------------------------------------------------ public helpers (main thread)

    val currentTrackId: Long? get() = queue.getOrNull(index)?.trackId
    val currentToken: Long get() = loadToken
    val queueEntries: List<Entry> get() = queue.toList()
    val currentIndexInQueue: Int get() = index

    /** Replaces the queue in the given order; [shuffled] marks it as already shuffled. */
    val originalOrderUids: List<Long>? get() = originalOrder

    fun setQueue(
        items: List<MediaItem>, startIndex: Int, startPositionMs: Long, play: Boolean, shuffled: Boolean,
        originalItems: List<MediaItem>? = null, prepare: Boolean = true,
    ) {
        withdrawNext()
        val reason = if (queue.isNotEmpty()) EndReason.USER_SELECTED else EndReason.STOPPED
        queue.clear()
        items.forEach { queue += entryOf(it) }
        shuffle = shuffled
        originalOrder = if (shuffled && originalItems != null) {
            val byTrack = queue.groupBy { it.trackId }.mapValues { it.value.toMutableList() }
            originalItems.mapNotNull { mi -> mi.mediaId.toLongOrNull()?.let { byTrack[it]?.removeFirstOrNull()?.uid } }
        } else null
        index = startIndex.coerceIn(0, (queue.size - 1).coerceAtLeast(0))
        error = null
        playWhenReady = play
        if (play) requestFocus()
        when {
            queue.isEmpty() -> { engine.stop(); playbackState = Player.STATE_ENDED }
            !play && !prepare -> { playbackState = Player.STATE_IDLE; pendingPositionMs = startPositionMs }
            else -> loadCurrent(startPositionMs, play, reason)
        }
        events?.onQueueChanged()
        invalidateState()
    }

    fun currentPositionMsForSave(): Long = if (engine.token == loadToken && engine.isLoaded) engine.positionMs() else pendingPositionMs

    // ------------------------------------------------------------------ SimpleBasePlayer

    override fun getState(): SimpleBasePlayer.State {
        val commands = Player.Commands.Builder().addAll(
            Player.COMMAND_PLAY_PAUSE, Player.COMMAND_PREPARE, Player.COMMAND_STOP,
            Player.COMMAND_SEEK_TO_DEFAULT_POSITION, Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
            Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM, Player.COMMAND_SEEK_TO_PREVIOUS,
            Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_MEDIA_ITEM,
            Player.COMMAND_SET_REPEAT_MODE, Player.COMMAND_SET_SHUFFLE_MODE, Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
            Player.COMMAND_GET_TIMELINE, Player.COMMAND_GET_METADATA, Player.COMMAND_SET_MEDIA_ITEM,
            Player.COMMAND_CHANGE_MEDIA_ITEMS, Player.COMMAND_GET_AUDIO_ATTRIBUTES, Player.COMMAND_RELEASE,
        ).build()
        val playlist = queue.map { e ->
            SimpleBasePlayer.MediaItemData.Builder(e.uid).setMediaItem(e.item).setDurationUs(if (e.durationMs > 0) e.durationMs * 1000 else C.TIME_UNSET)
                .setIsSeekable(true).build()
        }
        val b = SimpleBasePlayer.State.Builder()
            .setAvailableCommands(commands)
            .setPlayWhenReady(playWhenReady, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setPlaylist(playlist)
            .setRepeatMode(repeat)
            .setShuffleModeEnabled(shuffle)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build())
            .setPlayerError(error)
        if (queue.isEmpty()) {
            b.setPlaybackState(if (playbackState == Player.STATE_ENDED) Player.STATE_ENDED else Player.STATE_IDLE)
        } else {
            b.setPlaybackState(playbackState)
            b.setCurrentMediaItemIndex(index)
            b.setContentPositionMs(SimpleBasePlayer.PositionSupplier { currentPositionMsForSave() })
        }
        return b.build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        applyPlayWhenReady(playWhenReady)
        return Futures.immediateVoidFuture()
    }

    private fun applyPlayWhenReady(play: Boolean, keepIntent: Boolean = false) {
        if (play) {
            if (!requestFocus()) return
            playWhenReady = true
            if (playbackState == Player.STATE_IDLE && queue.isNotEmpty()) {
                loadCurrent(pendingPositionMs, true, EndReason.STOPPED)
            } else engine.play()
            registerNoisy(true)
        } else {
            if (!keepIntent) pausedByTransientLoss = false
            playWhenReady = false
            pendingPositionMs = currentPositionMsForSave()
            engine.pause()
            registerNoisy(false)
        }
        invalidateState()
    }

    override fun handlePrepare(): ListenableFuture<*> {
        if (queue.isNotEmpty() && (playbackState == Player.STATE_IDLE || error != null)) {
            error = null
            loadCurrent(pendingPositionMs, playWhenReady, EndReason.STOPPED)
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleStop(): ListenableFuture<*> {
        pendingPositionMs = currentPositionMsForSave()
        events?.onQueueEnded(EndReason.STOPPED)
        engine.stop()
        playbackState = Player.STATE_IDLE
        registerNoisy(false)
        abandonFocus()
        return Futures.immediateVoidFuture()
    }

    override fun handleRelease(): ListenableFuture<*> {
        events?.onQueueEnded(EndReason.STOPPED)
        engine.stop()
        registerNoisy(false)
        abandonFocus()
        return Futures.immediateVoidFuture()
    }

    override fun handleSetMediaItems(mediaItems: List<MediaItem>, startIndex: Int, startPositionMs: Long): ListenableFuture<*> {
        val start = if (startIndex == C.INDEX_UNSET) 0 else startIndex
        val pos = if (startPositionMs == C.TIME_UNSET) 0 else startPositionMs
        withdrawNext()
        val reason = if (queue.isNotEmpty()) EndReason.USER_SELECTED else EndReason.STOPPED
        queue.clear()
        mediaItems.forEach { queue += entryOf(it) }
        originalOrder = null
        index = start.coerceIn(0, (queue.size - 1).coerceAtLeast(0))
        error = null
        if (queue.isEmpty()) {
            engine.stop(); playbackState = Player.STATE_ENDED
        } else if (playbackState != Player.STATE_IDLE || playWhenReady) {
            loadCurrent(pos, playWhenReady, reason)
        } else {
            pendingPositionMs = pos
        }
        if (shuffle && queue.size > 1) reshuffle(keepCurrent = true)
        events?.onQueueChanged()
        return Futures.immediateVoidFuture()
    }

    override fun handleAddMediaItems(index: Int, mediaItems: List<MediaItem>): ListenableFuture<*> {
        withdrawNext()
        val at = index.coerceIn(0, queue.size)
        val wasEmpty = queue.isEmpty()
        val entries = mediaItems.map { entryOf(it) }
        queue.addAll(at, entries)
        originalOrder = originalOrder?.let { it + entries.map { e -> e.uid } }
        if (!wasEmpty && at <= this.index) this.index += entries.size
        if (wasEmpty) {
            this.index = 0
            playbackState = Player.STATE_IDLE
            pendingPositionMs = 0
        }
        events?.onQueueChanged()
        return Futures.immediateVoidFuture()
    }

    override fun handleRemoveMediaItems(fromIndex: Int, toIndex: Int): ListenableFuture<*> {
        withdrawNext()
        val removingCurrent = this.index in fromIndex until toIndex
        val removed = queue.subList(fromIndex, toIndex).map { it.uid }.toSet()
        queue.subList(fromIndex, toIndex).clear()
        originalOrder = originalOrder?.filter { it !in removed }
        when {
            queue.isEmpty() -> {
                events?.onQueueEnded(EndReason.STOPPED)
                engine.stop(); index = 0; playbackState = Player.STATE_ENDED
            }
            removingCurrent -> {
                index = fromIndex.coerceAtMost(queue.size - 1)
                loadCurrent(0, playWhenReady, EndReason.USER_SELECTED)
            }
            this.index >= toIndex -> this.index -= (toIndex - fromIndex)
        }
        events?.onQueueChanged()
        return Futures.immediateVoidFuture()
    }

    override fun handleMoveMediaItems(fromIndex: Int, toIndex: Int, newIndex: Int): ListenableFuture<*> {
        withdrawNext()
        val current = queue.getOrNull(index)
        val block = ArrayList(queue.subList(fromIndex, toIndex))
        queue.subList(fromIndex, toIndex).clear()
        val insertAt = newIndex.coerceIn(0, queue.size)
        queue.addAll(insertAt, block)
        if (current != null) index = queue.indexOf(current).coerceAtLeast(0)
        events?.onQueueChanged()
        return Futures.immediateVoidFuture()
    }

    override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
        if (queue.isEmpty()) return Futures.immediateVoidFuture()
        if ((seekCommand == Player.COMMAND_SEEK_TO_NEXT || seekCommand == Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM) &&
            error == null && finishInsteadOfNext()
        ) return Futures.immediateVoidFuture()
        val target = if (mediaItemIndex == C.INDEX_UNSET) index else mediaItemIndex.coerceIn(0, queue.size - 1)
        val pos = if (positionMs == C.TIME_UNSET) 0 else positionMs
        if (target == index && playbackState != Player.STATE_IDLE && playbackState != Player.STATE_ENDED && error == null) {
            pendingPositionMs = pos
            engine.seekTo(loadToken, pos)
        } else {
            val reason = when (seekCommand) {
                Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> EndReason.USER_NEXT
                Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> EndReason.USER_PREVIOUS
                else -> EndReason.USER_SELECTED
            }
            index = target
            error = null
            loadCurrent(pos, playWhenReady, reason)
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleSetRepeatMode(repeatMode: Int): ListenableFuture<*> {
        withdrawNext()
        repeat = repeatMode
        return Futures.immediateVoidFuture()
    }

    override fun handleSetShuffleModeEnabled(shuffleModeEnabled: Boolean): ListenableFuture<*> {
        withdrawNext()
        if (shuffleModeEnabled == shuffle) return Futures.immediateVoidFuture()
        shuffle = shuffleModeEnabled
        return if (shuffleModeEnabled) reshuffle(keepCurrent = true) else { unshuffle(); Futures.immediateVoidFuture() }
    }

    // ------------------------------------------------------------------ internals

    private fun reshuffle(keepCurrent: Boolean): ListenableFuture<*> {
        val future = SettableFuture.create<Any>()
        if (originalOrder == null) originalOrder = queue.map { it.uid }
        val current = if (keepCurrent) queue.getOrNull(index) else null
        val snapshot = queue.toList()
        scope.launch {
            val ids = snapshot.map { it.trackId }
            val ordered = runCatching { shuffler(ids, current?.trackId) }.getOrDefault(ids.shuffled())
            // queue may have changed while computing; apply only if it did not
            if (queue.map { it.uid } == snapshot.map { it.uid }) {
                val pool = snapshot.groupBy { it.trackId }.mapValues { it.value.toMutableList() }
                val newQueue = ArrayList<Entry>()
                if (current != null) { newQueue += current; pool[current.trackId]?.remove(current) }
                for (id in ordered) pool[id]?.removeFirstOrNull()?.let { newQueue += it }
                pool.values.flatten().forEach { newQueue += it }
                queue.clear(); queue.addAll(newQueue); withdrawNext()
                index = if (current != null) 0 else index.coerceAtMost(queue.size - 1)
                events?.onQueueChanged()
            }
            future.set(Unit)
            invalidateState()
        }
        return future
    }

    private fun unshuffle() {
        val order = originalOrder ?: return
        val current = queue.getOrNull(index)
        val byUid = queue.associateBy { it.uid }
        val restored = order.mapNotNull { byUid[it] }.toMutableList()
        queue.filter { it.uid !in order }.forEach { restored += it }
        queue.clear(); queue.addAll(restored); withdrawNext()
        if (current != null) index = queue.indexOf(current).coerceAtLeast(0)
        originalOrder = null
        events?.onQueueChanged()
    }

    private fun entryOf(item: MediaItem): Entry {
        val id = item.mediaId.substringAfter("t:").substringBefore(':').toLongOrNull() ?: item.mediaId.toLongOrNull() ?: -1L
        val dur = item.mediaMetadata.extras?.getLong(EXTRA_DURATION_MS) ?: 0L
        return Entry(nextUid++, id, item, dur)
    }

    private fun loadCurrent(startMs: Long, play: Boolean, previousEnd: EndReason) {
        val e = queue.getOrNull(index) ?: return
        val uri = e.item.localConfiguration?.uri ?: e.item.requestMetadata.mediaUri
        loadToken = ++tokenSeq
        offeredNext = null
        pendingPositionMs = startMs
        if (uri == null) {
            onTrackError(IllegalStateException("No file for this item"))
            return
        }
        val factory = sourceFactory(uri)
        engine.load(loadToken, factory, startMs, play, gainFor(e.trackId))
        playbackState = Player.STATE_READY
        if (play) registerNoisy(true)
        events?.onTrackStarted(loadToken, e.trackId, e.durationMs, play, previousEnd)
        invalidateState()
    }

    /** Index that plays after the current track ends on its own, or null at the end of the queue. */
    private fun followingIndex(): Int? = when {
        queue.isEmpty() -> null
        repeat == Player.REPEAT_MODE_ONE && repeatOneAllowed() -> index
        index < queue.size - 1 -> index + 1
        repeat == Player.REPEAT_MODE_ALL -> 0
        else -> null
    }

    /** The song that plays after the current one ends on its own, if any (not when it repeats itself). */
    fun followingTrackId(): Long? = followingIndex()?.takeIf { it != index }?.let { queue[it].trackId }

    /**
     * AutoMix: offers the following song now, with its transition. False when the current track or
     * the following song changed in the meantime.
     */
    fun offerMix(forToken: Long, followingTrackId: Long, plan: com.seemless.loopengine.MixPlan, beatSec: Double): Boolean {
        if (forToken != loadToken || error != null) return false
        val i = followingIndex()?.takeIf { it != index } ?: return false
        val e = queue[i]
        if (e.trackId != followingTrackId) return false
        val uri = e.item.localConfiguration?.uri ?: e.item.requestMetadata.mediaUri ?: return false
        val tok = ++tokenSeq
        offeredNext = tok to e.uid
        engine.setNextMix(loadToken, tok, sourceFactory(uri), gainFor(e.trackId), plan, beatSec)
        return true
    }

    /** Replaces an offered AutoMix transition with a plain gapless start. */
    fun offerPlainNext() {
        withdrawNext()
        offerNext()
    }

    private fun offerNext() {
        // an AutoMix offer stands until the queue changes
        if (offeredNext != null) return
        if (!gapless() || error != null) return
        val i = followingIndex() ?: return
        val e = queue[i]
        val uri = e.item.localConfiguration?.uri ?: e.item.requestMetadata.mediaUri ?: return
        val tok = ++tokenSeq
        offeredNext = tok to e.uid
        engine.setNext(loadToken, tok, sourceFactory(uri), gainFor(e.trackId))
    }

    /** The queue or repeat mode changed: what plays next may have too. */
    private fun withdrawNext() {
        if (offeredNext == null) return
        offeredNext = null
        engine.clearNext()
    }

    private fun sourceFactory(uri: Uri): PcmSourceFactory {
        val app = context.applicationContext
        // header sniffing happens on the audio thread when the renderer opens the source
        return PcmSourceFactory { PcmSources.open(app, uri) }
    }

    private fun onTrackCompleted() {
        consecutiveFailures = 0
        when {
            repeat == Player.REPEAT_MODE_ONE && repeatOneAllowed() -> loadCurrent(0, true, EndReason.COMPLETED)
            index < queue.size - 1 -> { index++; loadCurrent(0, true, EndReason.COMPLETED) }
            repeat == Player.REPEAT_MODE_ALL && queue.isNotEmpty() -> { index = 0; loadCurrent(0, true, EndReason.COMPLETED) }
            else -> {
                events?.onQueueEnded(EndReason.COMPLETED)
                playbackState = Player.STATE_ENDED
                pendingPositionMs = 0
                registerNoisy(false)
            }
        }
        invalidateState()
    }

    private fun onTrackError(t: Throwable) {
        val e = queue.getOrNull(index)
        val msg = t.message ?: "This file could not be played."
        e?.let { events?.onTrackFailed(it.trackId, msg) }
        consecutiveFailures++
        if (index < queue.size - 1 && consecutiveFailures < 5) {
            index++
            loadCurrent(0, playWhenReady, EndReason.STOPPED)
        } else {
            error = PlaybackException(msg, t, PlaybackException.ERROR_CODE_DECODING_FAILED)
            playbackState = Player.STATE_IDLE
            playWhenReady = false
            registerNoisy(false)
        }
        invalidateState()
    }

    private fun requestFocus(): Boolean {
        if (hasFocus) return true
        val req = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC).build(),
            )
            .setOnAudioFocusChangeListener(focusListener)
            .setWillPauseWhenDucked(false)
            .build().also { focusRequest = it }
        hasFocus = audioManager.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return hasFocus
    }

    private fun abandonFocus() {
        focusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
        hasFocus = false
    }

    private fun registerNoisy(register: Boolean) {
        if (register && !noisyRegistered) {
            ContextCompat.registerReceiver(context, noisyReceiver, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
            noisyRegistered = true
        } else if (!register && noisyRegistered) {
            runCatching { context.unregisterReceiver(noisyReceiver) }
            noisyRegistered = false
        }
    }

    companion object {
        const val EXTRA_DURATION_MS = "seemless.durationMs"
    }
}
