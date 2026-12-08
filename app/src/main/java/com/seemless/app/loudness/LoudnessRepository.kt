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
                if (s.normalizationEnabled != enabled) { enabled = s.normalizationEnabled; _enabledFlow.value = enabled; onGainChanged?.invoke(null) }
            }
        }
        scope.launch(Dispatchers.IO) {
            runCatching { db.loudness().valid(LoudnessNormalization.VERSION) }.getOrDefault(emptyList()).forEach { gains[it.trackId] = gainOf(it) }
        }
    }

    private fun gainOf(e: TrackLoudnessEntity) = LoudnessNormalization.linear(
        LoudnessNormalization.gainDb(LoudnessResult(e.integratedLufs, e.truePeakDb, e.samplePeakDb, 0, 0, 0.0)),
    )

    /** Linear gain to apply to [trackId] now (1 when normalisation is off or not yet measured). */
    fun gainFor(trackId: Long): Float = if (!enabled) 1f else gains[trackId] ?: 1f

    fun isMeasured(trackId: Long) = gains.containsKey(trackId)

    /** Stores a measurement made elsewhere (the transition analysis measures loudness in the same pass). */
    suspend fun store(track: TrackEntity, r: LoudnessResult) = withContext(Dispatchers.IO) {
        val e = TrackLoudnessEntity(track.id, r.integratedLufs, r.truePeakDb, r.samplePeakDb, LoudnessNormalization.VERSION, track.sizeBytes, track.dateModified, System.currentTimeMillis())
        db.loudness().upsert(e)
        gains[track.id] = gainOf(e)
        onGainChanged?.invoke(track.id)
    }

    /** Measures [track] if it has no current measurement (decodes the whole file once). */
    suspend fun measureIfNeeded(track: TrackEntity, cancel: CancellationSignal = CancellationSignal.NONE): Float? {
        if (gains.containsKey(track.id) || !track.playable || !inFlight.add(track.id)) return null
        try {
            val existing = db.loudness().forTrack(track.id)
            if (existing != null && existing.fileSize == track.sizeBytes && existing.fileModified == track.dateModified && existing.version == LoudnessNormalization.VERSION) {
                gains[track.id] = gainOf(existing); onGainChanged?.invoke(track.id); return gains[track.id]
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

    suspend fun measuredCount(): Int = gains.size
}
