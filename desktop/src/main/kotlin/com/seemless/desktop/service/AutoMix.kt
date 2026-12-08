package com.seemless.desktop.service

import com.seemless.desktop.audio.Decoders
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import com.seemless.loopengine.MIX_ANALYSIS_VERSION
import com.seemless.loopengine.MixAnalysis
import com.seemless.loopengine.MixAnalyzer
import com.seemless.loopengine.MixPlan
import com.seemless.loopengine.MixPlanner
import com.seemless.loopengine.MixPreferences
import com.seemless.loopengine.MixStyle
import java.util.concurrent.Executors

/**
 * AutoMix settings and analysis for the desktop app. Analysis (tempo, beat grid, downbeats, key,
 * sections) is measured once per file and kept; a changed file is measured again.
 */
class AutoMix(private val db: Database) {
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "SeemlessAutoMix").apply { isDaemon = true; priority = Thread.MIN_PRIORITY } }

    var enabled: Boolean = db.flag("automix", false)
        private set
    var style: MixStyle = db.setting("automix_style")?.let { v -> MixStyle.entries.firstOrNull { it.name == v } } ?: MixStyle.BEAT_MATCHED
        private set
    var crossfadeSec: Int = db.setting("automix_crossfade")?.toIntOrNull()?.coerceIn(1, 12) ?: 6
        private set
    /** Called after a settings change. */
    var onChanged: () -> Unit = {}

    fun setEnabled(on: Boolean) { enabled = on; db.setSetting("automix", on.toString()); onChanged() }
    fun setStyle(s: MixStyle) { style = s; db.setSetting("automix_style", s.name); onChanged() }
    fun setCrossfadeSec(v: Int) { crossfadeSec = v.coerceIn(1, 12); db.setSetting("automix_crossfade", crossfadeSec.toString()); onChanged() }

    val preferences: MixPreferences get() = MixPreferences(enabled = enabled, style = style, crossfadeSec = crossfadeSec.toDouble())

    fun analysisFor(t: DTrack): MixAnalysis? {
        db.one("SELECT algorithmVersion, fileSize, fileModified, json FROM mix_analysis WHERE trackId = ?", t.id) {
            if (it.getInt(1) == MIX_ANALYSIS_VERSION && it.getLong(2) == t.size && it.getLong(3) == t.modified) it.getString(4) else null
        }?.let { json -> MixAnalysis.decode(json)?.let { return it } }
        val a = runCatching { MixAnalyzer.analyze(Decoders.factory(t.file)) }.getOrNull() ?: return null
        db.update(
            "INSERT OR REPLACE INTO mix_analysis (trackId, algorithmVersion, fileSize, fileModified, json, analyzedAt) VALUES (?, ?, ?, ?, ?, ?)",
            t.id, MIX_ANALYSIS_VERSION, t.size, t.modified, a.encode(), System.currentTimeMillis(),
        )
        return a
    }

    /** Whether [b] is the track that follows [a] on the same album (the album then plays as intended, gaplessly). */
    fun sameAlbumInOrder(a: DTrack, b: DTrack): Boolean {
        val albumA = a.album?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
        if (albumA != b.album?.trim()?.lowercase()) return false
        if ((a.albumArtist ?: a.artist)?.trim()?.lowercase() != (b.albumArtist ?: b.artist)?.trim()?.lowercase()) return false
        val na = a.trackNumber ?: return false
        val nb = b.trackNumber ?: return false
        val da = a.discNumber ?: 1; val dbn = b.discNumber ?: 1
        return (da == dbn && nb == na + 1) || (dbn == da + 1 && nb == 1)
    }

    /** Plans the transition from [a] into [b] in the background; [done] gets the plan and B's beat length. */
    fun planAsync(a: DTrack, b: DTrack, done: (MixPlan, Double) -> Unit) {
        val prefs = preferences
        worker.execute {
            val ma = analysisFor(a) ?: return@execute
            val mb = analysisFor(b) ?: return@execute
            done(MixPlanner.plan(ma, mb, sameAlbumInOrder(a, b), prefs), mb.beatSec)
        }
    }

    fun shutdown() { worker.shutdownNow() }
}
