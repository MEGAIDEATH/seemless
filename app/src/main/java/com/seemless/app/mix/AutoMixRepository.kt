package com.seemless.app.mix

import android.content.Context
import androidx.core.net.toUri
import com.seemless.app.data.db.MixAnalysisEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.AppSettings
import com.seemless.app.data.prefs.MixMode
import com.seemless.app.playback.engine.PcmSources
import com.seemless.loopengine.MIX_ANALYSIS_VERSION
import com.seemless.loopengine.MixAnalysis
import com.seemless.loopengine.MixAnalyzer
import com.seemless.loopengine.MixPlan
import com.seemless.loopengine.MixPlanner
import com.seemless.loopengine.MixPreferences
import com.seemless.loopengine.MixStyle

/**
 * AutoMix analysis (tempo, beat grid, downbeats, key, sections) is measured once per file and kept;
 * a changed file is measured again. Plans are cheap and made fresh for every pair of songs.
 */
class AutoMixRepository(private val context: Context, private val db: SeemlessDatabase) {

    /** Cached analysis for [t], or a new one (reads the whole file: call off the main thread). */
    suspend fun analysisFor(t: TrackEntity): MixAnalysis? {
        db.mixes().forTrack(t.id)?.let { e ->
            if (e.algorithmVersion == MIX_ANALYSIS_VERSION && e.fileSize == t.sizeBytes && e.fileModified == t.dateModified) MixAnalysis.decode(e.json)?.let { return it }
        }
        val app = context.applicationContext
        val uri = t.uri.toUri()
        val a = runCatching { MixAnalyzer.analyze(PcmSources.factory(app, uri)) }.getOrNull() ?: return null
        db.mixes().upsert(MixAnalysisEntity(t.id, MIX_ANALYSIS_VERSION, t.sizeBytes, t.dateModified, a.encode(), System.currentTimeMillis()))
        return a
    }

    /** Whether [b] is the track that follows [a] on the same album (then the album plays as intended, gaplessly). */
    fun sameAlbumInOrder(a: TrackEntity, b: TrackEntity): Boolean {
        val albumA = a.album?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
        if (albumA != b.album?.trim()?.lowercase()) return false
        val artistA = (a.albumArtist ?: a.artist)?.trim()?.lowercase()
        val artistB = (b.albumArtist ?: b.artist)?.trim()?.lowercase()
        if (artistA != artistB) return false
        val na = a.trackNumber ?: return false
        val nb = b.trackNumber ?: return false
        val da = a.discNumber ?: 1; val db = b.discNumber ?: 1
        return (da == db && nb == na + 1) || (db == da + 1 && nb == 1)
    }

    fun preferences(s: AppSettings) = MixPreferences(
        enabled = s.autoMixEnabled,
        style = when (s.autoMixMode) { MixMode.BEAT_MATCHED -> MixStyle.BEAT_MATCHED; MixMode.CROSSFADE -> MixStyle.CROSSFADE; MixMode.NONE -> MixStyle.NONE },
        crossfadeSec = s.autoMixCrossfadeSec.toDouble(),
    )

    suspend fun plan(a: TrackEntity, b: TrackEntity, s: AppSettings): MixPlan? {
        val ma = analysisFor(a) ?: return null
        val mb = analysisFor(b) ?: return null
        return MixPlanner.plan(ma, mb, sameAlbumInOrder(a, b), preferences(s))
    }
}
