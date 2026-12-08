package com.seemless.app.loop

import android.content.Context
import android.util.Log
import androidx.core.net.toUri
import com.seemless.app.data.db.LoopAnalysisEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.db.TransitionCandidateEntity
import com.seemless.app.data.db.TransitionSelectionEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.ContentInput
import com.seemless.app.playback.engine.PcmSources
import com.seemless.core.identity.FileIdentity
import com.seemless.core.identity.IdentityMatch
import com.seemless.core.identity.IdentityMatcher
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.identity.LoopValidity
import com.seemless.core.identity.StoredIdentity
import com.seemless.core.scan.AnalysisStatus
import com.seemless.loopengine.Crossfade
import com.seemless.loopengine.FadeShape
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.SongTransition
import com.seemless.loopengine.TRANSITION_ALGORITHM_VERSION
import com.seemless.loopengine.TransitionAnalysisResult
import com.seemless.loopengine.TransitionOutcome
import com.seemless.loopengine.TransitionRules
import com.seemless.loopengine.readRegion
import com.seemless.loopengine.toMono
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.withContext

/**
 * How the current track repeats, after priority rules and validation: a full-song [transition]
 * from its end to its beginning, or plain repeat when [transition] is null.
 */
data class ResolvedTransition(
    val trackId: Long,
    /** Null = ordinary repeat (no transition available, or the user chose plain repeat). */
    val transition: SongTransition?,
    val sampleRate: Int,
    val type: LoopSelectionType,
    val candidateRank: Int?,
    /** True when this is stored as the user's selection (manual, chosen candidate or plain repeat). */
    val saved: Boolean,
) {
    val outStartMs: Long get() = (transition?.outStartFrame ?: 0) * 1000 / sampleRate
    val inStartMs: Long get() = (transition?.inStartFrame ?: 0) * 1000 / sampleRate
    val crossfadeMs: Long get() = (transition?.crossfadeFrames?.toLong() ?: 0) * 1000 / sampleRate

    /** The transition in frames of a source decoded at [playbackRate]. */
    fun forRate(playbackRate: Int): SongTransition? = transition?.rescaled(sampleRate, playbackRate)
}

data class LoopUiState(
    val analysis: LoopAnalysisEntity?,
    val candidates: List<TransitionCandidateEntity>,
    val selection: TransitionSelectionEntity?,
) {
    val status: AnalysisStatus
        get() = analysis?.status?.let { runCatching { AnalysisStatus.valueOf(it) }.getOrNull() } ?: AnalysisStatus.NOT_ANALYZED

    val outcome: TransitionOutcome?
        get() = analysis?.takeIf { it.isFullSong }?.outcome?.let { runCatching { TransitionOutcome.valueOf(it) }.getOrNull() }
}

/**
 * Persistence and priority logic for full-song transitions. The database is the source of truth.
 *
 * Priority (highest first): the user's saved choice (a MANUAL transition, a chosen candidate
 * AUTO_SELECTED, or PLAIN_REPEAT) → the best SEAMLESS recommendation (AUTO_DEFAULT, not stored as
 * a selection) → plain repeat. Lower-confidence ("best available") recommendations are never
 * applied automatically: the user decides. Automatic analysis never touches a stored selection.
 */
class LoopRepository(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
) {
    private val dao get() = db.loops()

    fun observe(trackId: Long): Flow<LoopUiState> = combine(
        dao.observeAnalysis(trackId), dao.observeCandidates(trackId), dao.observeSelection(trackId),
    ) { a, c, s -> LoopUiState(a?.takeIf { it.isFullSong || it.status != AnalysisStatus.COMPLETED.name }, c, s) }

    suspend fun state(trackId: Long) = LoopUiState(dao.analysis(trackId), dao.candidates(trackId), dao.selection(trackId))

    // ------------------------------------------------------------ playback resolution

    suspend fun resolveForPlayback(track: TrackEntity): ResolvedTransition? = withContext(Dispatchers.IO) {
        val sel = dao.selection(track.id)
        if (sel != null && sel.valid) {
            val ok = verifySelection(track, sel)
            if (ok != null) return@withContext ok
        }
        if (!settings.current().useDetectedLoopByDefault) return@withContext null
        val a = dao.analysis(track.id) ?: return@withContext null
        if (!a.isFullSong || a.status != AnalysisStatus.COMPLETED.name) return@withContext null
        if ((a.algorithmVersion ?: 0) < TRANSITION_ALGORITHM_VERSION) return@withContext null
        if (a.outcome != TransitionOutcome.SEAMLESS.name) return@withContext null
        if (!analysisMatchesFile(track, a)) {
            dao.setStatus(track.id, AnalysisStatus.NEEDS_REANALYSIS.name, "The file changed since it was analysed.")
            return@withContext null
        }
        val best = dao.candidates(track.id).firstOrNull() ?: return@withContext null
        ResolvedTransition(track.id, best.toTransition(), best.sampleRate, LoopSelectionType.AUTO_DEFAULT, best.rank, saved = false)
    }

    private suspend fun analysisMatchesFile(track: TrackEntity, a: LoopAnalysisEntity): Boolean {
        if (a.fileSize == track.sizeBytes && a.fileModified == track.dateModified) return true
        val h = quickHash(track.uri) ?: return false
        return h == a.fileHash
    }

    /** Checks a stored selection against the current file. Returns what to play, or null. */
    private suspend fun verifySelection(track: TrackEntity, sel: TransitionSelectionEntity): ResolvedTransition? {
        val type = runCatching { LoopSelectionType.valueOf(sel.selectionType) }.getOrDefault(LoopSelectionType.MANUAL)
        val resolved = ResolvedTransition(
            track.id, if (type == LoopSelectionType.PLAIN_REPEAT) null else sel.toTransition(), sel.sampleRate, type, sel.candidateRank, saved = true,
        )
        if (type == LoopSelectionType.PLAIN_REPEAT) return resolved
        val stored = StoredIdentity(sel.fileUri, sel.fileSize, sel.fileModified, sel.fileHash)
        return when (IdentityMatcher.compare(stored, track.uri, track.sizeBytes, track.dateModified) { quickHash(track.uri) }) {
            IdentityMatch.SAME -> resolved
            IdentityMatch.MOVED -> {
                dao.upsertSelection(sel.copy(fileUri = track.uri, fileModified = track.dateModified))
                resolved
            }
            IdentityMatch.MODIFIED, IdentityMatch.DIFFERENT -> {
                // Deep verification: do the saved points still land on the same audio?
                val valid = runCatching { deepVerify(track, sel) }.getOrDefault(false)
                if (valid) {
                    dao.upsertSelection(sel.copy(fileUri = track.uri, fileSize = track.sizeBytes, fileModified = track.dateModified, fileHash = quickHash(track.uri), trackDurationMs = track.durationMs))
                    resolved
                } else {
                    dao.setSelectionValid(track.id, false)
                    setStatus(track.id, AnalysisStatus.NEEDS_REANALYSIS, "The file changed and the saved transition no longer matches the audio.")
                    null
                }
            }
        }
    }

    private fun deepVerify(track: TrackEntity, sel: TransitionSelectionEntity): Boolean {
        val sigOut = sel.signatureOut?.let { SeamSignature.decode(it) } ?: return false
        val sigIn = sel.signatureIn?.let { SeamSignature.decode(it) } ?: return false
        PcmSources.open(context, track.uri.toUri()).use { src ->
            val scale = src.sampleRate.toDouble() / sel.sampleRate
            val o = SeamSignature.compute(src, (sel.outStartFrame * scale).toLong())
            val i = SeamSignature.compute(src, (sel.inStartFrame * scale).toLong())
            val durationMs = if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else track.durationMs
            return LoopValidity.stillValid(sel.trackDurationMs, durationMs, SeamSignature.similarity(sigOut, o), SeamSignature.similarity(sigIn, i))
        }
    }

    // ------------------------------------------------------------ user selections

    /** Saves recommendation [rank] as the user's choice (replaces any previous selection). */
    suspend fun selectCandidate(track: TrackEntity, rank: Int): ResolvedTransition? = withContext(Dispatchers.IO) {
        val c = dao.candidates(track.id).firstOrNull { it.rank == rank } ?: return@withContext null
        save(track, LoopSelectionType.AUTO_SELECTED, rank, c.toTransition(), c.sampleRate, dao.analysis(track.id)?.algorithmVersion)
    }

    /**
     * Saves a transition made in the editor. It is validated as an end → beginning join (never an
     * internal section loop) and never replaced by automatic analysis.
     */
    suspend fun saveManual(track: TrackEntity, transition: SongTransition, sampleRate: Int): ResolvedTransition = withContext(Dispatchers.IO) {
        val totalFrames = track.durationMs * sampleRate / 1000
        TransitionRules.problem(transition, totalFrames, sampleRate)?.let { throw IllegalArgumentException(it) }
        // measure how alike the two overlapping regions are so the equal-power curve adapts
        val rho = runCatching {
            PcmSources.open(context, track.uri.toUri()).use { src ->
                val scale = src.sampleRate.toDouble() / sampleRate
                val n = (minOf(transition.crossfadeFrames, sampleRate * 2) * scale).toInt().coerceAtLeast(64)
                val o = src.readRegion((transition.outStartFrame * scale).toLong(), n).toMono(src.channels)
                val i = src.readRegion((transition.inStartFrame * scale).toLong(), n).toMono(src.channels)
                Crossfade.correlation(o, i)
            }
        }.getOrDefault(0.0).let { if (it.isNaN()) 0.0 else it }
        save(track, LoopSelectionType.MANUAL, null, transition.copy(correlation = rho), sampleRate, null)
    }

    /** Stores a transition brought in by an import (already validated and checked against the audio). */
    suspend fun saveImported(track: TrackEntity, type: LoopSelectionType, transition: SongTransition, sampleRate: Int, algo: Int?): ResolvedTransition =
        withContext(Dispatchers.IO) {
            TransitionRules.problem(transition, track.durationMs * sampleRate / 1000, sampleRate)?.let { throw IllegalArgumentException(it) }
            save(track, if (type == LoopSelectionType.AUTO_DEFAULT) LoopSelectionType.AUTO_SELECTED else type, null, transition, sampleRate, algo)
        }

    /** The user prefers ordinary repeat for this track. */
    suspend fun choosePlainRepeat(track: TrackEntity): ResolvedTransition = withContext(Dispatchers.IO) {
        val hash = track.quickHash ?: quickHash(track.uri)
        dao.upsertSelection(
            TransitionSelectionEntity(
                trackId = track.id, selectionType = LoopSelectionType.PLAIN_REPEAT.name, candidateRank = null, sampleRate = 1000,
                outStartFrame = 0, inStartFrame = 0, crossfadeFrames = 0, shape = FadeShape.EQUAL_POWER.name, correlation = 0.0,
                createdAt = System.currentTimeMillis(), algorithmVersion = null, fileUri = track.uri, fileSize = track.sizeBytes,
                fileModified = track.dateModified, fileHash = hash, trackDurationMs = track.durationMs, signatureOut = null, signatureIn = null,
            ),
        )
        ResolvedTransition(track.id, null, 1000, LoopSelectionType.PLAIN_REPEAT, null, saved = true)
    }

    private suspend fun save(track: TrackEntity, type: LoopSelectionType, rank: Int?, t: SongTransition, rate: Int, algo: Int?): ResolvedTransition {
        val (sigOut, sigIn, durationMs) = runCatching {
            PcmSources.open(context, track.uri.toUri()).use { src ->
                val scale = src.sampleRate.toDouble() / rate
                Triple(
                    SeamSignature.encode(SeamSignature.compute(src, (t.outStartFrame * scale).toLong())),
                    SeamSignature.encode(SeamSignature.compute(src, (t.inStartFrame * scale).toLong())),
                    if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else track.durationMs,
                )
            }
        }.getOrElse { Triple(null, null, track.durationMs) }
        val hash = track.quickHash ?: quickHash(track.uri)
        if (hash != null && track.quickHash == null) db.tracks().update(track.copy(quickHash = hash))
        dao.upsertSelection(
            TransitionSelectionEntity(
                trackId = track.id, selectionType = type.name, candidateRank = rank, sampleRate = rate,
                outStartFrame = t.outStartFrame, inStartFrame = t.inStartFrame, crossfadeFrames = t.crossfadeFrames, shape = t.shape.name,
                correlation = t.correlation, createdAt = System.currentTimeMillis(), algorithmVersion = algo,
                fileUri = track.uri, fileSize = track.sizeBytes, fileModified = track.dateModified, fileHash = hash,
                trackDurationMs = durationMs, signatureOut = sigOut, signatureIn = sigIn, valid = true,
            ),
        )
        return ResolvedTransition(track.id, t, rate, type, rank, saved = true)
    }

    /** Removes the user's selection so the automatic recommendation applies again. */
    suspend fun clearSelection(trackId: Long) = withContext(Dispatchers.IO) { dao.deleteSelection(trackId) }

    // ------------------------------------------------------------ analysis results

    suspend fun storeAnalysis(track: TrackEntity, r: TransitionAnalysisResult, fileHash: String?) {
        val status = if (r.outcome == TransitionOutcome.NONE) AnalysisStatus.NO_LOOP else AnalysisStatus.COMPLETED
        val b = r.boundaries
        val a = LoopAnalysisEntity(
            trackId = track.id, status = status.name, outcome = r.outcome.name,
            introStartFrame = b?.introStartFrame, contentEndFrame = b?.contentEndFrame, fadeOutStartFrame = b?.fadeOutStartFrame,
            fadeInEndFrame = b?.fadeInEndFrame, introTempoBpm = r.introTempoBpm, introKey = r.introKey, endingKey = r.endingKey,
            algorithmVersion = r.algorithmVersion, analyzedAt = System.currentTimeMillis(),
            fileUri = track.uri, fileSize = track.sizeBytes, fileModified = track.dateModified, fileHash = fileHash,
            sampleRate = r.sampleRate, channels = r.channels, totalFrames = r.totalFrames, tempoBpm = r.endingTempoBpm,
            tempoConfidence = null, message = r.message, waveform = r.waveform, waveformHopSeconds = r.waveformHopSeconds,
            analysisMillis = r.analysisMillis, truncated = false,
        )
        val cands = r.candidates.mapIndexed { i, c ->
            val s = c.scores
            val t = c.transition
            TransitionCandidateEntity(
                trackId = track.id, rank = i, sampleRate = c.sampleRate, outStartFrame = t.outStartFrame, inStartFrame = t.inStartFrame,
                crossfadeFrames = t.crossfadeFrames, shape = t.shape.name, correlation = t.correlation, quality = c.quality,
                confidence = c.confidence, beatMatched = c.beatMatched, timbre = s.timbre, harmony = s.harmony, loudness = s.loudness,
                rhythm = s.rhythm, transients = s.transients, completeness = s.completeness, stereo = s.stereo, clarity = s.clarity,
                rendered = s.rendered, skippedEndSeconds = c.skippedEndSeconds, skippedIntroSeconds = c.skippedIntroSeconds,
                explanation = c.explanation, algorithmVersion = r.algorithmVersion,
            )
        }
        dao.replaceAnalysis(a, cands)
        if (fileHash != null && track.quickHash != fileHash) db.tracks().byId(track.id)?.let { db.tracks().update(it.copy(quickHash = fileHash)) }
        // a chosen candidate stores its own frames; a manual transition is never touched
    }

    suspend fun setStatus(trackId: Long, status: AnalysisStatus, message: String? = null) {
        dao.ensureRow(trackId)
        dao.setStatus(trackId, status.name, message)
    }

    // ------------------------------------------------------------ file events from the library scan

    suspend fun onFileContentChanged(trackId: Long, newHash: String?) {
        val a = dao.analysis(trackId) ?: return
        if (newHash != null && newHash == a.fileHash) return
        if (a.status == AnalysisStatus.COMPLETED.name || a.status == AnalysisStatus.NO_LOOP.name) {
            dao.setStatus(trackId, AnalysisStatus.NEEDS_REANALYSIS.name, "The file changed since it was analysed.")
        }
        // the saved selection is verified against the audio the next time the track plays
    }

    suspend fun onFileMoved(trackId: Long, newUri: String) {
        dao.selection(trackId)?.let { dao.upsertSelection(it.copy(fileUri = newUri)) }
        dao.analysis(trackId)?.let { dao.upsertAnalysis(it.copy(fileUri = newUri)) }
    }

    private fun quickHash(uri: String): String? =
        runCatching { ContentInput.open(context, uri.toUri()).use { FileIdentity.quickHash(it) } }
            .onFailure { Log.w("LoopRepository", "hash failed for $uri: ${it.message}") }.getOrNull()
}

fun TransitionCandidateEntity.toTransition() = SongTransition(
    outStartFrame, inStartFrame, crossfadeFrames, runCatching { FadeShape.valueOf(shape) }.getOrDefault(FadeShape.EQUAL_POWER), correlation,
)

fun TransitionSelectionEntity.toTransition() = SongTransition(
    outStartFrame, inStartFrame, crossfadeFrames, runCatching { FadeShape.valueOf(shape) }.getOrDefault(FadeShape.EQUAL_POWER), correlation,
)
