package com.seemless.app.loop

import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.core.scan.AnalysisStatus
import com.seemless.core.playback.EndBehavior
import com.seemless.core.playback.LoopStatus
import com.seemless.core.playback.RepeatPolicy
import com.seemless.loopengine.LoopRegion
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class LoopPlaybackState(
    val trackId: Long? = null,
    /** Seamless mode switched on by the user (persisted). */
    val enabled: Boolean = false,
    /** The loop that applies to the current track, if any. */
    val loop: ResolvedLoop? = null,
    val analyzing: Boolean = false,
    val progress: Float = 0f,
    /** Candidate rank or -1 (manual region) being auditioned. */
    val previewing: Int? = null,
    val message: String? = null,
    val transitions: Int = 0,
    /** The user marked this track to always play to its end. */
    val unloopable: Boolean = false,
    /** What happens when playback reaches the loop end / the song's end under the current settings. */
    val behavior: EndBehavior = EndBehavior.PLAY_THROUGH,
    /** Next was pressed while looping: this song now plays to its end, looping resumes on the next one. */
    val finishing: Boolean = false,
)

/**
 * Connects the current track, the saved/recommended loop and the audio engine. Every loop change
 * the user makes is saved first and then applied, so what plays is always what the database says.
 */
class LoopCoordinator(
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
    private val repo: LoopRepository,
    private val runner: LoopAnalysisRunner,
    private val engine: SeemlessAudioEngine,
    private val scope: CoroutineScope,
    private val play: () -> Unit,
    private val currentPositionMs: () -> Long,
) {
    private val _state = MutableStateFlow(LoopPlaybackState())
    val state: StateFlow<LoopPlaybackState> = _state.asStateFlow()

    private var token = 0L
    private var track: TrackEntity? = null
    private var prefs = AppSettings()
    private var resolveJob: Job? = null
    private var analysisJob: Job? = null

    init {
        scope.launch {
            settings.settings.collect { s ->
                val changed = s.seamlessEnabled != prefs.seamlessEnabled || s.crossfadeMode != prefs.crossfadeMode ||
                    s.useDetectedLoopByDefault != prefs.useDetectedLoopByDefault
                prefs = s
                _state.update { it.copy(enabled = s.seamlessEnabled) }
                if (changed) refresh(jumpToStart = false)
            }
        }
    }

    /** Called by the player whenever a new track is loaded. */
    fun onTrackStarted(token: Long, trackId: Long) {
        this.token = token
        resolveJob?.cancel()
        analysisJob?.cancel()
        _state.value = LoopPlaybackState(trackId = trackId, enabled = prefs.seamlessEnabled)
        resolveJob = scope.launch {
            val t = db.tracks().byId(trackId) ?: return@launch
            if (this@LoopCoordinator.token != token) return@launch
            track = t
            finishingTrackId = null
            _state.update { it.copy(unloopable = t.unloopable, finishing = false) }
            resolveAndApply(jumpToStart = !prefs.playIntroOnce && currentPositionMs() < 1500)
        }
    }

    fun onLoopTransition() = _state.update { it.copy(transitions = it.transitions + 1) }

    /** Whether the regular repeat-one may repeat the current track (never for an unloopable one or one being finished). */
    fun repeatOneAllowed(): Boolean = track?.unloopable != true && finishingTrackId != track?.id

    /** Track whose loop was released by Next; cleared when another track starts. */
    private var finishingTrackId: Long? = null

    /**
     * Next while the current song loops seamlessly: release the loop so the song plays on to its own
     * end (the queue then moves on as usual) instead of cutting it off. A second Next skips. Not a
     * skip for statistics, because the song is heard to its end.
     */
    fun finishCurrentInsteadOfNext(): Boolean {
        val t = track ?: return false
        if (finishingTrackId == t.id) return false
        if (_state.value.behavior != EndBehavior.SEAMLESS_LOOP) return false
        return playCurrentOnce()
    }

    /**
     * Play once: the current song plays through to its end one time (no Smart Loop, no repeat-one),
     * then the queue continues and the chosen mode applies again to the next song.
     */
    fun playCurrentOnce(): Boolean {
        val t = track ?: return false
        if (finishingTrackId == t.id) return false
        finishingTrackId = t.id
        _state.update { it.copy(finishing = true) }
        apply(_state.value.loop, jumpToStart = false)
        return true
    }

    /** Marks the track (by id; the current one if null) to always play to its end, or clears that. */
    fun setUnloopable(trackId: Long?, unloopable: Boolean) {
        val id = trackId ?: track?.id ?: return
        scope.launch {
            db.tracks().setUnloopable(id, unloopable)
            if (id == track?.id) {
                track = db.tracks().byId(id)
                _state.update { it.copy(unloopable = unloopable) }
                resolveAndApply(jumpToStart = false)
            }
        }
    }

    fun setEnabled(enabled: Boolean) {
        // switching looping on again cancels "finish this song" from an earlier Next
        if (enabled && finishingTrackId != null) {
            finishingTrackId = null
            _state.update { it.copy(finishing = false) }
            if (prefs.seamlessEnabled) apply(_state.value.loop)
        }
        scope.launch { settings.update { it.copy(seamlessEnabled = enabled) } }
        // the settings collector re-applies; do the on-demand analysis here
        if (enabled) scope.launch { ensureAnalysedThenApply() }
    }

    private suspend fun ensureAnalysedThenApply() {
        val t = track ?: return
        if (_state.value.loop != null) return
        val st = repo.state(t.id).status
        when (st) {
            AnalysisStatus.NO_LOOP -> _state.update { it.copy(message = LoopAnalyzerMessages.NONE) }
            AnalysisStatus.COMPLETED -> Unit
            AnalysisStatus.ANALYZING, AnalysisStatus.WAITING -> if (analysisJob?.isActive != true && prefs.analyzeOnDemand) analyzeCurrent()
            else -> if (prefs.analyzeOnDemand) analyzeCurrent()
            else _state.update { it.copy(message = "This track has not been analysed yet.") }
        }
    }

    /**
     * Runs (or re-runs) loop detection for the current track. Manual loops stay in charge.
     * [thorough] searches every analysis frame instead of beats only (slower).
     */
    fun analyzeCurrent(thorough: Boolean = false) {
        val t = track ?: return
        val tok = token
        analysisJob?.cancel()
        analysisJob = scope.launch {
            _state.update { it.copy(analyzing = true, progress = 0f, message = null) }
            val outcome = runner.analyze(t.id, thorough) { p -> _state.update { s -> if (s.trackId == t.id) s.copy(progress = p) else s } }
            if (token != tok) return@launch
            _state.update {
                it.copy(
                    analyzing = false,
                    message = when (outcome) {
                        is AnalysisOutcome.NoLoop -> outcome.message ?: LoopAnalyzerMessages.NONE
                        is AnalysisOutcome.Failed -> outcome.message
                        else -> null
                    },
                )
            }
            track = db.tracks().byId(t.id) ?: t
            resolveAndApply(jumpToStart = false)
        }
    }

    fun selectCandidate(rank: Int) {
        val t = track ?: return
        scope.launch {
            repo.selectCandidate(t, rank)
            if (!prefs.seamlessEnabled) settings.update { it.copy(seamlessEnabled = true) }
            _state.update { it.copy(previewing = null) }
            resolveAndApply(jumpToStart = false)
        }
    }

    fun saveManual(startFrame: Long, endFrame: Long, sampleRate: Int, onSaved: () -> Unit = {}) {
        val t = track ?: return
        scope.launch {
            try { repo.saveManual(t, startFrame, endFrame, sampleRate) } catch (e: IllegalArgumentException) {
                _state.update { it.copy(message = e.message) }
                return@launch
            }
            if (!prefs.seamlessEnabled) settings.update { it.copy(seamlessEnabled = true) }
            _state.update { it.copy(previewing = null) }
            resolveAndApply(jumpToStart = false)
            onSaved()
        }
    }

    /** Drops the user's selection so the automatic recommendation applies again. */
    fun revertToAutomatic() {
        val t = track ?: return
        scope.launch {
            repo.clearSelection(t.id)
            resolveAndApply(jumpToStart = false)
        }
    }

    /** Auditions a candidate: loops it and jumps to 4 s before its end so the seam is heard. */
    fun previewCandidate(rank: Int) {
        val t = track ?: return
        scope.launch {
            val c = repo.state(t.id).candidates.firstOrNull { it.rank == rank } ?: return@launch
            preview(c.startFrame, c.endFrame, c.sampleRate, c.crossfadeMs, c.correlation, rank)
        }
    }

    fun previewRegion(startFrame: Long, endFrame: Long, sampleRate: Int) =
        preview(startFrame, endFrame, sampleRate, 60, 0.5, -1)

    private fun preview(start: Long, end: Long, rate: Int, xfMs: Int, rho: Double, id: Int) {
        val endMs = end * 1000 / rate
        val startMs = start * 1000 / rate
        val seekMs = maxOf(startMs, endMs - 4000)
        val override = prefs.crossfadeMode.fixedMs
        engine.setLoop(token, { r -> LoopRegion(start * r / rate, end * r / rate, (override ?: xfMs) * r / 1000, rho) }, true, seekToMs = seekMs)
        _state.update { it.copy(previewing = id) }
        play()
    }

    fun stopPreview() {
        if (_state.value.previewing == null) return
        _state.update { it.copy(previewing = null) }
        apply(_state.value.loop)
    }

    private fun refresh(jumpToStart: Boolean) {
        if (track == null) return
        scope.launch { resolveAndApply(jumpToStart) }
    }

    private suspend fun resolveAndApply(jumpToStart: Boolean) {
        val t = track ?: return
        val tok = token
        val loop = repo.resolveForPlayback(t)
        if (tok != token) return
        _state.update { it.copy(loop = loop, enabled = prefs.seamlessEnabled) }
        if (_state.value.previewing == null) apply(loop, jumpToStart)
        if (prefs.seamlessEnabled && loop == null && !t.unloopable && analysisJob?.isActive != true) ensureAnalysedThenApply()
    }

    private fun apply(loop: ResolvedLoop?, jumpToStart: Boolean = false) {
        val override = prefs.crossfadeMode.fixedMs
        // an unloopable track never loops: it plays to its end and the queue moves on
        val released = finishingTrackId != null && finishingTrackId == track?.id
        val behavior = if (released) EndBehavior.PLAY_THROUGH
            else RepeatPolicy.behavior(prefs.seamlessEnabled, LoopStatus(unloopable = track?.unloopable == true, loopApplied = loop != null))
        _state.update { it.copy(behavior = behavior) }
        val on = behavior == EndBehavior.SEAMLESS_LOOP
        engine.setLoop(token, loop?.let { l -> { rate: Int -> l.toRegion(rate, override) } }, on, jumpToStart && on)
    }
}

object LoopAnalyzerMessages {
    const val NONE = com.seemless.loopengine.LoopAnalyzer.NO_LONG_LOOP_MESSAGE
}
