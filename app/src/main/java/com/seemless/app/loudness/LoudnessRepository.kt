package com.seemless.app.loudness

import android.content.Context
import android.util.Log
import androidx.core.net.toUri
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.db.TrackLoudnessEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.PcmSources
import com.seemless.loopengine.CancellationSignal
import com.seemless.loopengine.LoudnessMeter
import com.seemless.loopengine.LoudnessNormalization
import com.seemless.loopengine.LoudnessResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

/**
 * Per-track loudness normalisation. Measurements (BS.1770 integrated loudness and true peak) are
 * stored with the file's size and modification time, cached in memory so the player can apply a
 * track's gain the moment it loads, and never repeated for an unchanged file. Audio files are
 * never modified: the gain is applied during playback.
 */
class LoudnessRepository(private val context: Context, private val db: SeemlessDatabase, settings: SettingsRepository, scope: CoroutineScope) {
    private val gains = ConcurrentHashMap<Long, Float>()
    private val measured = ConcurrentHashMap<Long, LoudnessResult>()
    private val manual = ConcurrentHashMap<Long, Double>()
    @Volatile private var targetLufs = LoudnessNormalization.TARGET_LUFS
    @Volatile private var mode = com.seemless.loopengine.GainMode.TRACK
    @Volatile private var useReplayGain = true
    private val info = ConcurrentHashMap<Long, com.seemless.app.data.db.GainInfoRow>()
    /** Album loudness by album key, from the measured songs (rebuilt in [recomputeAll]). */
    @Volatile private var albums: Map<String, LoudnessResult> = emptyMap()
    private val inFlight = ConcurrentHashMap.newKeySet<Long>()
    @Volatile var enabled: Boolean = true
        private set
    private val _enabledFlow = MutableStateFlow(true)
    val enabledFlow: StateFlow<Boolean> = _enabledFlow
    /** Called (any thread) when a track's gain becomes known or the setting changes (trackId null). */
    @Volatile var onGainChanged: ((Long?) -> Unit)? = null

    init {
        scope.launch {
            settings.settings.collect { s ->
                var changed = false
                if (s.normalizationEnabled != enabled) { enabled = s.normalizationEnabled; _enabledFlow.value = enabled; changed = true }
                if (s.normalizationTargetLufs != targetLufs || s.normalizationMode != mode || s.useReplayGain != useReplayGain) {
                    targetLufs = s.normalizationTargetLufs; mode = s.normalizationMode; useReplayGain = s.useReplayGain
                    recomputeAll(); changed = true
                }
                if (changed) onGainChanged?.invoke(null)
            }
        }
        scope.launch(Dispatchers.IO) {
            runCatching { db.loudness().allManual() }.getOrDefault(emptyList()).forEach { manual[it.trackId] = it.manualDb }
            runCatching { db.loudness().valid(LoudnessNormalization.VERSION) }.getOrDefault(emptyList()).forEach { measured[it.trackId] = resultOf(it) }
            refreshInfo()
            recomputeAll()
            onGainChanged?.invoke(null)
        }
    }

    private fun resultOf(e: TrackLoudnessEntity) = LoudnessResult(e.integratedLufs, e.truePeakDb, e.samplePeakDb, 0, 0, 0.0)

    /** Album grouping, lengths and ReplayGain tags of the library (read again after a scan). */
    suspend fun refreshInfo() = withContext(Dispatchers.IO) {
        val rows = runCatching { db.tracks().gainInfo() }.getOrDefault(emptyList())
        info.clear(); rows.forEach { info[it.id] = it }
        recomputeAll()
    }

    /**
     * The loudness a track is levelled by: in album mode its album's (ReplayGain album tag, else the
     * album's measured tracks combined), in track mode its own (ReplayGain track tag, else measured).
     */
    private fun basis(id: Long): LoudnessResult? {
        val i = info[id]
        val key = i?.albumKey
        if (mode == com.seemless.loopengine.GainMode.ALBUM && i != null && key != null) {
            if (useReplayGain) i.rgAlbumGain?.let { return LoudnessNormalization.fromReplayGain(it, i.rgAlbumPeak) }
            albums[key]?.let { return it }
        }
        if (useReplayGain && i != null) i.rgTrackGain?.let { return LoudnessNormalization.fromReplayGain(it, i.rgTrackPeak) }
        return measured[id]
    }

    private fun recompute(id: Long) {
        val r = basis(id); val m = manual[id]
        if (r == null && m == null) { gains.remove(id); return }
        gains[id] = LoudnessNormalization.linear(LoudnessNormalization.decide(r, targetLufs, m ?: 0.0).appliedDb)
    }

    private fun recomputeAll() {
        if (mode == com.seemless.loopengine.GainMode.ALBUM) {
            albums = info.values.filter { it.albumKey != null }.groupBy { it.albumKey!! }.mapNotNull { (k, members) ->
                LoudnessNormalization.album(members.mapNotNull { m -> measured[m.id]?.let { it to m.durationMs / 1000.0 } })?.let { k to it }
            }.toMap()
        }
        val ids = HashSet<Long>(measured.keys); ids += manual.keys
        info.values.forEach { if (it.rgTrackGain != null || it.rgAlbumGain != null) ids += it.id }
        ids.forEach(::recompute)
    }

    /** How [trackId]'s gain is made up (automatic, the user's correction, applied). */
    fun decision(trackId: Long) = LoudnessNormalization.decide(basis(trackId), targetLufs, manual[trackId] ?: 0.0)
    fun manualDb(trackId: Long): Double? = manual[trackId]

    /** The user's own correction for one track (dB); kept until [resetManual]. */
    suspend fun setManual(trackId: Long, db: Double) = withContext(Dispatchers.IO) {
        val v = db.coerceIn(-LoudnessNormalization.MANUAL_RANGE_DB, LoudnessNormalization.MANUAL_RANGE_DB)
        this@LoudnessRepository.db.loudness().setManual(com.seemless.app.data.db.TrackGainEntity(trackId, v, System.currentTimeMillis()))
        manual[trackId] = v; recompute(trackId); onGainChanged?.invoke(trackId)
    }

    /** Back to the automatically calculated gain. */
    suspend fun resetManual(trackId: Long) = withContext(Dispatchers.IO) {
        db.loudness().clearManual(trackId)
        manual.remove(trackId); recompute(trackId); onGainChanged?.invoke(trackId)
    }

    /** Linear gain to apply to [trackId] now (1 when normalisation is off or not yet measured). */
    fun gainFor(trackId: Long): Float = if (!enabled) 1f else gains[trackId] ?: 1f

    fun isMeasured(trackId: Long) = measured.containsKey(trackId)

    /** Stores a measurement made elsewhere (the loop analysis measures loudness in the same pass). */
    suspend fun store(track: TrackEntity, r: LoudnessResult) = withContext(Dispatchers.IO) {
        val e = TrackLoudnessEntity(track.id, r.integratedLufs, r.truePeakDb, r.samplePeakDb, LoudnessNormalization.VERSION, track.sizeBytes, track.dateModified, System.currentTimeMillis())
        db.loudness().upsert(e)
        measured[track.id] = resultOf(e)
        // in album mode the other songs of the album change too
        if (mode == com.seemless.loopengine.GainMode.ALBUM) { recomputeAll(); onGainChanged?.invoke(null) }
        else { recompute(track.id); onGainChanged?.invoke(track.id) }
    }

    /** Measures [track] if it has no current measurement (decodes the whole file once). */
    suspend fun measureIfNeeded(track: TrackEntity, cancel: CancellationSignal = CancellationSignal.NONE): Float? {
        if (measured.containsKey(track.id) || !track.playable || !inFlight.add(track.id)) return null
        try {
            val existing = db.loudness().forTrack(track.id)
            if (existing != null && existing.fileSize == track.sizeBytes && existing.fileModified == track.dateModified && existing.version == LoudnessNormalization.VERSION) {
                measured[track.id] = resultOf(existing); recompute(track.id); onGainChanged?.invoke(track.id); return gains[track.id]
            }
            val t0 = System.currentTimeMillis()
            val r = PcmSources.open(context, track.uri.toUri()).use { LoudnessMeter.measure(it, cancel) }
            Log.i("SeemlessPerf", "loudness ${track.title}: %.1f LUFS, %.1f dBTP in ${System.currentTimeMillis() - t0} ms".format(r.integratedLufs, r.truePeakDb))
            store(track, r)
            return gains[track.id]
        } catch (e: Exception) {
            Log.w("Loudness", "Measurement failed for ${track.uri}", e)
            return null
        } finally { inFlight.remove(track.id) }
    }

    suspend fun measuredCount(): Int = measured.size
}
