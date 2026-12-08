package com.seemless.desktop.service

import com.seemless.core.identity.FileIdentity
import com.seemless.core.identity.LoopValidity
import com.seemless.core.portable.ImportAction
import com.seemless.core.portable.ImportPlan
import com.seemless.core.portable.ImportPlanner
import com.seemless.core.portable.LocalTrackInfo
import com.seemless.core.portable.LoopArchive
import com.seemless.desktop.audio.Decoders
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import com.seemless.loopengine.FileChannelInput
import com.seemless.loopengine.LOOP_ALGORITHM_VERSION
import com.seemless.loopengine.SeamSignature
import java.io.File
import java.time.Instant

/** Export/import of loops in the portable format shared with Android (path-independent). */
class Portability(private val db: Database, private val loops: Loops) {
    fun export(tracks: List<DTrack>, scope: LoopArchive.Scope, out: File): Int {
        val entries = tracks.mapNotNull { t ->
            val r = loops.resolve(t)
            if (r == null && !t.unloopable && scope.kind == "all") return@mapNotNull null
            val a = loops.analysis(t.id)
            val hash = t.hash ?: runCatching { FileChannelInput.open(t.file).use { FileIdentity.quickHash(it) } }.getOrNull()?.also { db.setHash(t.id, it) }
            val sel = loops.selection(t.id)
            val loop = r?.let {
                val cand = it.rank?.let { rk -> loops.candidates(t.id).firstOrNull { c -> c.rank == rk } }
                val sigs = if (it.saved && sel?.sigA != null) sel.sigA to sel.sigB else runCatching {
                    Decoders.open(t.file).use { s -> val k = s.sampleRate.toDouble() / it.sampleRate
                        SeamSignature.compute(s, (it.startFrame * k).toLong()) to SeamSignature.compute(s, (it.endFrame * k).toLong()) }
                }.getOrDefault(null to null)
                LoopArchive.Loop(it.type, it.sampleRate, it.startFrame, it.endFrame, it.crossfadeMs, it.correlation, cand?.score,
                    a?.algorithmVersion ?: LOOP_ALGORITHM_VERSION, sigs.first, sigs.second)
            }
            val loud = loops.loudness(t.id)
            LoopArchive.Entry(
                LoopArchive.Identity(hash, t.size, t.file.extension.lowercase(), t.codec, a?.sampleRate ?: t.sampleRate ?: 44100, t.channels ?: 2, t.bitDepth, a?.totalFrames, t.durationMs),
                LoopArchive.Metadata(t.title, t.artist, t.album, t.albumArtist, t.trackNumber, t.discNumber, t.year, t.file.name),
                t.unloopable, loop, loud?.let { LoopArchive.Normalization(it.integratedLufs, it.truePeakDb, 1) },
            )
        }
        out.outputStream().use { LoopArchive.writeZip(LoopArchive.Archive(LoopArchive.SCHEMA_VERSION, Instant.now(), "1.1.0", History.platformName(), scope, entries), it) }
        return entries.size
    }

    fun read(f: File) = f.inputStream().use { LoopArchive.readZip(it) }

    fun plan(a: LoopArchive.Archive, replaceManual: Boolean): ImportPlan {
        val locals = db.tracks().map { t ->
            val sel = loops.selection(t.id)?.takeIf { it.valid }
            val an = loops.analysis(t.id)
            val hash = t.hash ?: runCatching { FileChannelInput.open(t.file).use { FileIdentity.quickHash(it) } }.getOrNull()?.also { db.setHash(t.id, it) }
            LocalTrackInfo(t.id, hash, t.size, an?.sampleRate ?: t.sampleRate ?: 0, an?.totalFrames, t.durationMs, t.title, t.artist, t.album, t.unloopable,
                sel?.type, sel?.let { LoopArchive.Loop(it.type, it.sampleRate, it.startFrame, it.endFrame, it.crossfadeMs, it.correlation, null, it.algorithmVersion ?: 0, null, null) })
        }
        return ImportPlanner.plan(a, locals, replaceManual)
    }

    data class Result(val applied: Int, val flags: Int, val failedAudioCheck: Int)

    fun apply(p: ImportPlan): Result {
        var applied = 0; var flags = 0; var failed = 0
        for (i in p.items) {
            if (i.action != ImportAction.APPLY) continue
            val t = db.track(i.local!!.id) ?: continue
            if (i.entry.unloopable != t.unloopable) { db.setUnloopable(t.id, i.entry.unloopable); flags++ }
            val x = i.entry.loop ?: continue
            val l = i.loop ?: continue
            if (i.needsAudioCheck && !audioMatches(t, x, i.entry.identity.durationMs)) { failed++; continue }
            loops.saveImported(t, l.selection, l.startFrame, l.endFrame, l.sampleRate, l.crossfadeMs, l.correlation, l.algorithmVersion)
            applied++
        }
        return Result(applied, flags, failed)
    }

    private fun audioMatches(t: DTrack, x: LoopArchive.Loop, durationMs: Long): Boolean = runCatching {
        val sa = x.signatureA ?: return false; val sb = x.signatureB ?: return false
        Decoders.open(t.file).use { s ->
            val k = s.sampleRate.toDouble() / x.sampleRate
            LoopValidity.stillValid(durationMs, if (s.totalFrames > 0) s.totalFrames * 1000 / s.sampleRate else t.durationMs,
                SeamSignature.similarity(sa, SeamSignature.compute(s, (x.startFrame * k).toLong())), SeamSignature.similarity(sb, SeamSignature.compute(s, (x.endFrame * k).toLong())))
        }
    }.getOrDefault(false)
}
