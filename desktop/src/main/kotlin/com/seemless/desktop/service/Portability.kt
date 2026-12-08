package com.seemless.desktop.service

import com.seemless.core.identity.FileIdentity
import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.identity.LoopValidity
import com.seemless.core.portable.ImportAction
import com.seemless.core.portable.ImportPlan
import com.seemless.core.portable.ImportPlanner
import com.seemless.core.portable.LocalTrackInfo
import com.seemless.core.portable.TransitionArchive
import com.seemless.desktop.audio.Decoders
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import com.seemless.loopengine.FadeShape
import com.seemless.loopengine.FileChannelInput
import com.seemless.loopengine.SeamSignature
import com.seemless.loopengine.TRANSITION_ALGORITHM_VERSION
import java.io.File
import java.time.Instant

/** Export/import of transitions in the portable format shared with Android (path-independent). */
class Portability(private val db: Database, private val tr: Transitions) {
    fun export(tracks: List<DTrack>, scope: TransitionArchive.Scope, out: File): Int {
        val entries = tracks.mapNotNull { t ->
            val r = tr.resolve(t)
            if (r == null && !t.unloopable && scope.kind == "all") return@mapNotNull null
            val a = tr.analysis(t.id)
            val hash = t.hash ?: runCatching { FileChannelInput.open(t.file).use { FileIdentity.quickHash(it) } }.getOrNull()?.also { db.setHash(t.id, it) }
            val sel = tr.selection(t.id)
            val transition = r?.let {
                val x = it.transition
                if (x == null) TransitionArchive.Transition(LoopSelectionType.PLAIN_REPEAT, 1000, 0, 0, 0, FadeShape.EQUAL_POWER, 0.0, null, null, null, null, TRANSITION_ALGORITHM_VERSION, null, null)
                else {
                    val cand = it.rank?.let { rk -> tr.candidates(t.id).firstOrNull { c -> c.rank == rk } }
                    val sigs = if (it.saved && sel?.sigOut != null) sel.sigOut to sel.sigIn else runCatching {
                        Decoders.open(t.file).use { s -> val k = s.sampleRate.toDouble() / it.sampleRate
                            SeamSignature.compute(s, (x.outStartFrame * k).toLong()) to SeamSignature.compute(s, (x.inStartFrame * k).toLong()) }
                    }.getOrDefault(null to null)
                    TransitionArchive.Transition(it.type, it.sampleRate, x.outStartFrame, x.inStartFrame, x.crossfadeFrames.toLong(), x.shape, x.correlation,
                        cand?.quality, cand?.confidence, a?.outcome, cand?.explanation, a?.algorithmVersion ?: TRANSITION_ALGORITHM_VERSION, sigs.first, sigs.second)
                }
            }
            val loud = tr.loudness(t.id)
            TransitionArchive.Entry(
                TransitionArchive.Identity(hash, t.size, t.file.extension.lowercase(), t.codec, a?.sampleRate ?: t.sampleRate ?: 44100, t.channels ?: 2, t.bitDepth, a?.totalFrames, t.durationMs),
                TransitionArchive.Metadata(t.title, t.artist, t.album, t.albumArtist, t.trackNumber, t.discNumber, t.year, t.file.name),
                t.unloopable, transition, loud?.let { TransitionArchive.Normalization(it.integratedLufs, it.truePeakDb, 1) },
            )
        }
        out.outputStream().use { TransitionArchive.writeZip(TransitionArchive.Archive(TransitionArchive.SCHEMA_VERSION, Instant.now(), "1.1.0", History.platformName(), scope, entries), it) }
        return entries.size
    }

    fun read(f: File) = f.inputStream().use { TransitionArchive.readZip(it) }

    fun plan(a: TransitionArchive.Archive, replaceManual: Boolean): ImportPlan {
        val locals = db.tracks().map { t ->
            val sel = tr.selection(t.id)?.takeIf { it.valid }
            val an = tr.analysis(t.id)
            val hash = t.hash ?: runCatching { FileChannelInput.open(t.file).use { FileIdentity.quickHash(it) } }.getOrNull()?.also { db.setHash(t.id, it) }
            LocalTrackInfo(t.id, hash, t.size, an?.sampleRate ?: t.sampleRate ?: 0, an?.totalFrames, t.durationMs, t.title, t.artist, t.album, t.unloopable,
                sel?.type, sel?.takeIf { it.type != LoopSelectionType.PLAIN_REPEAT }?.t, sel?.sampleRate)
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
            val x = i.entry.transition ?: continue
            if (i.needsAudioCheck && !audioMatches(t, x, i.entry.identity.durationMs)) { failed++; continue }
            if (x.selection == LoopSelectionType.PLAIN_REPEAT) tr.choosePlainRepeat(t)
            else i.transition?.let { tr.saveImported(t, x.selection, it, i.local!!.sampleRate.takeIf { r -> r > 0 } ?: x.sampleRate, x.algorithmVersion) }
            applied++
        }
        return Result(applied, flags, failed)
    }

    private fun audioMatches(t: DTrack, x: TransitionArchive.Transition, durationMs: Long): Boolean = runCatching {
        val so = x.signatureOut ?: return false; val si = x.signatureIn ?: return false
        Decoders.open(t.file).use { s ->
            val k = s.sampleRate.toDouble() / x.sampleRate
            LoopValidity.stillValid(durationMs, if (s.totalFrames > 0) s.totalFrames * 1000 / s.sampleRate else t.durationMs,
                SeamSignature.similarity(so, SeamSignature.compute(s, (x.outStartFrame * k).toLong())), SeamSignature.similarity(si, SeamSignature.compute(s, (x.inStartFrame * k).toLong())))
        }
    }.getOrDefault(false)
}
