package com.seemless.desktop.service

import com.seemless.core.playback.EndBehavior
import com.seemless.core.playback.LoopCandidate
import com.seemless.core.playback.LoopStatus
import com.seemless.core.playback.LoopableSelection
import com.seemless.core.playback.LoopableShuffle
import com.seemless.core.playback.RepeatPolicy
import com.seemless.core.shuffle.ShuffleEngine
import com.seemless.core.shuffle.ShuffleItem
import com.seemless.core.shuffle.ShuffleSettings
import com.seemless.core.stats.EndReason
import com.seemless.desktop.audio.Decoders
import com.seemless.desktop.audio.DesktopEngine
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import com.seemless.loopengine.LoopRegion
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class RepeatMode { OFF, ALL, ONE }

enum class SongMode(val label: String, val description: String) {
    SMART_LOOP("Smart Loop", "The intro plays once, then the long loop repeats seamlessly"),
    REPEAT_TRACK("Repeat song", "The whole song plays and starts again from the beginning"),
    NORMAL("Normal", "The whole song plays once, then the next song"),
    ;
    companion object {
        fun of(seamless: Boolean, repeat: RepeatMode) = when { seamless -> SMART_LOOP; repeat == RepeatMode.ONE -> REPEAT_TRACK; else -> NORMAL }
    }
}

data class PlayerState(
    val queue: List<DTrack> = emptyList(),
    val index: Int = -1,
    val playing: Boolean = false,
    val shuffle: Boolean = false,
    val repeat: RepeatMode = RepeatMode.OFF,
    val seamless: Boolean = false,
    val resolved: Resolved? = null,
    val behavior: EndBehavior = EndBehavior.PLAY_THROUGH,
    val loopsHeard: Int = 0,
    /** Next was pressed while looping: this song plays to its end, then looping resumes on the next. */
    val finishing: Boolean = false,
    val error: String? = null,
) {
    val current: DTrack? get() = queue.getOrNull(index)
}

/**
 * Desktop playback: queue, shuffle (the shared smart shuffle), repeat, and the shared repeat policy
 * (seamless loop or play-through; unloopable songs always play through and the queue moves on, even
 * with repeat-one).
 */
class Player(
    private val db: Database,
    private val engine: DesktopEngine,
    private val loops: Loops,
    private val history: History,
    private val autoMix: AutoMix? = null,
) {
    private val _state = MutableStateFlow(PlayerState(seamless = db.flag("seamless", true)))
    val state: StateFlow<PlayerState> = _state
    private var token = 0L
    private var tokenSeq = 0L
    /** Track offered to the engine for a gapless start: (token, queue index, track id). */
    @Volatile private var offered: Triple<Long, Int, Long>? = null

    /** The next song starts at the exact last sample of the current one. */
    var gapless: Boolean = db.flag("gapless", true)
        private set
    fun setGapless(on: Boolean) { gapless = on; db.setSetting("gapless", on.toString()); if (!on) withdrawNext() }

    private fun followingIndex(): Int? {
        val s = _state.value
        val cur = s.current ?: return null
        return when {
            s.repeat == RepeatMode.ONE && !s.finishing && RepeatPolicy.repeatOneAllowed(LoopStatus(cur.unloopable, false)) -> s.index
            s.index < s.queue.size - 1 -> s.index + 1
            s.repeat == RepeatMode.ALL && s.queue.isNotEmpty() -> 0
            else -> null
        }
    }

    /** The AutoMix transition planned into the next song (shown in the player bar). */
    data class UpcomingMix(val token: Long, val next: DTrack, val plan: com.seemless.loopengine.MixPlan, val skipped: Boolean = false)
    private val _upcomingMix = MutableStateFlow<UpcomingMix?>(null)
    val upcomingMix: StateFlow<UpcomingMix?> = _upcomingMix

    /** AutoMix: measures both songs (once per file) and offers the next one with its transition. */
    private fun planMix(replace: Boolean = false) {
        _upcomingMix.value = null
        val am = autoMix ?: return
        if (!am.enabled) { if (replace) { withdrawNext(); offerNext() }; return }
        val forToken = token
        val cur = _state.value.current ?: return
        val i = followingIndex()?.takeIf { it != _state.value.index } ?: return
        val nextTrack = _state.value.queue[i]
        if (!nextTrack.playable) return
        am.planAsync(cur, nextTrack) { plan, beat ->
            synchronized(this) {
                if (token != forToken || _state.value.queue.getOrNull(i)?.id != nextTrack.id || followingIndex() != i) return@planAsync
                if (replace) withdrawNext()
                val tok = ++tokenSeq
                offered = Triple(tok, i, nextTrack.id)
                engine.setNextMix(forToken, tok, Decoders.factory(nextTrack.file), loops.gainFor(nextTrack.id), plan, beat)
                _upcomingMix.value = UpcomingMix(forToken, nextTrack, plan)
            }
        }
    }

    /** Plays the next song in without the planned mix (gaplessly), for this transition only. */
    fun skipUpcomingMix() {
        val u = _upcomingMix.value ?: return
        if (u.token != token) return
        withdrawNext(); offerNext()
        _upcomingMix.value = u.copy(skipped = true)
    }

    /** Jumps to 5 s before the planned mix so it can be heard. */
    fun previewUpcomingMix() {
        val u = _upcomingMix.value ?: return
        if (u.token != token || u.skipped) return
        seek(((u.plan.outStartSec - 5) * 1000).toLong().coerceAtLeast(0))
    }

    private fun offerNext() {
        // an AutoMix offer stands until the queue changes
        if (offered != null) return
        if (!gapless) return
        val i = followingIndex() ?: return
        val t = _state.value.queue[i]
        if (!t.playable) return
        val tok = ++tokenSeq
        offered = Triple(tok, i, t.id)
        engine.setNext(token, tok, Decoders.factory(t.file), loops.gainFor(t.id))
    }

    /** The queue or repeat mode changed: what plays next may have too. */
    private fun withdrawNext() { if (offered != null) { offered = null; engine.clearNext() } }
    private var originalOrder: List<DTrack>? = null
    private val shuffleEngine = ShuffleEngine()

    init {
        engine.listener = object : DesktopEngine.Listener {
            override fun onEnded(token: Long) { if (token == this@Player.token) onCompleted() }
            override fun onError(token: Long, e: Throwable) {
                if (token != this@Player.token) return
                _state.value = _state.value.copy(error = "Skipped ${_state.value.current?.title}: ${e.message}")
                next(EndReason.STOPPED)
            }
            override fun onLoopTransition(token: Long) {
                if (token != this@Player.token) return
                _state.value = _state.value.copy(loopsHeard = _state.value.loopsHeard + 1)
                history.onLoopPass()
            }
            override fun onNearEnd(token: Long) { if (token == this@Player.token) offerNext() }
            override fun onGaplessAdvance(from: Long, to: Long) {
                val o = offered
                offered = null
                if (from != this@Player.token || o == null || o.first != to) return
                val s = _state.value
                if (s.queue.getOrNull(o.second)?.id != o.third) return
                _state.value = s.copy(index = o.second)
                started(EndReason.COMPLETED, play = true, newToken = to)
            }
            override fun onPlayingChanged(playing: Boolean) { _state.value = _state.value.copy(playing = playing); history.onPlayingChanged(playing) }
        }
        loops.onChanged = { id -> if (id == _state.value.current?.id) { applyLoop(); engine.setGain(token, loops.gainFor(id)) } }
        autoMix?.onChanged = { planMix(replace = true) }
    }

    fun play(tracks: List<DTrack>, start: Int = 0, shuffle: Boolean = false) {
        val playable = tracks.filter { it.playable }
        if (playable.isEmpty()) return
        val first = tracks.getOrNull(start)?.takeIf { it.playable }
        val queue = if (shuffle) shuffled(playable, first) else playable
        originalOrder = if (shuffle) playable else null
        _state.value = _state.value.copy(queue = queue, index = if (shuffle) 0 else queue.indexOfFirst { it.id == first?.id }.coerceAtLeast(0), shuffle = shuffle, error = null)
        load(EndReason.USER_SELECTED, play = true)
    }

    private fun shuffled(tracks: List<DTrack>, first: DTrack?): List<DTrack> {
        val items = tracks.map { ShuffleItem(it.id, it.artist, it.album, it.skipCount, it.playCount, null) }
        val byId = tracks.associateBy { it.id }
        return shuffleEngine.shuffle(items, ShuffleSettings(), first?.id).mapNotNull { byId[it.id] }
    }

    fun loopableSelection(tracks: List<DTrack>): LoopableSelection {
        val ok = loops.loopableIds()
        return LoopableShuffle.select(tracks.map { LoopCandidate(it.id, it.unloopable, it.id in ok, it.playable) })
    }

    /** "Loopable tracks only" shuffle (switches seamless looping on). */
    fun playLoopable(tracks: List<DTrack>): LoopableSelection {
        val sel = loopableSelection(tracks)
        if (!sel.enough) return sel
        val ids = sel.eligible.toSet()
        setSeamless(true)
        play(tracks.filter { it.id in ids }, -1, shuffle = true)
        return sel
    }

    private fun load(previousEnd: EndReason, play: Boolean) {
        val t = _state.value.current ?: return
        val tok = ++tokenSeq
        offered = null
        engine.load(tok, Decoders.factory(t.file), 0, play, loops.gainFor(t.id))
        started(previousEnd, play, tok)
    }

    /** Bookkeeping for a track that just became current (loaded, or reached gaplessly as [newToken]). */
    private fun started(previousEnd: EndReason, play: Boolean, newToken: Long) {
        val t = _state.value.current ?: return
        token = newToken
        _state.value = _state.value.copy(loopsHeard = 0, resolved = null, finishing = false)
        history.onTrackStarted(t, play, previousEnd)
        applyLoop(jumpToStart = !loops.playIntroOnce)
        if (!loops.isMeasured(t.id)) loops.measureIfNeeded(t)
        planMix()
    }

    /** Resolves and applies this song's loop; analyses it in the background if needed. */
    fun applyLoop(jumpToStart: Boolean = false) {
        val t = _state.value.current?.let { db.track(it.id) } ?: return
        val r = loops.resolve(t)
        val behavior = if (_state.value.finishing) EndBehavior.PLAY_THROUGH else RepeatPolicy.behavior(_state.value.seamless, LoopStatus(t.unloopable, r != null))
        _state.value = _state.value.copy(resolved = r, behavior = behavior, queue = _state.value.queue.map { if (it.id == t.id) t else it })
        val on = behavior == EndBehavior.SEAMLESS_LOOP
        val override = loops.crossfadeOverrideMs
        engine.setLoop(token, r?.let { res -> { rate: Int -> res.toRegion(rate, override) } }, on, jumpToStart && on)
        if (_state.value.seamless && r == null && !t.unloopable && loops.analysis(t.id)?.status.let { it == null || it == "WAITING" || it == "NEEDS_REANALYSIS" }) {
            loops.analyze(t) { applyLoop() }
        }
    }

    private fun onCompleted() {
        val s = _state.value
        val cur = s.current
        when {
            s.repeat == RepeatMode.ONE && cur != null && !s.finishing && RepeatPolicy.repeatOneAllowed(LoopStatus(cur.unloopable, false)) -> load(EndReason.COMPLETED, true)
            s.index < s.queue.size - 1 -> { _state.value = s.copy(index = s.index + 1); load(EndReason.COMPLETED, true) }
            s.repeat == RepeatMode.ALL && s.queue.isNotEmpty() -> { _state.value = s.copy(index = 0); load(EndReason.COMPLETED, true) }
            else -> { history.onStopped(EndReason.COMPLETED); _state.value = s.copy(playing = false) }
        }
    }

    fun toggle() { if (engine.isPlaying) engine.pause() else if (engine.isLoaded) engine.play() else load(EndReason.STOPPED, true) }
    fun pause() = engine.pause()
    fun resume() = engine.play()
    /** User Next: while the song loops seamlessly the first press lets it finish; a second press skips. */
    fun userNext() {
        val s = _state.value
        if (s.behavior == EndBehavior.SEAMLESS_LOOP && !s.finishing) {
            _state.value = s.copy(finishing = true)
            applyLoop()
            return
        }
        next(EndReason.USER_NEXT)
    }

    fun next(reason: EndReason = EndReason.USER_NEXT) {
        val s = _state.value
        if (s.index < s.queue.size - 1) { _state.value = s.copy(index = s.index + 1); load(reason, true) }
        else if (s.repeat == RepeatMode.ALL && s.queue.isNotEmpty()) { _state.value = s.copy(index = 0); load(reason, true) }
        else { engine.stop(); history.onStopped(reason); _state.value = s.copy(playing = false) }
    }
    fun previous() {
        val s = _state.value
        if (engine.positionMs() > 3000 || s.index == 0) seek(0) else { _state.value = s.copy(index = s.index - 1); load(EndReason.USER_PREVIOUS, true) }
    }
    fun jumpTo(i: Int) { if (i in _state.value.queue.indices) { _state.value = _state.value.copy(index = i); load(EndReason.USER_SELECTED, true) } }
    fun seek(ms: Long) = engine.seekTo(token, ms)

    /** For MPRIS (Linux desktop media controls). */
    fun mprisTarget(onRaise: () -> Unit, onQuit: () -> Unit, artUrl: (DTrack) -> String?) = object : MprisTarget {
        override fun now(): MprisTarget.Now {
            val s = _state.value
            val t = s.current
            return MprisTarget.Now(t?.id, t?.title, listOfNotNull(t?.artist), t?.album, t?.durationMs ?: 0, t?.let(artUrl), s.playing, t != null)
        }
        override fun positionMs() = this@Player.positionMs()
        override fun playPause() = toggle()
        override fun play() { if (!engine.isPlaying) toggle() }
        override fun pause() = this@Player.pause()
        override fun next() = userNext()
        override fun previous() = this@Player.previous()
        override fun seekTo(ms: Long) = seek(ms)
        override fun raise() = onRaise()
        override fun quit() = onQuit()
    }
    fun positionMs() = engine.positionMs()
    fun durationMs() = engine.durationMs().takeIf { it > 0 } ?: (_state.value.current?.durationMs ?: 0)

    fun setRepeat(r: RepeatMode) {
        withdrawNext(); _state.value = _state.value.copy(repeat = r); planMix()
        // repeating the whole song and Smart Loop are separate modes: one at a time
        if (r == RepeatMode.ONE && _state.value.seamless) setSeamless(false)
    }
    fun setSeamless(on: Boolean) {
        db.setSetting("seamless", on.toString())
        _state.value = _state.value.copy(seamless = on, finishing = if (on) false else _state.value.finishing,
            repeat = if (on && _state.value.repeat == RepeatMode.ONE) RepeatMode.OFF else _state.value.repeat)
        applyLoop()
    }

    /** How songs play: Smart Loop, repeat the whole song, or normally (once, then the queue). */
    fun setSongMode(mode: SongMode) {
        when (mode) {
            SongMode.SMART_LOOP -> setSeamless(true)
            SongMode.REPEAT_TRACK -> { setSeamless(false); setRepeat(RepeatMode.ONE) }
            SongMode.NORMAL -> { setSeamless(false); if (_state.value.repeat == RepeatMode.ONE) setRepeat(RepeatMode.OFF) }
        }
    }

    /** Plays the current song through once, whatever the mode; the mode applies again from the next song. */
    fun playOnce() { if (!_state.value.finishing) { withdrawNext(); _state.value = _state.value.copy(finishing = true); planMix(); applyLoop() } }
    fun setShuffle(on: Boolean) {
        withdrawNext()
        val s = _state.value
        val cur = s.current ?: run { _state.value = s.copy(shuffle = on); return }
        if (on) { originalOrder = s.queue; val q = shuffled(s.queue, cur); _state.value = s.copy(queue = q, index = 0, shuffle = true) }
        else { val q = originalOrder ?: s.queue; _state.value = s.copy(queue = q, index = q.indexOfFirst { it.id == cur.id }.coerceAtLeast(0), shuffle = false); originalOrder = null }
        planMix()
    }
    fun addToQueue(t: DTrack) { withdrawNext(); _state.value = _state.value.copy(queue = _state.value.queue + t); if (_state.value.index < 0) jumpTo(0) else planMix() }
    fun playNext(t: DTrack) { withdrawNext(); val s = _state.value; val q = s.queue.toMutableList(); q.add((s.index + 1).coerceAtMost(q.size), t); _state.value = s.copy(queue = q); if (s.index < 0) jumpTo(0) else planMix() }
    fun removeFromQueue(i: Int) { val s = _state.value; if (i == s.index || i !in s.queue.indices) return; withdrawNext(); _state.value = s.copy(queue = s.queue.filterIndexed { k, _ -> k != i }, index = if (i < s.index) s.index - 1 else s.index); planMix() }

    fun setUnloopable(t: DTrack, v: Boolean) { db.setUnloopable(t.id, v); if (t.id == _state.value.current?.id) applyLoop() }

    /** Auditions a loop: plays from [leadMs] before its end, so the seam is heard. */
    fun preview(start: Long, end: Long, rate: Int, crossfadeMs: Int, correlation: Double, leadMs: Long = 4000) {
        val startMs = start * 1000 / rate; val endMs = end * 1000 / rate
        val override = loops.crossfadeOverrideMs
        engine.setLoop(token, { r -> LoopRegion(start * r / rate, end * r / rate, (override ?: crossfadeMs) * r / 1000, correlation) }, true,
            seekToMs = maxOf(startMs, endMs - leadMs))
        engine.play()
    }

    fun stop() { engine.stop(); history.onStopped(EndReason.STOPPED) }
}
