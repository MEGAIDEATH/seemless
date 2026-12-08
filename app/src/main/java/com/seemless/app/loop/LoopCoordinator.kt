package com.seemless.app.loop

import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.SeemlessAudioEngine
import com.seemless.core.scan.AnalysisStatus
import com.seemless.loopengine.SongTransition
import com.seemless.loopengine.TransitionOutcome
import com.seemless.core.playback.EndBehavior
import com.seemless.core.playback.LoopStatus
import com.seemless.core.playback.RepeatPolicy
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class LoopPlaybackState(
    val trackId: Long? = null,
    /** Seamless repeat switched on by the user (persisted). */
    val enabled: Boolean = false,
    /** How the current song repeats: its transition, or plain repeat (transition null). */
    val resolved: ResolvedTransition? = null,
    val analyzing: Boolean = false,
    val progress: Float = 0f,
    /** Candidate rank, or -1 for the editor's transition, being auditioned. */
    val previewing: Int? = null,
    val message: String? = null,
    /** Number of end → beginning transitions heard since the song started. */
    val transitions: Int = 0,
    /** The user marked this song to always play to its end. */
    val unloopable: Boolean = false,
    /** What happens at the end of the song under the current settings. */
    val behavior: EndBehavior = EndBehavior.PLAY_THROUGH,
) {
    /** The end → beginning transition currently applied, if any. */
    val transition: SongTransition? get() = resolved?.transition
}

/**
 * Connects the current song, its saved or recommended transition and the audio engine. Every
 * change the user makes is saved first and then applied, so what plays is always what the
 * database says.
 *
 * With seamless repeat on, the song always plays through completely; near its end the engine
 * blends the ending into the introduction and carries on through the whole song again. Without a
 * usable transition (none found, a lower-confidence one not chosen, or plain repeat chosen) it
 * repeats the ordinary way.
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
                val changed = s.seamlessEnabled != prefs.seamlessEnabled || s.useDetectedLoopByDefault != prefs.useDetectedLoopByDefault
                prefs = s
                _state.update { it.copy(enabled = s.seamlessEnabled) }
                if (changed) refresh()
            }
        }
    }

    /** Called by the player whenever a new song is loaded (it always loads from its beginning). */
    fun onTrackStarted(token: Long, trackId: Long) {
        this.token = token
        resolveJob?.cancel()
        analysisJob?.cancel()
        _state.value = LoopPlaybackState(trackId = trackId, enabled = prefs.seamlessEnabled)
        resolveJob = scope.launch {
            val t = db.tracks().byId(trackId) ?: return@launch
            if (this@LoopCoordinator.token != token) return@launch
            track = t
            _state.update { it.copy(unloopable = t.unloopable) }
            resolveAndApply()
        }
    }

    fun onLoopTransition() = _state.update { it.copy(transitions = it.transitions + 1) }

    /** Whether the regular repeat-one may repeat the current song (never for an unloopable one). */
    fun repeatOneAllowed(): Boolean = track?.unloopable != true

    /** Marks the song (by id; the current one if null) to always play to its end, or clears that. */
    fun setUnloopable(trackId: Long?, unloopable: Boolean) {
        val id = trackId ?: track?.id ?: return
        scope.launch {
            db.tracks().setUnloopable(id, unloopable)
            if (id == track?.id) {
                track = db.tracks().byId(id)
                _state.update { it.copy(unloopable = unloopable) }
                resolveAndApply()
            }
        }
    }

    fun setEnabled(enabled: Boolean) {
        scope.launch { settings.update { it.copy(seamlessEnabled = enabled) } }
        // the settings collector re-applies; analyse on demand here
        if (enabled) scope.launch { ensureAnalysed() }
    }

    private suspend fun ensureAnalysed() {
        val t = track ?: return
        if (_state.value.resolved?.saved == true || _state.value.transition != null) return
        val st = repo.state(t.id)
        when (st.status) {
            AnalysisStatus.NO_LOOP -> _state.update { it.copy(message = st.analysis?.message ?: "No usable transition was found for this song; it repeats normally.") }
            AnalysisStatus.COMPLETED -> if (st.outcome == TransitionOutcome.BEST_AVAILABLE) {
                _state.update { it.copy(message = st.analysis?.message) }
            }
            AnalysisStatus.ANALYZING, AnalysisStatus.WAITING -> if (analysisJob?.isActive != true && prefs.analyzeOnDemand) analyzeCurrent()
            else -> if (prefs.analyzeOnDemand) analyzeCurrent()
            else _state.update { it.copy(message = "This song has not been analysed yet.") }
        }
    }

    /** Runs (or re-runs) the transition analysis for the current song. Saved choices stay in charge. */
    fun analyzeCurrent() {
        val t = track ?: return
        val tok = token
        analysisJob?.cancel()
        analysisJob = scope.launch {
            _state.update { it.copy(analyzing = true, progress = 0f, message = null) }
            val outcome = runner.analyze(t.id) { p -> _state.update { s -> if (s.trackId == t.id) s.copy(progress = p) else s } }
            if (token != tok) return@launch
            _state.update {
                it.copy(
                    analyzing = false,
                    message = when (outcome) {
                        is AnalysisOutcome.NoLoop -> outcome.message ?: "No usable transition was found for this song."
                        is AnalysisOutcome.Found -> if (outcome.seamless) null else outcome.message
                        is AnalysisOutcome.Failed -> outcome.message
                        else -> null
                    },
                )
            }
            track = db.tracks().byId(t.id) ?: t
            resolveAndApply()
        }
    }

    fun selectCandidate(rank: Int) {
        val t = track ?: return
        scope.launch {
            repo.selectCandidate(t, rank)
            if (!prefs.seamlessEnabled) settings.update { it.copy(seamlessEnabled = true) }
            _state.update { it.copy(previewing = null, message = null) }
            resolveAndApply()
        }
    }

    /** Saves a transition made in the editor (validated as an end → beginning join). */
    fun saveManual(transition: SongTransition, sampleRate: Int, onSaved: () -> Unit = {}, onError: (String) -> Unit = {}) {
        val t = track ?: return
        scope.launch {
            try {
                repo.saveManual(t, transition, sampleRate)
            } catch (e: IllegalArgumentException) {
                onError(e.message ?: "This transition cannot be saved.")
                return@launch
            }
            if (!prefs.seamlessEnabled) settings.update { it.copy(seamlessEnabled = true) }
            _state.update { it.copy(previewing = null, message = null) }
            resolveAndApply()
            onSaved()
        }
    }

    /** The user prefers ordinary repeat for this song. */
    fun choosePlainRepeat() {
        val t = track ?: return
        scope.launch {
            repo.choosePlainRepeat(t)
            _state.update { it.copy(previewing = null, message = null) }
            resolveAndApply()
        }
    }

    /** Drops the user's choice so the automatic recommendation applies again. */
    fun revertToAutomatic() {
        val t = track ?: return
        scope.launch {
            repo.clearSelection(t.id)
            resolveAndApply()
        }
    }

    /** Auditions a recommendation: jumps to 6 s before it begins, so the end flows into the beginning. */
    fun previewCandidate(rank: Int) {
        val t = track ?: return
        scope.launch {
            val c = repo.state(t.id).candidates.firstOrNull { it.rank == rank } ?: return@launch
            preview(c.toTransition(), c.sampleRate, rank)
        }
    }

    /** Auditions the editor's transition. */
    fun previewTransition(transition: SongTransition, sampleRate: Int) = preview(transition, sampleRate, -1)

    private fun preview(t: SongTransition, rate: Int, id: Int) {
        val seekMs = maxOf(0L, t.outStartFrame * 1000 / rate - PREVIEW_LEAD_MS)
        engine.setTransition(token, { r -> t.rescaled(rate, r) }, repeat = true, seekToMs = seekMs)
        _state.update { it.copy(previewing = id) }
        play()
    }

    fun stopPreview() {
        if (_state.value.previewing == null) return
        _state.update { it.copy(previewing = null) }
        apply(_state.value.resolved)
    }

    private fun refresh() {
        if (track == null) return
        scope.launch { resolveAndApply() }
    }

    private suspend fun resolveAndApply() {
        val t = track ?: return
        val tok = token
        val resolved = repo.resolveForPlayback(t)
        if (tok != token) return
        _state.update { it.copy(resolved = resolved, enabled = prefs.seamlessEnabled) }
        if (_state.value.previewing == null) apply(resolved)
        if (prefs.seamlessEnabled && resolved == null && t.unloopable.not() && analysisJob?.isActive != true) ensureAnalysed()
    }

    private fun apply(resolved: ResolvedTransition?) {
        val status = LoopStatus(
            unloopable = track?.unloopable == true,
            transitionApplied = resolved?.transition != null,
            plainRepeatChosen = resolved != null && resolved.transition == null,
        )
        val behavior = RepeatPolicy.behavior(prefs.seamlessEnabled, status)
        _state.update { it.copy(behavior = behavior) }
        val transition = if (behavior == EndBehavior.SEAMLESS_LOOP) resolved?.let { r -> { rate: Int -> r.forRate(rate) } } else null
        engine.setTransition(token, transition, repeat = behavior != EndBehavior.PLAY_THROUGH)
    }

    companion object {
        /** A preview starts this long before the transition, so the ending is heard flowing into the beginning. */
        const val PREVIEW_LEAD_MS = 6000L
    }
}
