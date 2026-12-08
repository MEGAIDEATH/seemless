package com.seemless.app.portable

import android.content.Context
import android.net.Uri
import androidx.core.net.toUri
import com.seemless.app.BuildConfig
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.loop.LoopRepository
import com.seemless.app.playback.engine.ContentInput
import com.seemless.app.playback.engine.PcmSources
import com.seemless.core.identity.FileIdentity
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.identity.LoopValidity
import com.seemless.core.portable.ImportAction
import com.seemless.core.portable.ImportItem
import com.seemless.core.portable.ImportPlan
import com.seemless.core.portable.ImportPlanner
import com.seemless.core.portable.LocalTrackInfo
import com.seemless.core.portable.TransitionArchive
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.TRANSITION_ALGORITHM_VERSION
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.time.Instant

/** What an export covers. */
sealed interface ExportScope {
    data object All : ExportScope
    data class Tracks(val ids: List<Long>, val label: String) : ExportScope
    data class Album(val albumKey: String, val title: String) : ExportScope
    data class Playlist(val id: Long, val name: String) : ExportScope
}

data class ImportResult(val applied: Int, val unloopableChanged: Int, val failedAudioCheck: Int, val skipped: Int)

/**
 * Export and import of transitions (and unloopable flags) in the portable Seemless format shared
 * with the Windows and Linux versions. Files are identified by content, never by location.
 */
class TransitionPortability(private val context: Context, private val db: SeemlessDatabase, private val loops: LoopRepository) {

    suspend fun export(scope: ExportScope, out: Uri): Int = withContext(Dispatchers.IO) {
        val tracks = when (scope) {
            ExportScope.All -> db.tracks().allAvailable()
            is ExportScope.Tracks -> db.tracks().byIds(scope.ids)
            is ExportScope.Album -> db.tracks().allAvailable().filter { it.albumKey == scope.albumKey }
            is ExportScope.Playlist -> db.playlists().entries(scope.id).map { it.trackId }.distinct().let { ids -> db.tracks().byIds(ids) }
        }
        val entries = tracks.mapNotNull { entryFor(it, includeEmpty = scope !is ExportScope.All) }
        val archive = TransitionArchive.Archive(
            TransitionArchive.SCHEMA_VERSION, Instant.now(), BuildConfig.VERSION_NAME, "android",
            when (scope) {
                ExportScope.All -> TransitionArchive.Scope("all", null)
                is ExportScope.Tracks -> TransitionArchive.Scope("tracks", scope.label)
                is ExportScope.Album -> TransitionArchive.Scope("album", scope.title)
                is ExportScope.Playlist -> TransitionArchive.Scope("playlist", scope.name)
            },
            entries,
        )
        context.contentResolver.openOutputStream(out, "wt")!!.use { TransitionArchive.writeZip(archive, it) }
        entries.size
    }

    /** One track's export entry: its saved transition (or seamless automatic one) and unloopable flag. */
    private suspend fun entryFor(t: TrackEntity, includeEmpty: Boolean): TransitionArchive.Entry? {
        val resolved = runCatching { loops.resolveForPlayback(t) }.getOrNull()
        if (resolved == null && !t.unloopable && !includeEmpty) return null
        val analysis = db.loops().analysis(t.id)
        val sel = db.loops().selection(t.id)
        val hash = t.quickHash ?: runCatching { ContentInput.open(context, t.uri.toUri()).use { FileIdentity.quickHash(it) } }.getOrNull()
        val rate = analysis?.sampleRate ?: t.sampleRate ?: 44100
        val transition = resolved?.let { r ->
            val tr = r.transition
            if (tr == null) TransitionArchive.Transition(LoopSelectionType.PLAIN_REPEAT, 1000, 0, 0, 0, com.seemless.loopengine.FadeShape.EQUAL_POWER, 0.0, null, null, null, null, TRANSITION_ALGORITHM_VERSION, null, null)
            else {
                val cand = r.candidateRank?.let { rk -> db.loops().candidates(t.id).firstOrNull { it.rank == rk } }
                val sigs = if (sel != null && sel.signatureOut != null && r.saved) SeamSignature.decode(sel.signatureOut) to sel.signatureIn?.let { SeamSignature.decode(it) }
                else runCatching { PcmSources.open(context, t.uri.toUri()).use { src ->
                    val s = src.sampleRate.toDouble() / r.sampleRate
                    SeamSignature.compute(src, (tr.outStartFrame * s).toLong()) to SeamSignature.compute(src, (tr.inStartFrame * s).toLong())
                } }.getOrNull() ?: (null to null)
                TransitionArchive.Transition(r.type, r.sampleRate, tr.outStartFrame, tr.inStartFrame, tr.crossfadeFrames.toLong(), tr.shape, tr.correlation,
                    cand?.quality, cand?.confidence, analysis?.outcome, cand?.explanation, cand?.algorithmVersion ?: analysis?.algorithmVersion ?: TRANSITION_ALGORITHM_VERSION,
                    sigs.first, sigs.second)
            }
        }
        val loud = db.loudness().forTrack(t.id)
        return TransitionArchive.Entry(
            TransitionArchive.Identity(hash, t.sizeBytes, t.displayName.substringAfterLast('.', "").lowercase().ifEmpty { null }, t.codec,
                rate, analysis?.channels ?: t.channels ?: 2, t.bitDepth, analysis?.totalFrames, t.durationMs),
            TransitionArchive.Metadata(t.title, t.artist, t.album, t.albumArtist, t.trackNumber, t.discNumber, t.year, t.displayName),
            t.unloopable, transition,
            loud?.let { TransitionArchive.Normalization(it.integratedLufs, it.truePeakDb, it.version) },
        )
    }

    fun read(uri: Uri): TransitionArchive.Archive =
        context.contentResolver.openInputStream(uri)!!.use { TransitionArchive.readZip(it) }

    /** What the import would do, shown to the user before anything changes. */
    suspend fun plan(archive: TransitionArchive.Archive, replaceManual: Boolean): ImportPlan = withContext(Dispatchers.IO) {
        val tracks = db.tracks().allAvailable()
        val locals = tracks.map { t ->
            val sel = db.loops().selection(t.id)?.takeIf { it.valid }
            val a = db.loops().analysis(t.id)
            val type = sel?.let { runCatching { LoopSelectionType.valueOf(it.selectionType) }.getOrNull() }
            LocalTrackInfo(t.id, t.quickHash, t.sizeBytes, a?.sampleRate ?: t.sampleRate ?: 0, a?.totalFrames, t.durationMs, t.title, t.artist, t.album,
                t.unloopable, type, sel?.takeIf { type != LoopSelectionType.PLAIN_REPEAT }?.let { com.seemless.loopengine.SongTransition(it.outStartFrame, it.inStartFrame, it.crossfadeFrames, com.seemless.loopengine.FadeShape.valueOf(it.shape), it.correlation) },
                sel?.sampleRate)
        }
        // files without a stored hash get one now so exact matching works
        val withHashes = locals.map { l ->
            if (l.contentHash != null) l else {
                val t = tracks.first { it.id == l.id }
                val h = runCatching { ContentInput.open(context, t.uri.toUri()).use { FileIdentity.quickHash(it) } }.getOrNull()
                if (h != null) db.tracks().update(t.copy(quickHash = h))
                l.copy(contentHash = h)
            }
        }
        ImportPlanner.plan(archive, withHashes, replaceManual)
    }

    /** Applies the APPLY items of [plan]. Metadata matches are checked against the audio first. */
    suspend fun apply(plan: ImportPlan): ImportResult = withContext(Dispatchers.IO) {
        var applied = 0; var flags = 0; var failed = 0; var skipped = 0
        for (item in plan.items) {
            if (item.action != ImportAction.APPLY) { skipped++; continue }
            val track = db.tracks().byId(item.local!!.id) ?: continue
            if (item.entry.unloopable != track.unloopable) { db.tracks().setUnloopable(track.id, item.entry.unloopable); flags++ }
            val t = item.entry.transition ?: continue
            if (item.needsAudioCheck && !audioMatches(track, item)) { failed++; continue }
            when {
                t.selection == LoopSelectionType.PLAIN_REPEAT -> loops.choosePlainRepeat(track)
                item.transition != null -> loops.saveImported(track, t.selection, item.transition!!, item.local!!.sampleRate.takeIf { it > 0 } ?: t.sampleRate, t.algorithmVersion)
            }
            applied++
        }
        ImportResult(applied, flags, failed, skipped)
    }

    private fun audioMatches(track: TrackEntity, item: ImportItem): Boolean = runCatching {
        val t = item.entry.transition ?: return true
        val so = t.signatureOut ?: return false
        val si = t.signatureIn ?: return false
        PcmSources.open(context, track.uri.toUri()).use { src ->
            val s = src.sampleRate.toDouble() / t.sampleRate
            val o = SeamSignature.compute(src, (t.outStartFrame * s).toLong())
            val i = SeamSignature.compute(src, (t.inStartFrame * s).toLong())
            val dur = if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else track.durationMs
            LoopValidity.stillValid(item.entry.identity.durationMs, dur, SeamSignature.similarity(so, o), SeamSignature.similarity(si, i))
        }
    }.getOrDefault(false)
}
