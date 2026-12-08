package com.seemless.desktop.service

import com.seemless.core.identity.FileIdentity
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.identity.LoopValidity
import com.seemless.desktop.audio.Decoders
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import com.seemless.loopengine.AnalysisCancelledException
import com.seemless.loopengine.CancellationSignal
import com.seemless.loopengine.Crossfade
import com.seemless.loopengine.FadeShape
import com.seemless.loopengine.FileChannelInput
import com.seemless.loopengine.LoudnessMeter
import com.seemless.loopengine.LoudnessNormalization
import com.seemless.loopengine.LoudnessResult
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.SongTransition
import com.seemless.loopengine.TRANSITION_ALGORITHM_VERSION
import com.seemless.loopengine.TransitionAnalysisResult
import com.seemless.loopengine.TransitionAnalyzer
import com.seemless.loopengine.TransitionOutcome
import com.seemless.loopengine.TransitionRules
import com.seemless.loopengine.readRegion
import com.seemless.loopengine.toMono
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** What plays for a track (same meaning as on Android). transition == null means plain repeat. */
data class Resolved(val trackId: Long, val transition: SongTransition?, val sampleRate: Int, val type: LoopSelectionType, val rank: Int?, val saved: Boolean)

data class Candidate(val rank: Int, val sampleRate: Int, val t: SongTransition, val quality: Double, val confidence: Double, val beatMatched: Boolean, val explanation: String) {
    val outMs get() = t.outStartFrame * 1000 / sampleRate
    val inMs get() = t.inStartFrame * 1000 / sampleRate
    val xfMs get() = t.crossfadeFrames.toLong() * 1000 / sampleRate
}

data class AnalysisInfo(val status: String, val outcome: String?, val message: String?, val algorithmVersion: Int?, val sampleRate: Int?, val totalFrames: Long?,
                        val fileSize: Long?, val fileModified: Long?, val waveform: ByteArray?, val waveformHop: Double?, val introTempo: Double?, val endingTempo: Double?)

/**
 * Full-song transitions and loudness on the desktop: background analysis (one low-priority thread,
 * so playback is never starved), storage, resolution with file-identity checks, and the user's
 * choices. Manual transitions are never replaced by analysis.
 */
class Transitions(private val db: Database) {
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "SeemlessAnalysis").apply { isDaemon = true; priority = Thread.MIN_PRIORITY } }
    private val gains = ConcurrentHashMap<Long, Float>()
    @Volatile var normalizationEnabled = db.flag("normalization", true)
    @Volatile var useAutomatic = true
    var onChanged: (Long) -> Unit = {}

    init {
        db.query("SELECT l.trackId, l.lufs, l.truePeak, l.samplePeak FROM loudness l JOIN tracks t ON t.id = l.trackId WHERE l.fileSize = t.size AND l.fileModified = t.modified AND l.version = ?",
            LoudnessNormalization.VERSION) { it.getLong(1) to LoudnessResult(it.getDouble(2), it.getDouble(3), it.getDouble(4), 0, 0, 0.0) }
            .forEach { (id, r) -> gains[id] = LoudnessNormalization.linear(LoudnessNormalization.gainDb(r)) }
    }

    fun gainFor(id: Long): Float = if (normalizationEnabled) gains[id] ?: 1f else 1f
    fun isMeasured(id: Long) = gains.containsKey(id)
    fun setNormalization(on: Boolean) { normalizationEnabled = on; db.setSetting("normalization", on.toString()) }

    fun storeLoudness(t: DTrack, r: LoudnessResult) {
        db.update("INSERT OR REPLACE INTO loudness(trackId, lufs, truePeak, samplePeak, version, fileSize, fileModified) VALUES (?,?,?,?,?,?,?)",
            t.id, r.integratedLufs, r.truePeakDb, r.samplePeakDb, LoudnessNormalization.VERSION, t.size, t.modified)
        gains[t.id] = LoudnessNormalization.linear(LoudnessNormalization.gainDb(r))
        onChanged(t.id)
    }

    fun loudness(id: Long): LoudnessResult? = db.one("SELECT lufs, truePeak, samplePeak FROM loudness WHERE trackId = ?", id) { LoudnessResult(it.getDouble(1), it.getDouble(2), it.getDouble(3), 0, 0, 0.0) }

    fun measureIfNeeded(t: DTrack) {
        if (gains.containsKey(t.id) || !t.playable) return
        worker.submit { runCatching { Decoders.open(t.file).use { storeLoudness(t, LoudnessMeter.measure(it)) } } }
    }

    // ------------------------------------------------------------------ analysis

    private val running = ConcurrentHashMap<Long, AtomicBoolean>()
    val busy: Boolean get() = running.isNotEmpty()

    /** Analyses [t] in the background (transition + loudness in one decoding pass). */
    fun analyze(t: DTrack, done: (TransitionAnalysisResult?) -> Unit = {}) {
        if (running.containsKey(t.id)) return
        val cancel = AtomicBoolean(false)
        running[t.id] = cancel
        setStatus(t.id, "ANALYZING", null)
        worker.submit {
            try {
                val r = analyzeNow(t, CancellationSignal { cancel.get() })
                done(r)
            } catch (e: AnalysisCancelledException) { setStatus(t.id, "WAITING", null); done(null) }
            catch (e: Throwable) { setStatus(t.id, "FAILED", e.message ?: e.javaClass.simpleName); done(null) }
            finally { running.remove(t.id); onChanged(t.id) }
        }
    }

    fun analyzeNow(t: DTrack, cancel: CancellationSignal = CancellationSignal.NONE): TransitionAnalysisResult {
        val r = TransitionAnalyzer().analyze(Decoders.factory(t.file), cancel)
        store(t, r)
        r.loudness?.let { storeLoudness(t, it) }
        return r
    }

    private fun setStatus(id: Long, status: String, message: String?) {
        if (db.update("UPDATE transition_analysis SET status = ?, message = ? WHERE trackId = ?", status, message, id) == 0)
            db.update("INSERT INTO transition_analysis(trackId, status, message) VALUES (?,?,?)", id, status, message)
    }

    fun store(t: DTrack, r: TransitionAnalysisResult) = db.transaction {
        db.update("DELETE FROM transition_candidates WHERE trackId = ?", t.id)
        db.update("INSERT OR REPLACE INTO transition_analysis(trackId, status, outcome, message, algorithmVersion, sampleRate, totalFrames, fileSize, fileModified, introTempo, endingTempo, introKey, endingKey, waveform, waveformHop, analyzedAt, millis) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            t.id, if (r.outcome == TransitionOutcome.NONE) "NO_LOOP" else "COMPLETED", r.outcome.name, r.message, r.algorithmVersion, r.sampleRate, r.totalFrames,
            t.size, t.modified, r.introTempoBpm, r.endingTempoBpm, r.introKey, r.endingKey, r.waveform, r.waveformHopSeconds, System.currentTimeMillis(), r.analysisMillis)
        r.candidates.forEachIndexed { i, c ->
            db.update("INSERT INTO transition_candidates(trackId, rank, sampleRate, outStart, inStart, crossfade, shape, correlation, quality, confidence, beatMatched, explanation) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                t.id, i, c.sampleRate, c.transition.outStartFrame, c.transition.inStartFrame, c.transition.crossfadeFrames, c.transition.shape.name,
                c.transition.correlation, c.quality, c.confidence, c.beatMatched, c.explanation)
        }
    }

    fun analysis(id: Long): AnalysisInfo? = db.one("SELECT status, outcome, message, algorithmVersion, sampleRate, totalFrames, fileSize, fileModified, waveform, waveformHop, introTempo, endingTempo FROM transition_analysis WHERE trackId = ?", id) {
        AnalysisInfo(it.getString(1), it.getString(2), it.getString(3), it.getInt(4).takeIf { _ -> true }, it.getInt(5), it.getLong(6), it.getLong(7), it.getLong(8), it.getBytes(9), it.getDouble(10), it.getDouble(11).takeIf { v -> v > 0 }, it.getDouble(12).takeIf { v -> v > 0 })
    }

    fun candidates(id: Long): List<Candidate> = db.query("SELECT rank, sampleRate, outStart, inStart, crossfade, shape, correlation, quality, confidence, beatMatched, explanation FROM transition_candidates WHERE trackId = ? ORDER BY rank", id) {
        Candidate(it.getInt(1), it.getInt(2), SongTransition(it.getLong(3), it.getLong(4), it.getInt(5), FadeShape.valueOf(it.getString(6)), it.getDouble(7)), it.getDouble(8), it.getDouble(9), it.getInt(10) == 1, it.getString(11))
    }

    // ------------------------------------------------------------------ resolution

    data class Selection(val type: LoopSelectionType, val rank: Int?, val sampleRate: Int, val t: SongTransition, val fileSize: Long, val fileModified: Long, val hash: String?,
                         val sigOut: FloatArray?, val sigIn: FloatArray?, val durationMs: Long, val createdAt: Long, val valid: Boolean, val algorithmVersion: Int?)

    fun selection(id: Long): Selection? = db.one("SELECT type, rank, sampleRate, outStart, inStart, crossfade, shape, correlation, fileSize, fileModified, hash, signatureOut, signatureIn, durationMs, createdAt, valid, algorithmVersion FROM transition_selections WHERE trackId = ?", id) {
        Selection(LoopSelectionType.valueOf(it.getString(1)), it.getInt(2).takeIf { _ -> !it.wasNull() }, it.getInt(3),
            SongTransition(it.getLong(4), it.getLong(5), it.getInt(6), FadeShape.valueOf(it.getString(7)), it.getDouble(8)), it.getLong(9), it.getLong(10), it.getString(11),
            it.getBytes(12)?.let(SeamSignature::decode), it.getBytes(13)?.let(SeamSignature::decode), it.getLong(14), it.getLong(15), it.getInt(16) == 1, it.getInt(17))
    }

    /** What plays for [t] now: a valid saved choice, else the automatic seamless result, else null. */
    fun resolve(t: DTrack): Resolved? {
        val sel = selection(t.id)
        if (sel != null && sel.valid) {
            if (sel.type == LoopSelectionType.PLAIN_REPEAT) return Resolved(t.id, null, 1000, sel.type, null, true)
            val same = sel.fileSize == t.size && sel.fileModified == t.modified ||
                (sel.hash != null && sel.hash == runCatching { FileChannelInput.open(t.file).use { FileIdentity.quickHash(it) } }.getOrNull())
            if (same || deepVerify(t, sel)) return Resolved(t.id, sel.t, sel.sampleRate, sel.type, sel.rank, true)
            db.update("UPDATE transition_selections SET valid = 0 WHERE trackId = ?", t.id)
        }
        if (!useAutomatic) return null
        val a = analysis(t.id) ?: return null
        if (a.status != "COMPLETED" || a.outcome != TransitionOutcome.SEAMLESS.name || (a.algorithmVersion ?: 0) < TRANSITION_ALGORITHM_VERSION) return null
        if (a.fileSize != t.size || a.fileModified != t.modified) { setStatus(t.id, "NEEDS_REANALYSIS", "The file changed since it was analysed."); return null }
        val best = candidates(t.id).firstOrNull() ?: return null
        return Resolved(t.id, best.t, best.sampleRate, LoopSelectionType.AUTO_DEFAULT, best.rank, false)
    }

    private fun deepVerify(t: DTrack, s: Selection): Boolean = runCatching {
        val so = s.sigOut ?: return false; val si = s.sigIn ?: return false
        Decoders.open(t.file).use { src ->
            val k = src.sampleRate.toDouble() / s.sampleRate
            val o = SeamSignature.compute(src, (s.t.outStartFrame * k).toLong()); val i = SeamSignature.compute(src, (s.t.inStartFrame * k).toLong())
            LoopValidity.stillValid(s.durationMs, if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else t.durationMs, SeamSignature.similarity(so, o), SeamSignature.similarity(si, i))
        }
    }.getOrDefault(false)

    /** Loopable = a valid saved transition or a current automatic seamless one, for the unchanged file. */
    fun loopableIds(): Set<Long> = db.query(
        "SELECT t.id FROM tracks t LEFT JOIN transition_selections s ON s.trackId = t.id AND s.valid = 1 AND s.type != 'PLAIN_REPEAT' AND s.fileSize = t.size AND s.fileModified = t.modified " +
            "LEFT JOIN transition_analysis a ON a.trackId = t.id AND a.status = 'COMPLETED' AND a.outcome = 'SEAMLESS' AND a.algorithmVersion >= ? AND a.fileSize = t.size AND a.fileModified = t.modified " +
            "WHERE t.available = 1 AND t.playable = 1 AND (s.trackId IS NOT NULL OR a.trackId IS NOT NULL)", TRANSITION_ALGORITHM_VERSION) { it.getLong(1) }.toSet()

    // ------------------------------------------------------------------ choices

    fun save(t: DTrack, type: LoopSelectionType, rank: Int?, tr: SongTransition, rate: Int, algo: Int?): Resolved {
        val (so, si, dur) = runCatching {
            Decoders.open(t.file).use { src ->
                val k = src.sampleRate.toDouble() / rate
                Triple(SeamSignature.encode(SeamSignature.compute(src, (tr.outStartFrame * k).toLong())), SeamSignature.encode(SeamSignature.compute(src, (tr.inStartFrame * k).toLong())),
                    if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else t.durationMs)
            }
        }.getOrElse { Triple(null, null, t.durationMs) }
        db.update("INSERT OR REPLACE INTO transition_selections(trackId, type, rank, sampleRate, outStart, inStart, crossfade, shape, correlation, algorithmVersion, fileSize, fileModified, hash, signatureOut, signatureIn, durationMs, createdAt, valid) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1)",
            t.id, type.name, rank, rate, tr.outStartFrame, tr.inStartFrame, tr.crossfadeFrames, tr.shape.name, tr.correlation, algo, t.size, t.modified, t.hash, so, si, dur, System.currentTimeMillis())
        onChanged(t.id)
        return Resolved(t.id, tr, rate, type, rank, true)
    }

    fun selectCandidate(t: DTrack, rank: Int): Resolved? = candidates(t.id).firstOrNull { it.rank == rank }?.let { save(t, LoopSelectionType.AUTO_SELECTED, rank, it.t, it.sampleRate, analysis(t.id)?.algorithmVersion) }

    fun saveManual(t: DTrack, tr: SongTransition, rate: Int): Resolved {
        TransitionRules.problem(tr, t.durationMs * rate / 1000, rate)?.let { throw IllegalArgumentException(it) }
        val rho = runCatching {
            Decoders.open(t.file).use { src ->
                val k = src.sampleRate.toDouble() / rate
                val n = (minOf(tr.crossfadeFrames, rate * 2) * k).toInt().coerceAtLeast(64)
                Crossfade.correlation(src.readRegion((tr.outStartFrame * k).toLong(), n).toMono(src.channels), src.readRegion((tr.inStartFrame * k).toLong(), n).toMono(src.channels))
            }
        }.getOrDefault(0.0).let { if (it.isNaN()) 0.0 else it }
        return save(t, LoopSelectionType.MANUAL, null, tr.copy(correlation = rho), rate, null)
    }

    fun saveImported(t: DTrack, type: LoopSelectionType, tr: SongTransition, rate: Int, algo: Int?): Resolved {
        TransitionRules.problem(tr, t.durationMs * rate / 1000, rate)?.let { throw IllegalArgumentException(it) }
        return save(t, if (type == LoopSelectionType.AUTO_DEFAULT) LoopSelectionType.AUTO_SELECTED else type, null, tr, rate, algo)
    }

    fun choosePlainRepeat(t: DTrack): Resolved {
        db.update("INSERT OR REPLACE INTO transition_selections(trackId, type, rank, sampleRate, outStart, inStart, crossfade, shape, correlation, algorithmVersion, fileSize, fileModified, hash, durationMs, createdAt, valid) VALUES (?, 'PLAIN_REPEAT', NULL, 1000, 0, 0, 0, 'EQUAL_POWER', 0, NULL, ?, ?, ?, ?, ?, 1)",
            t.id, t.size, t.modified, t.hash, t.durationMs, System.currentTimeMillis())
        onChanged(t.id)
        return Resolved(t.id, null, 1000, LoopSelectionType.PLAIN_REPEAT, null, true)
    }

    fun clearSelection(t: DTrack) { db.update("DELETE FROM transition_selections WHERE trackId = ?", t.id); onChanged(t.id) }

    fun shutdown() = worker.shutdownNow()
}
