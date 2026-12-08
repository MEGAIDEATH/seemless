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
import com.seemless.core.portable.LoopArchive
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.LOOP_ALGORITHM_VERSION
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
 * Export and import of loops (and unloopable flags) in the portable Seemless format shared
 * with the Windows and Linux versions. Files are identified by content, never by location.
 */
class LoopPortability(private val context: Context, private val db: SeemlessDatabase, private val loops: LoopRepository) {

    suspend fun export(scope: ExportScope, out: Uri): Int = withContext(Dispatchers.IO) {
        val tracks = when (scope) {
            ExportScope.All -> db.tracks().allAvailable()
            is ExportScope.Tracks -> db.tracks().byIds(scope.ids)
            is ExportScope.Album -> db.tracks().allAvailable().filter { it.albumKey == scope.albumKey }
            is ExportScope.Playlist -> db.playlists().entries(scope.id).map { it.trackId }.distinct().let { ids -> db.tracks().byIds(ids) }
        }
        val entries = tracks.mapNotNull { entryFor(it, includeEmpty = scope !is ExportScope.All) }
        val archive = LoopArchive.Archive(
            LoopArchive.SCHEMA_VERSION, Instant.now(), BuildConfig.VERSION_NAME, "android",
            when (scope) {
                ExportScope.All -> LoopArchive.Scope("all", null)
                is ExportScope.Tracks -> LoopArchive.Scope("tracks", scope.label)
                is ExportScope.Album -> LoopArchive.Scope("album", scope.title)
                is ExportScope.Playlist -> LoopArchive.Scope("playlist", scope.name)
            },
            entries,
        )
        context.contentResolver.openOutputStream(out, "wt")!!.use { LoopArchive.writeZip(archive, it) }
        entries.size
    }

    /** One track's export entry: its saved loop (or best automatic one) and unloopable flag. */
    private suspend fun entryFor(t: TrackEntity, includeEmpty: Boolean): LoopArchive.Entry? {
        val resolved = runCatching { loops.resolveForPlayback(t) }.getOrNull()
        if (resolved == null && !t.unloopable && !includeEmpty) return null
        val analysis = db.loops().analysis(t.id)
        val sel = db.loops().selection(t.id)
        val hash = t.quickHash ?: runCatching { ContentInput.open(context, t.uri.toUri()).use { FileIdentity.quickHash(it) } }.getOrNull()
        val rate = analysis?.sampleRate ?: t.sampleRate ?: 44100
        val loop = resolved?.let { r ->
            val cand = r.candidateRank?.let { rk -> db.loops().candidates(t.id).firstOrNull { it.rank == rk } }
            val sigs = if (sel != null && sel.signatureA != null && r.saved) SeamSignature.decode(sel.signatureA) to sel.signatureB?.let { SeamSignature.decode(it) }
            else runCatching { PcmSources.open(context, t.uri.toUri()).use { src ->
                val s = src.sampleRate.toDouble() / r.sampleRate
                SeamSignature.compute(src, (r.startFrame * s).toLong()) to SeamSignature.compute(src, (r.endFrame * s).toLong())
            } }.getOrNull() ?: (null to null)
            LoopArchive.Loop(r.type, r.sampleRate, r.startFrame, r.endFrame, r.crossfadeMs, r.correlation, cand?.score,
                cand?.algorithmVersion ?: analysis?.algorithmVersion ?: LOOP_ALGORITHM_VERSION, sigs.first, sigs.second)
        }
        val loud = db.loudness().forTrack(t.id)
        return LoopArchive.Entry(
            LoopArchive.Identity(hash, t.sizeBytes, t.displayName.substringAfterLast('.', "").lowercase().ifEmpty { null }, t.codec,
                rate, analysis?.channels ?: t.channels ?: 2, t.bitDepth, analysis?.totalFrames, t.durationMs),
            LoopArchive.Metadata(t.title, t.artist, t.album, t.albumArtist, t.trackNumber, t.discNumber, t.year, t.displayName),
            t.unloopable, loop,
            loud?.let { LoopArchive.Normalization(it.integratedLufs, it.truePeakDb, it.version) },
        )
    }

    fun read(uri: Uri): LoopArchive.Archive =
        context.contentResolver.openInputStream(uri)!!.use { LoopArchive.readZip(it) }

    /** What the import would do, shown to the user before anything changes. */
    suspend fun plan(archive: LoopArchive.Archive, replaceManual: Boolean): ImportPlan = withContext(Dispatchers.IO) {
        val tracks = db.tracks().allAvailable()
        val locals = tracks.map { t ->
            val sel = db.loops().selection(t.id)?.takeIf { it.valid }
            val a = db.loops().analysis(t.id)
            val type = sel?.let { runCatching { LoopSelectionType.valueOf(it.selectionType) }.getOrNull() }
            LocalTrackInfo(t.id, t.quickHash, t.sizeBytes, a?.sampleRate ?: t.sampleRate ?: 0, a?.totalFrames, t.durationMs, t.title, t.artist, t.album,
                t.unloopable, type, sel?.let { LoopArchive.Loop(type ?: LoopSelectionType.MANUAL, it.sampleRate, it.startFrame, it.endFrame, it.crossfadeMs, it.correlation, null, it.algorithmVersion ?: 0, null, null) })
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
            item.entry.loop ?: continue
            val l = item.loop ?: continue
            if (item.needsAudioCheck && !audioMatches(track, item)) { failed++; continue }
            loops.saveImported(track, l.selection, l.startFrame, l.endFrame, l.sampleRate, l.crossfadeMs, l.correlation, l.algorithmVersion)
            applied++
        }
        ImportResult(applied, flags, failed, skipped)
    }

    private fun audioMatches(track: TrackEntity, item: ImportItem): Boolean = runCatching {
        val l = item.entry.loop ?: return true
        val sa = l.signatureA ?: return false
        val sb = l.signatureB ?: return false
        PcmSources.open(context, track.uri.toUri()).use { src ->
            val s = src.sampleRate.toDouble() / l.sampleRate
            val a = SeamSignature.compute(src, (l.startFrame * s).toLong())
            val b = SeamSignature.compute(src, (l.endFrame * s).toLong())
            val dur = if (src.totalFrames > 0) src.totalFrames * 1000 / src.sampleRate else track.durationMs
            LoopValidity.stillValid(item.entry.identity.durationMs, dur, SeamSignature.similarity(sa, a), SeamSignature.similarity(sb, b))
        }
    }.getOrDefault(false)
}
