package com.seemless.core.portable

import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.text.TextKey
import com.seemless.loopengine.FadeShape
import com.seemless.loopengine.SongTransition
import com.seemless.loopengine.TransitionRules
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlin.math.abs

/**
 * Seemless transition export, format version 1: a ZIP holding `seemless-transitions.json` and a
 * README describing the format. Track identity is independent of the file's location (Android
 * content URIs, Windows paths and Linux paths are never compared): a content hash of the file,
 * its size and audio format, with title/artist/album/duration as a fallback.
 * No audio is ever exported.
 */
object TransitionArchive {
    const val FORMAT = "seemless-transitions"
    const val SCHEMA_VERSION = 1
    const val ENTRY = "seemless-transitions.json"
    const val MIME = "application/zip"

    data class Identity(
        /** [com.seemless.core.identity.FileIdentity.quickHash] of the file. */
        val contentHash: String?,
        val fileSize: Long,
        /** Container (e.g. "m4a", "flac") and the codec actually inside it (e.g. "ALAC"). */
        val container: String?,
        val codec: String?,
        val sampleRate: Int,
        val channels: Int,
        val bitDepth: Int?,
        val totalFrames: Long?,
        val durationMs: Long,
    )

    data class Metadata(
        val title: String, val artist: String?, val album: String?, val albumArtist: String?,
        val trackNumber: Int?, val discNumber: Int?, val year: Int?, val fileName: String?,
    )

    data class Transition(
        val selection: LoopSelectionType,
        val sampleRate: Int,
        val outStartFrame: Long,
        val inStartFrame: Long,
        val crossfadeFrames: Long,
        val shape: FadeShape,
        val correlation: Double,
        val quality: Double?,
        val confidence: Double?,
        val outcome: String?,
        val reason: String?,
        val algorithmVersion: Int,
        /** Loudness envelopes around the two points, used to check the audio is the same. */
        val signatureOut: FloatArray?,
        val signatureIn: FloatArray?,
    ) {
        fun toSongTransition(): SongTransition? = runCatching {
            SongTransition(outStartFrame, inStartFrame, crossfadeFrames.toInt(), shape, correlation)
        }.getOrNull()
    }

    data class Normalization(val integratedLufs: Double, val truePeakDb: Double, val version: Int)

    data class Entry(
        val identity: Identity,
        val metadata: Metadata,
        val unloopable: Boolean,
        /** null: no saved transition (the entry may still carry the unloopable flag). */
        val transition: Transition?,
        val normalization: Normalization?,
    )

    data class Scope(val kind: String, val name: String?)

    data class Archive(
        val schemaVersion: Int,
        val exportedAt: Instant,
        val appVersion: String,
        val platform: String,
        val scope: Scope,
        val entries: List<Entry>,
    )

    // ------------------------------------------------------------------ writing

    fun toJson(a: Archive): String = Json.write(linkedMapOf(
        "format" to FORMAT,
        "schemaVersion" to a.schemaVersion,
        "exportedAt" to a.exportedAt.toString(),
        "app" to linkedMapOf("name" to "Seemless", "version" to a.appVersion, "platform" to a.platform),
        "scope" to linkedMapOf("kind" to a.scope.kind, "name" to a.scope.name),
        "tracks" to a.entries.map { e ->
            linkedMapOf(
                "identity" to linkedMapOf(
                    "contentHash" to e.identity.contentHash, "fileSize" to e.identity.fileSize,
                    "container" to e.identity.container, "codec" to e.identity.codec,
                    "sampleRate" to e.identity.sampleRate, "channels" to e.identity.channels, "bitDepth" to e.identity.bitDepth,
                    "totalFrames" to e.identity.totalFrames, "durationMs" to e.identity.durationMs,
                ),
                "metadata" to linkedMapOf(
                    "title" to e.metadata.title, "artist" to e.metadata.artist, "album" to e.metadata.album,
                    "albumArtist" to e.metadata.albumArtist, "trackNumber" to e.metadata.trackNumber,
                    "discNumber" to e.metadata.discNumber, "year" to e.metadata.year, "fileName" to e.metadata.fileName,
                ),
                "unloopable" to e.unloopable,
                "transition" to e.transition?.let { t ->
                    linkedMapOf(
                        "selection" to t.selection.name,
                        "sampleRate" to t.sampleRate,
                        "outStartFrame" to t.outStartFrame, "inStartFrame" to t.inStartFrame, "crossfadeFrames" to t.crossfadeFrames,
                        "outStartMs" to t.outStartFrame * 1000 / t.sampleRate, "inStartMs" to t.inStartFrame * 1000 / t.sampleRate,
                        "crossfadeMs" to t.crossfadeFrames * 1000 / t.sampleRate,
                        "shape" to t.shape.name, "correlation" to t.correlation,
                        "quality" to t.quality, "confidence" to t.confidence, "outcome" to t.outcome, "reason" to t.reason,
                        "algorithmVersion" to t.algorithmVersion,
                        "signatureOut" to t.signatureOut?.map { round1(it) }, "signatureIn" to t.signatureIn?.map { round1(it) },
                    )
                },
                "normalization" to e.normalization?.let { linkedMapOf("integratedLufs" to it.integratedLufs, "truePeakDb" to it.truePeakDb, "version" to it.version) },
            )
        },
    ))

    private fun round1(f: Float) = Math.round(f * 10) / 10.0

    fun writeZip(a: Archive, out: OutputStream) {
        ZipOutputStream(out).use { z ->
            z.putNextEntry(ZipEntry(ENTRY)); z.write(toJson(a).toByteArray(Charsets.UTF_8)); z.closeEntry()
            z.putNextEntry(ZipEntry("README.txt")); z.write(README.toByteArray(Charsets.UTF_8)); z.closeEntry()
        }
    }

    // ------------------------------------------------------------------ reading

    class FormatException(message: String) : Exception(message)

    fun readZip(input: InputStream): Archive {
        ZipInputStream(input).use { z ->
            while (true) {
                val e = z.nextEntry ?: break
                if (e.name == ENTRY) {
                    val buf = ByteArrayOutputStream(); z.copyTo(buf)
                    return fromJson(buf.toString(Charsets.UTF_8.name()))
                }
            }
        }
        throw FormatException("This file is not a Seemless transition export (no $ENTRY inside).")
    }

    @Suppress("UNCHECKED_CAST")
    fun fromJson(text: String): Archive {
        val root = (runCatching { Json.parse(text) }.getOrNull() as? Map<String, Any?>)?.let(::JsonObj)
            ?: throw FormatException("The export is not valid JSON.")
        if (root.str("format") != FORMAT) throw FormatException("This file is not a Seemless transition export.")
        val version = root.int("schemaVersion") ?: throw FormatException("The export has no schema version.")
        if (version > SCHEMA_VERSION) throw FormatException("This export was made by a newer Seemless (format $version). Update Seemless to import it.")
        val entries = root.objects("tracks").mapNotNull { t ->
            val id = t.obj("identity") ?: return@mapNotNull null
            val md = t.obj("metadata") ?: return@mapNotNull null
            Entry(
                identity = Identity(id.str("contentHash"), id.long("fileSize") ?: -1, id.str("container"), id.str("codec"),
                    id.int("sampleRate") ?: 0, id.int("channels") ?: 0, id.int("bitDepth"), id.long("totalFrames"), id.long("durationMs") ?: 0),
                metadata = Metadata(md.str("title") ?: "", md.str("artist"), md.str("album"), md.str("albumArtist"),
                    md.int("trackNumber"), md.int("discNumber"), md.int("year"), md.str("fileName")),
                unloopable = t.bool("unloopable") ?: false,
                transition = t.obj("transition")?.let { x ->
                    val sel = runCatching { LoopSelectionType.valueOf(x.str("selection") ?: "") }.getOrNull() ?: return@let null
                    Transition(sel, x.int("sampleRate") ?: return@let null, x.long("outStartFrame") ?: 0, x.long("inStartFrame") ?: 0,
                        x.long("crossfadeFrames") ?: 0, runCatching { FadeShape.valueOf(x.str("shape") ?: "") }.getOrDefault(FadeShape.EQUAL_POWER),
                        x.double("correlation") ?: 0.0, x.double("quality"), x.double("confidence"), x.str("outcome"), x.str("reason"),
                        x.int("algorithmVersion") ?: 0, x.floats("signatureOut"), x.floats("signatureIn"))
                },
                normalization = t.obj("normalization")?.let { n ->
                    Normalization(n.double("integratedLufs") ?: return@let null, n.double("truePeakDb") ?: return@let null, n.int("version") ?: 1)
                },
            )
        }
        val app = root.obj("app")
        val scope = root.obj("scope")
        return Archive(version, runCatching { Instant.parse(root.str("exportedAt")) }.getOrDefault(Instant.EPOCH),
            app?.str("version") ?: "?", app?.str("platform") ?: "?", Scope(scope?.str("kind") ?: "all", scope?.str("name")), entries)
    }

    val README = """
        Seemless transition export (format "$FORMAT", schema version $SCHEMA_VERSION)

        seemless-transitions.json describes, for each track, how its ending blends into its own
        beginning so the whole song repeats. It contains no audio.

        tracks[].identity   how the file is recognised on another device: contentHash (SHA-256 of
                            the file size and three 64 KiB samples of the file, first 16 bytes, hex),
                            fileSize, container, codec, sampleRate, channels, bitDepth, totalFrames,
                            durationMs. File paths are never stored.
        tracks[].metadata   title, artist, album, ... used when the file was re-tagged or re-encoded.
        tracks[].unloopable true when the user marked the track to always play to its end.
        tracks[].transition selection (MANUAL, AUTO_SELECTED, AUTO_DEFAULT or PLAIN_REPEAT),
                            sampleRate, outStartFrame (where the ending starts to blend),
                            inStartFrame (where the introduction enters), crossfadeFrames, the same
                            three values in milliseconds, shape, quality, confidence, reason,
                            algorithmVersion, and signatureOut/signatureIn: loudness envelopes
                            (100 values, dB) over 2 s around each point, used to check that the
                            audio is the same before a transition is applied.
        tracks[].normalization integrated loudness (LUFS) and true peak (dBTP).

        Frame positions are at the stated sampleRate; a decoder with another rate rescales them.
    """.trimIndent()
}

/** A track in the importing device's library, as the import planner sees it. */
data class LocalTrackInfo(
    val id: Long,
    val contentHash: String?,
    val fileSize: Long,
    val sampleRate: Int,
    val totalFrames: Long?,
    val durationMs: Long,
    val title: String,
    val artist: String?,
    val album: String?,
    val unloopable: Boolean,
    val selection: LoopSelectionType?,
    val transition: SongTransition?,
    val transitionSampleRate: Int?,
)

enum class ImportMatch { EXACT, METADATA }

enum class ImportAction {
    /** The transition (and/or unloopable flag) will be saved. */
    APPLY,
    /** The same transition is already saved. */
    ALREADY_PRESENT,
    /** A manual transition is saved here and differs; kept unless the user chooses to replace it. */
    CONFLICT_MANUAL,
    /** No track in this library matches. */
    UNMATCHED,
    /** The positions do not fit this file (different length, not an end-to-start join). */
    INVALID,
}

data class ImportItem(
    val entry: TransitionArchive.Entry,
    val local: LocalTrackInfo?,
    val match: ImportMatch?,
    val action: ImportAction,
    val note: String,
    /** The transition rescaled to the local file's sample rate. */
    val transition: SongTransition?,
    /** True when the audio has to be checked with the signatures before applying (metadata match). */
    val needsAudioCheck: Boolean,
)

data class ImportPlan(val items: List<ImportItem>) {
    fun count(a: ImportAction) = items.count { it.action == a }
}

/**
 * Decides, before anything is changed, what an import would do for every exported track.
 * Matching never uses file paths.
 */
object ImportPlanner {
    const val MAX_DURATION_DIFF_MS = 50L

    fun plan(archive: TransitionArchive.Archive, library: List<LocalTrackInfo>, replaceManual: Boolean = false): ImportPlan {
        val byHash = library.filter { it.contentHash != null }.groupBy { it.contentHash!! to it.fileSize }
        val byMeta = library.groupBy { TextKey.track(it.artist, it.title) }
        val items = archive.entries.map { e ->
            val exact = e.identity.contentHash?.let { byHash[it to e.identity.fileSize]?.firstOrNull() }
            val meta = if (exact == null) byMeta[TextKey.track(e.metadata.artist, e.metadata.title)]
                ?.filter { abs(it.durationMs - e.identity.durationMs) <= MAX_DURATION_DIFF_MS }
                ?.minByOrNull { abs(it.durationMs - e.identity.durationMs) } else null
            val local = exact ?: meta
            val match = when { exact != null -> ImportMatch.EXACT; meta != null -> ImportMatch.METADATA; else -> null }
            if (local == null) return@map ImportItem(e, null, null, ImportAction.UNMATCHED, "No matching track in this library", null, false)
            val t = e.transition
            if (t == null) {
                // only the unloopable flag travels
                val same = local.unloopable == e.unloopable
                return@map ImportItem(e, local, match, if (same) ImportAction.ALREADY_PRESENT else ImportAction.APPLY,
                    if (e.unloopable) "Marked as unloopable" else "No transition saved", null, false)
            }
            if (t.selection == LoopSelectionType.PLAIN_REPEAT) {
                val same = local.selection == LoopSelectionType.PLAIN_REPEAT
                return@map ImportItem(e, local, match, if (same) ImportAction.ALREADY_PRESENT else conflictOr(local, replaceManual),
                    "Plain repeat (no blend)", null, match == ImportMatch.METADATA)
            }
            val src = t.toSongTransition()
            val localRate = local.sampleRate.takeIf { it > 0 } ?: t.sampleRate
            val rescaled = src?.let { if (localRate == t.sampleRate) it else runCatching { it.rescaled(t.sampleRate, localRate) }.getOrNull() }
            val totalFrames = local.totalFrames ?: (local.durationMs * localRate / 1000)
            val problem = if (rescaled == null) "The saved positions are not valid" else TransitionRules.problem(rescaled, totalFrames, localRate)
            if (problem != null) return@map ImportItem(e, local, match, ImportAction.INVALID, problem, null, false)
            val existing = local.transition?.let { lt -> local.transitionSampleRate?.let { r -> if (r == localRate) lt else runCatching { lt.rescaled(r, localRate) }.getOrNull() } }
            val same = existing != null && sameTransition(existing, rescaled!!, localRate)
            val action = when {
                same -> ImportAction.ALREADY_PRESENT
                else -> conflictOr(local, replaceManual)
            }
            val note = when (action) {
                ImportAction.CONFLICT_MANUAL -> "Has its own manual transition"
                ImportAction.ALREADY_PRESENT -> "Already saved"
                else -> if (match == ImportMatch.METADATA) "Matched by title, artist and length; the audio will be checked" else "Same file"
            }
            ImportItem(e, local, match, action, note, rescaled, match == ImportMatch.METADATA && t.signatureOut != null)
        }
        return ImportPlan(items)
    }

    private fun conflictOr(local: LocalTrackInfo, replaceManual: Boolean) =
        if (local.selection == LoopSelectionType.MANUAL && !replaceManual) ImportAction.CONFLICT_MANUAL else ImportAction.APPLY

    /** Same join within 10 ms on each value. */
    fun sameTransition(a: SongTransition, b: SongTransition, rate: Int): Boolean {
        val tol = rate / 100
        return abs(a.outStartFrame - b.outStartFrame) <= tol && abs(a.inStartFrame - b.inStartFrame) <= tol &&
            abs(a.crossfadeFrames - b.crossfadeFrames) <= tol
    }
}
