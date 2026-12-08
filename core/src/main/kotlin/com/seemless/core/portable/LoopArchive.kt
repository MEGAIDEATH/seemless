package com.seemless.core.portable

import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.text.TextKey
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlin.math.abs

/**
 * Seemless loop export, format version 1: a ZIP holding `seemless-loops.json` and a
 * README describing the format. Track identity is independent of the file's location (Android
 * content URIs, Windows paths and Linux paths are never compared): a content hash of the file,
 * its size and audio format, with title/artist/album/duration as a fallback.
 * No audio is ever exported.
 */
object LoopArchive {
    const val FORMAT = "seemless-loops"
    const val SCHEMA_VERSION = 1
    const val ENTRY = "seemless-loops.json"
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

    /** A loop between two points inside the song: playback jumps from [endFrame] back to [startFrame]. */
    data class Loop(
        val selection: LoopSelectionType,
        val sampleRate: Int,
        val startFrame: Long,
        val endFrame: Long,
        val crossfadeMs: Int,
        val correlation: Double,
        val score: Double?,
        val algorithmVersion: Int,
        /** Loudness envelopes around the two points, used to check the audio is the same. */
        val signatureA: FloatArray?,
        val signatureB: FloatArray?,
    ) {
        /** The same loop in frames of [rate]. */
        fun rescaled(rate: Int): Loop = if (rate == sampleRate) this
            else copy(sampleRate = rate, startFrame = startFrame * rate / sampleRate, endFrame = endFrame * rate / sampleRate)
    }

    data class Normalization(val integratedLufs: Double, val truePeakDb: Double, val version: Int)

    data class Entry(
        val identity: Identity,
        val metadata: Metadata,
        val unloopable: Boolean,
        /** null: no saved loop (the entry may still carry the unloopable flag). */
        val loop: Loop?,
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
                "loop" to e.loop?.let { l ->
                    linkedMapOf(
                        "selection" to l.selection.name,
                        "sampleRate" to l.sampleRate,
                        "startFrame" to l.startFrame, "endFrame" to l.endFrame,
                        "startMs" to l.startFrame * 1000 / l.sampleRate, "endMs" to l.endFrame * 1000 / l.sampleRate,
                        "crossfadeMs" to l.crossfadeMs, "correlation" to l.correlation, "score" to l.score,
                        "algorithmVersion" to l.algorithmVersion,
                        "signatureA" to l.signatureA?.map { round1(it) }, "signatureB" to l.signatureB?.map { round1(it) },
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
        throw FormatException("This file is not a Seemless loop export (no $ENTRY inside).")
    }

    @Suppress("UNCHECKED_CAST")
    fun fromJson(text: String): Archive {
        val root = (runCatching { Json.parse(text) }.getOrNull() as? Map<String, Any?>)?.let(::JsonObj)
            ?: throw FormatException("The export is not valid JSON.")
        if (root.str("format") != FORMAT) throw FormatException("This file is not a Seemless loop export.")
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
                loop = t.obj("loop")?.let { x ->
                    val sel = runCatching { LoopSelectionType.valueOf(x.str("selection") ?: "") }.getOrNull() ?: return@let null
                    Loop(sel, x.int("sampleRate")?.takeIf { it > 0 } ?: return@let null, x.long("startFrame") ?: return@let null,
                        x.long("endFrame") ?: return@let null, x.int("crossfadeMs") ?: 60, x.double("correlation") ?: 0.0, x.double("score"),
                        x.int("algorithmVersion") ?: 0, x.floats("signatureA"), x.floats("signatureB"))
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
        Seemless loop export (format "$FORMAT", schema version $SCHEMA_VERSION)

        seemless-loops.json describes, for each track, the section that repeats seamlessly: playback
        reaches the loop end (B) and continues from the loop start (A). It contains no audio.

        tracks[].identity   how the file is recognised on another device: contentHash (SHA-256 of
                            the file size and three 64 KiB samples of the file, first 16 bytes, hex),
                            fileSize, container, codec, sampleRate, channels, bitDepth, totalFrames,
                            durationMs. File paths are never stored.
        tracks[].metadata   title, artist, album, ... used when the file was re-tagged or re-encoded.
        tracks[].unloopable true when the user marked the track to always play to its end.
        tracks[].loop       selection (MANUAL, AUTO_SELECTED or AUTO_DEFAULT), sampleRate,
                            startFrame (A), endFrame (B), the same in milliseconds, crossfadeMs,
                            correlation, score, algorithmVersion, and signatureA/signatureB:
                            loudness envelopes (dB) around A and B, used to check that the audio is
                            the same before a loop is applied.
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
    /** The saved loop, if any (in its own sample rate). */
    val loop: LoopArchive.Loop?,
)

enum class ImportMatch { EXACT, METADATA }

enum class ImportAction {
    /** The loop (and/or unloopable flag) will be saved. */
    APPLY,
    /** The same loop is already saved. */
    ALREADY_PRESENT,
    /** A manual loop is saved here and differs; kept unless the user chooses to replace it. */
    CONFLICT_MANUAL,
    /** No track in this library matches. */
    UNMATCHED,
    /** The positions do not fit this file. */
    INVALID,
}

data class ImportItem(
    val entry: LoopArchive.Entry,
    val local: LocalTrackInfo?,
    val match: ImportMatch?,
    val action: ImportAction,
    val note: String,
    /** The loop rescaled to the local file's sample rate. */
    val loop: LoopArchive.Loop?,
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
    /** Shortest loop accepted from an export. */
    const val MIN_LOOP_MS = 1000L

    fun plan(archive: LoopArchive.Archive, library: List<LocalTrackInfo>, replaceManual: Boolean = false): ImportPlan {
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
            val l = e.loop
            if (l == null) {
                // only the unloopable flag travels
                val same = local.unloopable == e.unloopable
                return@map ImportItem(e, local, match, if (same) ImportAction.ALREADY_PRESENT else ImportAction.APPLY,
                    if (e.unloopable) "Marked as unloopable" else "No loop saved", null, false)
            }
            val localRate = local.sampleRate.takeIf { it > 0 } ?: l.sampleRate
            val rescaled = l.rescaled(localRate)
            val totalFrames = local.totalFrames ?: (local.durationMs * localRate / 1000)
            val problem = problem(rescaled, totalFrames)
            if (problem != null) return@map ImportItem(e, local, match, ImportAction.INVALID, problem, null, false)
            val existing = local.loop?.rescaled(localRate)
            val action = when {
                existing != null && sameLoop(existing, rescaled) -> ImportAction.ALREADY_PRESENT
                local.selection == LoopSelectionType.MANUAL && !replaceManual -> ImportAction.CONFLICT_MANUAL
                else -> ImportAction.APPLY
            }
            val note = when (action) {
                ImportAction.CONFLICT_MANUAL -> "Has its own manual loop"
                ImportAction.ALREADY_PRESENT -> "Already saved"
                else -> if (match == ImportMatch.METADATA) "Matched by title, artist and length; the audio will be checked" else "Same file"
            }
            ImportItem(e, local, match, action, note, rescaled, match == ImportMatch.METADATA && l.signatureA != null)
        }
        return ImportPlan(items)
    }

    /** Why [l] cannot be a loop of a file [totalFrames] long, or null. */
    fun problem(l: LoopArchive.Loop, totalFrames: Long): String? = when {
        l.startFrame < 0 || l.endFrame <= l.startFrame -> "The saved positions are not valid"
        totalFrames > 0 && l.endFrame > totalFrames + l.sampleRate / 100 -> "The loop ends after this file ends"
        (l.endFrame - l.startFrame) * 1000 / l.sampleRate < MIN_LOOP_MS -> "The loop is shorter than a second"
        else -> null
    }

    /** Same loop within 10 ms at each point. */
    fun sameLoop(a: LoopArchive.Loop, b: LoopArchive.Loop): Boolean {
        val tol = a.sampleRate / 100
        return a.sampleRate == b.sampleRate && abs(a.startFrame - b.startFrame) <= tol && abs(a.endFrame - b.endFrame) <= tol
    }
}
