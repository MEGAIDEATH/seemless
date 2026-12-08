package com.seemless.app.loop

import androidx.core.net.toUri
import android.content.Context
import android.net.Uri
import android.util.Log
import com.seemless.app.data.db.LoopAnalysisEntity
import com.seemless.app.data.db.LoopCandidateEntity
import com.seemless.app.data.db.LoopSelectionEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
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
import com.seemless.loopengine.LOOP_ALGORITHM_VERSION
import com.seemless.loopengine.LoopAnalysisOutcome
import com.seemless.loopengine.LoopAnalysisResult
import com.seemless.loopengine.LoopRegion
import com.seemless.loopengine.PcmSource
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.SmartLoopRules
import com.seemless.loopengine.MIN_LOOP_COVERAGE
import com.seemless.loopengine.readRegion
import com.seemless.loopengine.toMono
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.withContext

/** The loop that should play for a track, after priority rules and validation. */
data class ResolvedLoop(
    val trackId: Long,
    val startFrame: Long,
    val endFrame: Long,
    val sampleRate: Int,
    val crossfadeMs: Int,
    val correlation: Double,
    val type: LoopSelectionType,
    val candidateRank: Int?,
    /** True when this loop is stored as the user's selection (manual or chosen candidate). */
    val saved: Boolean,
) {
    val startMs: Long get() = startFrame * 1000 / sampleRate
    val endMs: Long get() = endFrame * 1000 / sampleRate
    val durationMs: Long get() = endMs - startMs

    /** Region in frames of a source decoded at [playbackRate]. */
    fun toRegion(playbackRate: Int, crossfadeOverrideMs: Int?): LoopRegion {
        val s = startFrame * playbackRate / sampleRate
        val e = endFrame * playbackRate / sampleRate
        val xf = (crossfadeOverrideMs ?: crossfadeMs) * playbackRate / 1000
        return LoopRegion(s, e, xf, correlation)
    }
}

data class LoopUiState(
    val analysis: LoopAnalysisEntity?,
    val candidates: List<LoopCandidateEntity>,
    val selection: LoopSelectionEntity?,
    /** Song length for the 70 % rule in frames at [usableRate] (null until known). */
    val usableFrames: Long? = null,
    val usableRate: Int = 44100,
) {
    val status: AnalysisStatus get() = analysis?.status?.let { runCatching { AnalysisStatus.valueOf(it) }.getOrNull() } ?: AnalysisStatus.NOT_ANALYZED

    /** Share of the song the saved loop covers, or null when unknown. */
    val selectionCoverage: Double? get() {
        val s = selection ?: return null
        s.coverage?.let { return it }
        val u = usableFrames ?: return null
        return SmartLoopRules.coverage(s.startFrame * usableRate / s.sampleRate, s.endFrame * usableRate / s.sampleRate, u)
    }

    /** The saved loop is kept but too short for Smart Loop (it was made before the 70 % rule). */
    val selectionTooShort: Boolean get() = selectionCoverage?.let { it < MIN_LOOP_COVERAGE - 1e-9 } == true
}

/** Raised when a loop covers less than 70 % of the song. */
class LoopTooShortException(val coverage: Double) :
    IllegalArgumentException("This loop covers ${(coverage * 100).toInt()} % of the song. Smart Loop needs at least 70 %.")

/**
 * Persistence and priority logic for loops. The database is the source of truth.
 *
 * Priority (highest first): saved MANUAL loop → saved AUTO_SELECTED candidate → best detected
 * candidate (AUTO_DEFAULT, not stored as a selection) → none. Automatic analysis never touches a
 * stored selection; only explicit user actions replace it.
 */
class LoopRepository(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
) {
    private val dao get() = db.loops()

    fun observe(trackId: Long): Flow<LoopUiState> = combine(
        dao.observeAnalysis(trackId), dao.observeCandidates(trackId), dao.observeSelection(trackId), db.tracks().observeById(trackId),
    ) { a, c, s, t -> withUsable(LoopUiState(a, c.filter { it.algorithmVersion >= LOOP_ALGORITHM_VERSION }, s), t) }

    suspend fun state(trackId: Long) = withUsable(
        LoopUiState(dao.analysis(trackId), dao.candidates(trackId).filter { it.algorithmVersion >= LOOP_ALGORITHM_VERSION }, dao.selection(trackId)),
        db.tracks().byId(trackId),
    )

    private fun withUsable(s: LoopUiState, t: TrackEntity?): LoopUiState {
        val a = s.analysis
        return if (a?.usableFrames != null && a.sampleRate != null) s.copy(usableFrames = a.usableFrames, usableRate = a.sampleRate)
        else if (t != null && t.durationMs > 0) s.copy(usableFrames = t.durationMs * 44100 / 1000, usableRate = 44100)
        else s
    }

    /** Song length for the 70 % rule, in frames at [rate]. */
    suspend fun usableFrames(track: TrackEntity, rate: Int): Long {
        val a = dao.analysis(track.id)
        if (a?.usableFrames != null && a.sampleRate != null && a.sampleRate > 0) return a.usableFrames * rate / a.sampleRate
        return track.durationMs * rate / 1000
    }

    // ------------------------------------------------------------ playback resolution

    suspend fun resolveForPlayback(track: TrackEntity): ResolvedLoop? = withContext(Dispatchers.IO) {
        val sel = dao.selection(track.id)
        if (sel != null && sel.valid) {
            // a loop saved before the 70 % rule is kept, but Smart Loop does not play it
            val cov = sel.coverage ?: SmartLoopRules.coverage(sel.startFrame, sel.endFrame, usableFrames(track, sel.sampleRate))
            if (cov >= MIN_LOOP_COVERAGE - 1e-9) {
                val ok = verifySelection(track, sel)
                if (ok != null) return@withContext ok
            } else return@withContext null
        }
        if (!settings.current().useDetectedLoopByDefault) return@withContext null
        val a = dao.analysis(track.id) ?: return@withContext null
        if (a.status != AnalysisStatus.COMPLETED.name) return@withContext null
        if ((a.algorithmVersion ?: 0) < LOOP_ALGORITHM_VERSION) return@withContext null
        if (!analysisMatchesFile(track, a)) {
            dao.setStatus(track.id, AnalysisStatus.NEEDS_REANALYSIS.name, "The file changed since it was analysed.")
            return@withContext null
        }
        val best = dao.candidates(track.id).firstOrNull { it.algorithmVersion >= LOOP_ALGORITHM_VERSION && it.coverage >= MIN_LOOP_COVERAGE - 1e-9 } ?: return@withContext null
        ResolvedLoop(track.id, best.startFrame, best.endFrame, best.sampleRate, best.crossfadeMs, best.correlation, LoopSelectionType.AUTO_DEFAULT, best.rank, saved = false)
    }

    private suspend fun analysisMatchesFile(track: TrackEntity, a: LoopAnalysisEntity): Boolean {
        if (a.fileSize == track.sizeBytes && a.fileModified == track.dateModified) return true
        val h = quickHash(track.uri) ?: return false
        return h == a.fileHash
    }

    /** Checks a stored selection against the current file. Returns the loop to use, or null. */
    private suspend fun verifySelection(track: TrackEntity, sel: LoopSelectionEntity): ResolvedLoop? {
        val stored = StoredIdentity(sel.fileUri, sel.fileSize, sel.fileModified, sel.fileHash)
        val match = IdentityMatcher.compare(stored, track.uri, track.sizeBytes, track.dateModified) { quickHash(track.uri) }
        val resolved = ResolvedLoop(
            track.id, sel.startFrame, sel.endFrame, sel.sampleRate, sel.crossfadeMs, sel.correlation,
            runCatching { LoopSelectionType.valueOf(sel.selectionType) }.getOrDefault(LoopSelectionType.MANUAL), sel.candidateRank, saved = true,
        )
        return when (match) {
            IdentityMatch.SAME -> resolved
            IdentityMatch.MOVED -> {
                dao.upsertSelection(sel.copy(fileUri = track.uri, fileModified = track.dateModified))
                resolved
            }
            IdentityMatch.MODIFIED, IdentityMatch.DIFFERENT -> {
                // Deep verification: do the saved loop points still land on the same audio?
                val valid = runCatching { deepVerify(track, sel) }.getOrDefault(false)
                if (valid) {
                    dao.upsertSelection(sel.copy(fileUri = track.uri, fileSize = track.sizeBytes, fileModified = track.dateModified, fileHash = quickHash(track.uri), trackDurationMs = track.durationMs))
                    resolved
                } else {
                    dao.setSelectionValid(track.id, false)
                    setStatus(track.id, AnalysisStatus.NEEDS_REANALYSIS, "The file changed and the saved loop no longer matches the audio.")
                    null
                }
            }
        }
    }

    private fun deepVerify(track: TrackEntity, sel: LoopSelectionEntity): Boolean {
        val sigA = sel.signatureA?.let { SeamSignature.decode(it) } ?: return false
        val sigB = sel.signatureB?.let { SeamSignature.decode(it) } ?: return false
        PcmSources.open(context, track.uri.toUri()).use { src ->
            val rateScale = src.sampleRate.toDouble() / sel.sampleRate
            val a = SeamSignature.compute(src, (sel.startFrame * rateScale).toLong())
            val b = SeamSignature.compute(src, (sel.endFrame * rateScale).toLong())
            val durationMs = if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else track.durationMs
            return LoopValidity.stillValid(sel.trackDurationMs, durationMs, SeamSignature.similarity(sigA, a), SeamSignature.similarity(sigB, b))
        }
    }

    // ------------------------------------------------------------ user selections

    /** Saves the candidate [rank] as the user's choice (replaces any previous selection). */
    suspend fun selectCandidate(track: TrackEntity, rank: Int): ResolvedLoop? = withContext(Dispatchers.IO) {
        val c = dao.candidates(track.id).firstOrNull { it.rank == rank } ?: return@withContext null
        val a = dao.analysis(track.id)
        save(track, LoopSelectionType.AUTO_SELECTED, rank, c.startFrame, c.endFrame, c.sampleRate, c.crossfadeMs, c.correlation, a?.algorithmVersion)
    }

    /** Saves a manual loop. Manual loops are never replaced by automatic analysis. */
    suspend fun saveManual(track: TrackEntity, startFrame: Long, endFrame: Long, sampleRate: Int): ResolvedLoop? = withContext(Dispatchers.IO) {
        require(endFrame > startFrame) { "B must be after A" }
        val cov = SmartLoopRules.coverage(startFrame, endFrame, usableFrames(track, sampleRate))
        if (cov < MIN_LOOP_COVERAGE - 1e-9) throw LoopTooShortException(cov)
        // measure the seam so the crossfade adapts to this particular choice
        val rho = runCatching {
            PcmSources.open(context, track.uri.toUri()).use { src ->
                val win = (src.sampleRate * 0.04).toInt()
                val scale = src.sampleRate.toDouble() / sampleRate
                val b = src.readRegionMono((endFrame * scale).toLong() - win / 2, win)
                val a = src.readRegionMono((startFrame * scale).toLong() - win / 2, win)
                Crossfade.correlation(a, b)
            }
        }.getOrDefault(0.0).let { if (it.isNaN()) 0.0 else it }
        val xf = Crossfade.recommendedMs(rho, (endFrame - startFrame) * 1000 / sampleRate)
        save(track, LoopSelectionType.MANUAL, null, startFrame, endFrame, sampleRate, xf, rho, null)
    }

    private suspend fun save(
        track: TrackEntity, type: LoopSelectionType, rank: Int?, start: Long, end: Long, rate: Int, xfMs: Int, rho: Double, algo: Int?,
    ): ResolvedLoop {
        val (sigA, sigB, durationMs) = runCatching {
            PcmSources.open(context, track.uri.toUri()).use { src ->
                val scale = src.sampleRate.toDouble() / rate
                Triple(
                    SeamSignature.encode(SeamSignature.compute(src, (start * scale).toLong())),
                    SeamSignature.encode(SeamSignature.compute(src, (end * scale).toLong())),
                    if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else track.durationMs,
                )
            }
        }.getOrElse { Triple(null, null, track.durationMs) }
        val hash = track.quickHash ?: quickHash(track.uri)
        if (hash != null && track.quickHash == null) db.tracks().update(track.copy(quickHash = hash))
        val entity = LoopSelectionEntity(
            trackId = track.id, selectionType = type.name, candidateRank = rank, startFrame = start, endFrame = end, sampleRate = rate,
            crossfadeMs = xfMs, correlation = rho, createdAt = System.currentTimeMillis(), algorithmVersion = algo,
            fileUri = track.uri, fileSize = track.sizeBytes, fileModified = track.dateModified, fileHash = hash,
            trackDurationMs = durationMs, signatureA = sigA, signatureB = sigB, valid = true,
            coverage = SmartLoopRules.coverage(start, end, usableFrames(track, rate)),
        )
        dao.upsertSelection(entity)
        return ResolvedLoop(track.id, start, end, rate, xfMs, rho, type, rank, saved = true)
    }

    /**
     * Saves a loop that came from a Seemless export (already matched to this file and checked by
     * the import planner). An exported automatic default becomes this device's selected loop.
     */
    suspend fun saveImported(track: TrackEntity, type: LoopSelectionType, startFrame: Long, endFrame: Long, sampleRate: Int, crossfadeMs: Int, correlation: Double, algo: Int?): ResolvedLoop =
        withContext(Dispatchers.IO) {
            require(startFrame >= 0 && endFrame > startFrame) { "The saved loop points are not valid" }
            // loops imported from 1.1 exports may be shorter than 70 %: they are kept (not played) like any older loop
            save(track, if (type == LoopSelectionType.AUTO_DEFAULT) LoopSelectionType.AUTO_SELECTED else type, null, startFrame, endFrame, sampleRate, crossfadeMs, correlation, algo)
        }

    /** Removes the user's selection so the best automatic recommendation applies again. */
    suspend fun clearSelection(trackId: Long) = withContext(Dispatchers.IO) { dao.deleteSelection(trackId) }

    // ------------------------------------------------------------ analysis results

    suspend fun storeAnalysis(track: TrackEntity, r: LoopAnalysisResult, fileHash: String?) {
        val status = if (r.outcome == LoopAnalysisOutcome.FOUND) AnalysisStatus.COMPLETED else AnalysisStatus.NO_LOOP
        val a = LoopAnalysisEntity(
            trackId = track.id, status = status.name, algorithmVersion = r.algorithmVersion, analyzedAt = System.currentTimeMillis(),
            fileUri = track.uri, fileSize = track.sizeBytes, fileModified = track.dateModified, fileHash = fileHash,
            sampleRate = r.sampleRate, channels = r.channels, totalFrames = r.totalFrames, tempoBpm = r.tempoBpm,
            tempoConfidence = r.tempoConfidence, message = r.message, waveform = r.waveform, waveformHopSeconds = r.waveformHopSeconds,
            analysisMillis = r.analysisMillis, truncated = r.truncated, usableFrames = r.usableFrames, exhaustive = r.exhaustive,
        )
        val cands = r.candidates.mapIndexed { i, c ->
            LoopCandidateEntity(
                trackId = track.id, rank = i, startFrame = c.startFrame, endFrame = c.endFrame, sampleRate = c.sampleRate, score = c.score,
                timbre = c.breakdown.timbre, harmony = c.breakdown.harmony, energy = c.breakdown.energy, seam = c.breakdown.seam,
                beat = c.breakdown.beat, lengthScore = c.breakdown.length, penalty = c.breakdown.penalty, correlation = c.seamCorrelation,
                crossfadeMs = c.crossfadeMs, beats = c.beats, explanation = c.explanation, algorithmVersion = r.algorithmVersion,
                coverage = c.coverage, confidence = c.confidence,
            )
        }
        dao.replaceAnalysis(a, cands)
        if (fileHash != null && track.quickHash != fileHash) db.tracks().byId(track.id)?.let { db.tracks().update(it.copy(quickHash = fileHash)) }
        // A previously chosen candidate refers to the old ranking; keep it (it stores its own frames),
        // a manual loop is never touched.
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

private fun PcmSource.readRegionMono(start: Long, frames: Int): FloatArray =
    readRegion(start.coerceAtLeast(0), frames).toMono(channels)
