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
import com.seemless.loopengine.FileChannelInput
import com.seemless.loopengine.LOOP_ALGORITHM_VERSION
import com.seemless.loopengine.LoopAnalysisOutcome
import com.seemless.loopengine.LoopAnalysisResult
import com.seemless.loopengine.LoopAnalyzer
import com.seemless.loopengine.LoopRegion
import com.seemless.loopengine.LoudnessMeter
import com.seemless.loopengine.LoudnessNormalization
import com.seemless.loopengine.LoudnessResult
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.readRegion
import com.seemless.loopengine.toMono
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** The loop that plays for a track (same meaning as on Android): playback jumps from end back to start. */
data class Resolved(
    val trackId: Long, val startFrame: Long, val endFrame: Long, val sampleRate: Int, val crossfadeMs: Int, val correlation: Double,
    val type: LoopSelectionType, val rank: Int?, val saved: Boolean,
) {
    val startMs get() = startFrame * 1000 / sampleRate
    val endMs get() = endFrame * 1000 / sampleRate
    val durationMs get() = endMs - startMs

    /** The loop in frames of a source decoded at [rate]; [crossfadeOverrideMs] replaces the adaptive crossfade. */
    fun toRegion(rate: Int, crossfadeOverrideMs: Int? = null) =
        LoopRegion(startFrame * rate / sampleRate, endFrame * rate / sampleRate, (crossfadeOverrideMs ?: crossfadeMs) * rate / 1000, correlation)
}

data class Candidate(val rank: Int, val sampleRate: Int, val startFrame: Long, val endFrame: Long, val crossfadeMs: Int, val correlation: Double,
                     val score: Double, val beats: Int?, val explanation: String, val coverage: Double = 0.0, val confidence: Double = 0.0) {
    val startMs get() = startFrame * 1000 / sampleRate
    val endMs get() = endFrame * 1000 / sampleRate
    val durationMs get() = endMs - startMs
}

data class AnalysisInfo(val status: String, val message: String?, val algorithmVersion: Int?, val sampleRate: Int?, val totalFrames: Long?,
                        val fileSize: Long?, val fileModified: Long?, val waveform: ByteArray?, val waveformHop: Double?, val tempo: Double?,
                        val usableFrames: Long? = null, val exhaustive: Boolean = false)

/**
 * Seamless loops and loudness on the desktop: background analysis (one low-priority thread, so
 * playback is never starved), storage, resolution with file-identity checks, and the user's
 * choices. Manual loops are never replaced by analysis. Same rules as Seemless 1.0 on Android.
 */
class Loops(private val db: Database) {
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "SeemlessAnalysis").apply { isDaemon = true; priority = Thread.MIN_PRIORITY } }
    private val gains = ConcurrentHashMap<Long, Float>()
    private val measured = ConcurrentHashMap<Long, LoudnessResult>()
    private val manual = ConcurrentHashMap<Long, Double>()
    @Volatile var targetLufs: Double = db.setting("normTarget")?.toDoubleOrNull() ?: LoudnessNormalization.TARGET_LUFS
        private set
    @Volatile var normalizationEnabled = db.flag("normalization", true)
    @Volatile var gainMode: com.seemless.loopengine.GainMode = db.setting("gainMode")?.let { v -> com.seemless.loopengine.GainMode.entries.firstOrNull { it.name == v } } ?: com.seemless.loopengine.GainMode.TRACK
        private set
    @Volatile var useReplayGain: Boolean = db.flag("replayGain", true)
        private set
    private val info = ConcurrentHashMap<Long, Database.GainInfo>()
    @Volatile private var albums: Map<String, LoudnessResult> = emptyMap()
    @Volatile var useAutomatic = db.flag("useDetectedLoop", true)
    @Volatile var playIntroOnce = db.flag("playIntroOnce", true)
    /** Fixed crossfade in ms, or null for the adaptive one. */
    @Volatile var crossfadeOverrideMs: Int? = db.setting("crossfadeMs")?.toIntOrNull()
    var onChanged: (Long) -> Unit = {}

    init {
        db.query("SELECT l.trackId, l.lufs, l.truePeak, l.samplePeak FROM loudness l JOIN tracks t ON t.id = l.trackId WHERE l.fileSize = t.size AND l.fileModified = t.modified AND l.version = ?",
            LoudnessNormalization.VERSION) { it.getLong(1) to LoudnessResult(it.getDouble(2), it.getDouble(3), it.getDouble(4), 0, 0, 0.0) }
            .forEach { (id, r) -> measured[id] = r }
        db.query("SELECT trackId, manualDb FROM gain_manual") { it.getLong(1) to it.getDouble(2) }.forEach { (id, m) -> manual[id] = m }
        refreshGainInfo()
    }

    /** Album grouping and ReplayGain tags of the library (call after a scan). */
    fun refreshGainInfo() {
        info.clear(); db.gainInfo().forEach { info[it.id] = it }
        recomputeAll()
    }

    private fun recomputeAll() {
        if (gainMode == com.seemless.loopengine.GainMode.ALBUM) {
            albums = info.values.filter { it.albumKey != null }.groupBy { it.albumKey!! }.mapNotNull { (k, members) ->
                LoudnessNormalization.album(members.mapNotNull { m -> measured[m.id]?.let { it to m.durationSec } })?.let { k to it }
            }.toMap()
        }
        val ids = HashSet<Long>(measured.keys); ids += manual.keys
        info.values.forEach { if (it.rg != null) ids += it.id }
        ids.forEach(::recompute)
    }

    /** Album mode: the album's ReplayGain tag or its measured songs combined; track mode: the song's tag or measurement. */
    private fun basis(id: Long): LoudnessResult? {
        val i = info[id]
        val key = i?.albumKey
        val rg = i?.rg
        if (gainMode == com.seemless.loopengine.GainMode.ALBUM && key != null) {
            if (useReplayGain && rg != null) rg.albumGainDb?.let { return LoudnessNormalization.fromReplayGain(it, rg.albumPeak) }
            albums[key]?.let { return it }
        }
        if (useReplayGain && rg != null) rg.trackGainDb?.let { return LoudnessNormalization.fromReplayGain(it, rg.trackPeak) }
        return measured[id]
    }

    fun setGainMode(m: com.seemless.loopengine.GainMode) { gainMode = m; db.setSetting("gainMode", m.name); recomputeAll() }
    fun setUseReplayGain(on: Boolean) { useReplayGain = on; db.setSetting("replayGain", on.toString()); recomputeAll() }

    private fun recompute(id: Long) {
        val r = basis(id); val m = manual[id]
        if (r == null && m == null) { gains.remove(id); return }
        gains[id] = LoudnessNormalization.linear(LoudnessNormalization.decide(r, targetLufs, m ?: 0.0).appliedDb)
    }

    fun decision(id: Long) = LoudnessNormalization.decide(basis(id), targetLufs, manual[id] ?: 0.0)
    fun manualDb(id: Long): Double? = manual[id]
    fun setTarget(lufs: Double) { targetLufs = lufs; db.setSetting("normTarget", lufs.toString()); recomputeAll() }
    fun setManual(id: Long, dbValue: Double) {
        val v = dbValue.coerceIn(-LoudnessNormalization.MANUAL_RANGE_DB, LoudnessNormalization.MANUAL_RANGE_DB)
        db.update("INSERT OR REPLACE INTO gain_manual(trackId, manualDb) VALUES (?,?)", id, v); manual[id] = v; recompute(id); onChanged(id)
    }
    fun resetManual(id: Long) { db.update("DELETE FROM gain_manual WHERE trackId = ?", id); manual.remove(id); recompute(id); onChanged(id) }

    fun gainFor(id: Long): Float = if (normalizationEnabled) gains[id] ?: 1f else 1f
    fun isMeasured(id: Long) = measured.containsKey(id)
    fun setNormalization(on: Boolean) { normalizationEnabled = on; db.setSetting("normalization", on.toString()) }
    fun saveUseAutomatic(on: Boolean) { useAutomatic = on; db.setSetting("useDetectedLoop", on.toString()) }
    fun savePlayIntroOnce(on: Boolean) { playIntroOnce = on; db.setSetting("playIntroOnce", on.toString()) }
    fun setCrossfadeOverride(ms: Int?) { crossfadeOverrideMs = ms; db.setSetting("crossfadeMs", ms?.toString() ?: "") }

    fun storeLoudness(t: DTrack, r: LoudnessResult) {
        db.update("INSERT OR REPLACE INTO loudness(trackId, lufs, truePeak, samplePeak, version, fileSize, fileModified) VALUES (?,?,?,?,?,?,?)",
            t.id, r.integratedLufs, r.truePeakDb, r.samplePeakDb, LoudnessNormalization.VERSION, t.size, t.modified)
        measured[t.id] = r
        if (gainMode == com.seemless.loopengine.GainMode.ALBUM) recomputeAll() else recompute(t.id)
        onChanged(t.id)
    }

    fun loudness(id: Long): LoudnessResult? = db.one("SELECT lufs, truePeak, samplePeak FROM loudness WHERE trackId = ?", id) { LoudnessResult(it.getDouble(1), it.getDouble(2), it.getDouble(3), 0, 0, 0.0) }

    fun measureIfNeeded(t: DTrack) {
        if (measured.containsKey(t.id) || !t.playable) return
        worker.submit { runCatching { Decoders.open(t.file).use { storeLoudness(t, LoudnessMeter.measure(it)) } } }
    }

    // ------------------------------------------------------------------ analysis

    private val running = ConcurrentHashMap<Long, AtomicBoolean>()
    val busy: Boolean get() = running.isNotEmpty()

    /** Analyses [t] in the background (loops + loudness in one decoding pass). */
    fun analyze(t: DTrack, thorough: Boolean = false, done: (LoopAnalysisResult?) -> Unit = {}) {
        if (running.containsKey(t.id)) return
        val cancel = AtomicBoolean(false)
        running[t.id] = cancel
        setStatus(t.id, "ANALYZING", null)
        worker.submit {
            try {
                done(analyzeNow(t, CancellationSignal { cancel.get() }, thorough))
            } catch (e: AnalysisCancelledException) { setStatus(t.id, "WAITING", null); done(null) }
            catch (e: Throwable) { setStatus(t.id, "FAILED", e.message ?: e.javaClass.simpleName); done(null) }
            finally { running.remove(t.id); onChanged(t.id) }
        }
    }

    fun analyzeNow(t: DTrack, cancel: CancellationSignal = CancellationSignal.NONE, thorough: Boolean = false): LoopAnalysisResult {
        val r = LoopAnalyzer(com.seemless.loopengine.LoopAnalysisConfig(exhaustive = thorough)).analyze(Decoders.factory(t.file), cancel)
        store(t, r)
        r.loudness?.let { storeLoudness(t, it) }
        return r
    }

    private fun setStatus(id: Long, status: String, message: String?) {
        if (db.update("UPDATE loop_analysis SET status = ?, message = ? WHERE trackId = ?", status, message, id) == 0)
            db.update("INSERT INTO loop_analysis(trackId, status, message) VALUES (?,?,?)", id, status, message)
    }

    fun store(t: DTrack, r: LoopAnalysisResult) = db.transaction {
        db.update("DELETE FROM loop_candidates WHERE trackId = ?", t.id)
        db.update("INSERT OR REPLACE INTO loop_analysis(trackId, status, message, algorithmVersion, sampleRate, totalFrames, fileSize, fileModified, tempo, waveform, waveformHop, analyzedAt, millis, usableFrames, exhaustive) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            t.id, if (r.outcome == LoopAnalysisOutcome.FOUND) "COMPLETED" else "NO_LOOP", r.message, r.algorithmVersion, r.sampleRate, r.totalFrames,
            t.size, t.modified, r.tempoBpm, r.waveform, r.waveformHopSeconds, System.currentTimeMillis(), r.analysisMillis, r.usableFrames, if (r.exhaustive) 1 else 0)
        r.candidates.forEachIndexed { i, c ->
            db.update("INSERT INTO loop_candidates(trackId, rank, sampleRate, startFrame, endFrame, crossfadeMs, correlation, score, beats, explanation, coverage, confidence) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                t.id, i, c.sampleRate, c.startFrame, c.endFrame, c.crossfadeMs, c.seamCorrelation, c.score, c.beats, c.explanation, c.coverage, c.confidence)
        }
    }

    // ------------------------------------------------------------------ library scan

    /** Progress of the library scan; counts are for this run. */
    data class ScanProgress(val total: Int = 0, val done: Int = 0, val withLoop: Int = 0, val noLoop: Int = 0, val failed: Int = 0,
                            val running: Boolean = false, val paused: Boolean = false, val current: String? = null)
    @Volatile var scan = ScanProgress(); private set
    private val scanCancel = AtomicBoolean(false)
    private val scanPause = AtomicBoolean(false)

    /**
     * Analyses every playable song that has no current result (or all of them with [reanalyze]), one
     * at a time at low priority. Results are stored as they come, so a scan stopped by closing the app
     * continues where it was when started again.
     */
    fun startScan(tracks: List<DTrack>, reanalyze: Boolean = false, onChange: () -> Unit = {}) {
        if (scan.running) return
        val done = if (reanalyze) emptySet() else db.query("SELECT trackId FROM loop_analysis WHERE status IN ('COMPLETED', 'NO_LOOP') AND algorithmVersion >= ?", LOOP_ALGORITHM_VERSION) { it.getLong(1) }.toSet()
        val todo = tracks.filter { it.playable && !it.unloopable && it.id !in done }
        scanCancel.set(false); scanPause.set(false)
        scan = ScanProgress(total = todo.size, running = true)
        onChange()
        Thread({
            for (t in todo) {
                while (scanPause.get() && !scanCancel.get()) Thread.sleep(200)
                if (scanCancel.get()) break
                scan = scan.copy(current = t.title)
                onChange()
                val r = runCatching { analyzeNow(t, CancellationSignal { scanCancel.get() }) }
                scan = when {
                    r.isFailure && r.exceptionOrNull() is AnalysisCancelledException -> scan
                    r.isFailure -> { setStatus(t.id, "FAILED", r.exceptionOrNull()?.message); scan.copy(done = scan.done + 1, failed = scan.failed + 1) }
                    r.getOrNull()?.outcome == LoopAnalysisOutcome.FOUND -> scan.copy(done = scan.done + 1, withLoop = scan.withLoop + 1)
                    else -> scan.copy(done = scan.done + 1, noLoop = scan.noLoop + 1)
                }
                onChanged(t.id)
                onChange()
            }
            scan = scan.copy(running = false, paused = false, current = null)
            onChange()
        }, "SeemlessLoopScan").apply { isDaemon = true; priority = Thread.MIN_PRIORITY; start() }
    }

    fun pauseScan(paused: Boolean) { scanPause.set(paused); scan = scan.copy(paused = paused) }
    fun cancelScan() { scanCancel.set(true) }

    fun analysis(id: Long): AnalysisInfo? = db.one("SELECT status, message, algorithmVersion, sampleRate, totalFrames, fileSize, fileModified, waveform, waveformHop, tempo, usableFrames, exhaustive FROM loop_analysis WHERE trackId = ?", id) {
        AnalysisInfo(it.getString(1), it.getString(2), it.getInt(3), it.getInt(4), it.getLong(5), it.getLong(6), it.getLong(7), it.getBytes(8), it.getDouble(9), it.getDouble(10).takeIf { v -> v > 0 },
            it.getLong(11).takeIf { _ -> !it.wasNull() }, it.getInt(12) == 1)
    }

    /** Song length for the 70 % rule, in frames at [rate]: the analysed usable length, else the duration. */
    fun usableFrames(t: DTrack, rate: Int): Long {
        val a = analysis(t.id)
        if (a?.usableFrames != null && (a.sampleRate ?: 0) > 0) return a.usableFrames * rate / a.sampleRate!!
        return t.durationMs * rate / 1000
    }

    fun coverage(t: DTrack, start: Long, end: Long, rate: Int) = com.seemless.loopengine.SmartLoopRules.coverage(start, end, usableFrames(t, rate))

    fun candidates(id: Long): List<Candidate> = db.query("SELECT rank, sampleRate, startFrame, endFrame, crossfadeMs, correlation, score, beats, explanation, coverage, confidence FROM loop_candidates WHERE trackId = ? ORDER BY rank", id) {
        Candidate(it.getInt(1), it.getInt(2), it.getLong(3), it.getLong(4), it.getInt(5), it.getDouble(6), it.getDouble(7), it.getInt(8).takeIf { _ -> !it.wasNull() }, it.getString(9),
            it.getDouble(10), it.getDouble(11))
    }

    // ------------------------------------------------------------------ resolution

    data class Selection(val type: LoopSelectionType, val rank: Int?, val sampleRate: Int, val startFrame: Long, val endFrame: Long, val crossfadeMs: Int, val correlation: Double,
                         val fileSize: Long, val fileModified: Long, val hash: String?, val sigA: FloatArray?, val sigB: FloatArray?, val durationMs: Long,
                         val createdAt: Long, val valid: Boolean, val algorithmVersion: Int?)

    fun selection(id: Long): Selection? = db.one("SELECT type, rank, sampleRate, startFrame, endFrame, crossfadeMs, correlation, fileSize, fileModified, hash, signatureA, signatureB, durationMs, createdAt, valid, algorithmVersion FROM loop_selections WHERE trackId = ?", id) {
        Selection(LoopSelectionType.valueOf(it.getString(1)), it.getInt(2).takeIf { _ -> !it.wasNull() }, it.getInt(3), it.getLong(4), it.getLong(5), it.getInt(6), it.getDouble(7),
            it.getLong(8), it.getLong(9), it.getString(10), it.getBytes(11)?.let(SeamSignature::decode), it.getBytes(12)?.let(SeamSignature::decode), it.getLong(13), it.getLong(14),
            it.getInt(15) == 1, it.getInt(16))
    }

    /** What loops for [t] now: a valid saved choice, else the best automatic loop (if allowed), else null. */
    fun resolve(t: DTrack): Resolved? {
        val sel = selection(t.id)
        // a loop saved before the 70 % rule stays in the database but Smart Loop does not play it
        if (sel != null && sel.valid && coverage(t, sel.startFrame, sel.endFrame, sel.sampleRate) < com.seemless.loopengine.MIN_LOOP_COVERAGE - 1e-9) return null
        if (sel != null && sel.valid) {
            val same = sel.fileSize == t.size && sel.fileModified == t.modified ||
                (sel.hash != null && sel.hash == runCatching { FileChannelInput.open(t.file).use { FileIdentity.quickHash(it) } }.getOrNull())
            if (same || deepVerify(t, sel)) return Resolved(t.id, sel.startFrame, sel.endFrame, sel.sampleRate, sel.crossfadeMs, sel.correlation, sel.type, sel.rank, true)
            db.update("UPDATE loop_selections SET valid = 0 WHERE trackId = ?", t.id)
            setStatus(t.id, "NEEDS_REANALYSIS", "The file changed and the saved loop no longer matches the audio.")
        }
        if (!useAutomatic) return null
        val a = analysis(t.id) ?: return null
        if (a.status != "COMPLETED" || (a.algorithmVersion ?: 0) < LOOP_ALGORITHM_VERSION) return null
        if (a.fileSize != t.size || a.fileModified != t.modified) { setStatus(t.id, "NEEDS_REANALYSIS", "The file changed since it was analysed."); return null }
        val best = candidates(t.id).firstOrNull { it.coverage >= com.seemless.loopengine.MIN_LOOP_COVERAGE - 1e-9 } ?: return null
        return Resolved(t.id, best.startFrame, best.endFrame, best.sampleRate, best.crossfadeMs, best.correlation, LoopSelectionType.AUTO_DEFAULT, best.rank, false)
    }

    private fun deepVerify(t: DTrack, s: Selection): Boolean = runCatching {
        val sa = s.sigA ?: return false; val sb = s.sigB ?: return false
        Decoders.open(t.file).use { src ->
            val k = src.sampleRate.toDouble() / s.sampleRate
            val a = SeamSignature.compute(src, (s.startFrame * k).toLong()); val b = SeamSignature.compute(src, (s.endFrame * k).toLong())
            LoopValidity.stillValid(s.durationMs, if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else t.durationMs, SeamSignature.similarity(sa, a), SeamSignature.similarity(sb, b))
        }
    }.getOrDefault(false)

    /** Loopable = a valid saved loop, or a current automatic one when automatic loops are used, for the unchanged file. */
    fun loopableIds(): Set<Long> = db.query(
        "SELECT t.id FROM tracks t LEFT JOIN loop_selections s ON s.trackId = t.id AND s.valid = 1 AND s.fileSize = t.size AND s.fileModified = t.modified " +
            "AND (s.coverage >= 0.6999 OR (s.coverage IS NULL AND (s.endFrame - s.startFrame) * 1000.0 / s.sampleRate >= 0.6999 * t.durationMs)) " +
            "LEFT JOIN loop_analysis a ON a.trackId = t.id AND ? = 1 AND a.status = 'COMPLETED' AND a.algorithmVersion >= ? AND a.fileSize = t.size AND a.fileModified = t.modified " +
            "WHERE t.available = 1 AND t.playable = 1 AND t.unloopable = 0 AND (s.trackId IS NOT NULL OR a.trackId IS NOT NULL)", if (useAutomatic) 1 else 0, LOOP_ALGORITHM_VERSION) { it.getLong(1) }.toSet()

    // ------------------------------------------------------------------ choices

    private fun save(t: DTrack, type: LoopSelectionType, rank: Int?, start: Long, end: Long, rate: Int, xfMs: Int, rho: Double, algo: Int?): Resolved {
        val (sa, sb, dur) = runCatching {
            Decoders.open(t.file).use { src ->
                val k = src.sampleRate.toDouble() / rate
                Triple(SeamSignature.encode(SeamSignature.compute(src, (start * k).toLong())), SeamSignature.encode(SeamSignature.compute(src, (end * k).toLong())),
                    if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else t.durationMs)
            }
        }.getOrElse { Triple(null, null, t.durationMs) }
        db.update("INSERT OR REPLACE INTO loop_selections(trackId, type, rank, sampleRate, startFrame, endFrame, crossfadeMs, correlation, algorithmVersion, fileSize, fileModified, hash, signatureA, signatureB, durationMs, createdAt, valid, coverage) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?)",
            t.id, type.name, rank, rate, start, end, xfMs, rho, algo, t.size, t.modified, t.hash, sa, sb, dur, System.currentTimeMillis(), coverage(t, start, end, rate))
        onChanged(t.id)
        return Resolved(t.id, start, end, rate, xfMs, rho, type, rank, true)
    }

    fun selectCandidate(t: DTrack, rank: Int): Resolved? = candidates(t.id).firstOrNull { it.rank == rank }?.let {
        save(t, LoopSelectionType.AUTO_SELECTED, rank, it.startFrame, it.endFrame, it.sampleRate, it.crossfadeMs, it.correlation, analysis(t.id)?.algorithmVersion)
    }

    /** Saves a manual loop; the seam is measured so the crossfade adapts to this choice. */
    fun saveManual(t: DTrack, start: Long, end: Long, rate: Int): Resolved {
        require(start >= 0 && end > start) { "B must be after A" }
        val cov = coverage(t, start, end, rate)
        require(cov >= com.seemless.loopengine.MIN_LOOP_COVERAGE - 1e-9) { "This loop covers ${(cov * 100).toInt()} % of the song. Smart Loop needs at least 70 %." }
        val rho = runCatching {
            Decoders.open(t.file).use { src ->
                val k = src.sampleRate.toDouble() / rate
                val win = (src.sampleRate * 0.04).toInt()
                Crossfade.correlation(src.readRegion(((start * k).toLong() - win / 2).coerceAtLeast(0), win).toMono(src.channels),
                    src.readRegion(((end * k).toLong() - win / 2).coerceAtLeast(0), win).toMono(src.channels))
            }
        }.getOrDefault(0.0).let { if (it.isNaN()) 0.0 else it }
        val xf = Crossfade.recommendedMs(rho, (end - start) * 1000 / rate)
        return save(t, LoopSelectionType.MANUAL, null, start, end, rate, xf, rho, null)
    }

    fun saveImported(t: DTrack, type: LoopSelectionType, start: Long, end: Long, rate: Int, xfMs: Int, rho: Double, algo: Int?): Resolved {
        require(start >= 0 && end > start) { "The saved loop points are not valid" }
        return save(t, if (type == LoopSelectionType.AUTO_DEFAULT) LoopSelectionType.AUTO_SELECTED else type, null, start, end, rate, xfMs, rho, algo)
    }

    fun clearSelection(t: DTrack) { db.update("DELETE FROM loop_selections WHERE trackId = ?", t.id); onChanged(t.id) }

    fun shutdown() = worker.shutdownNow()
}
