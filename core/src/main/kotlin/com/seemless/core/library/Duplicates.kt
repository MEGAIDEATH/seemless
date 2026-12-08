package com.seemless.core.library

import com.seemless.core.text.TextKey
import kotlin.math.abs

/** What the duplicate finder needs to know about a track. */
data class DupCandidate(
    val id: Long,
    val title: String,
    val artist: String?,
    val durationMs: Long,
    val sizeBytes: Long,
    val quickHash: String?,
    val codec: String?,
    val sampleRate: Int?,
    val bitDepth: Int?,
    val bitrate: Int?,
)

enum class DupKind(val label: String) {
    /** The same file content stored more than once. */
    IDENTICAL_FILE("Identical files"),
    /** The same song (artist, title and length) in different files, e.g. a FLAC and an MP3. */
    SAME_SONG("Same song, different files"),
}

/** A set of tracks that look like copies of each other; [keep] is the best-quality one. Nothing is ever deleted. */
data class DuplicateGroup(val kind: DupKind, val tracks: List<DupCandidate>, val keep: Long)

object Duplicates {
    /** Two files of one song may differ by encoder padding; more than this is a different version. */
    const val DURATION_TOLERANCE_MS = 2_000L

    private val LOSSLESS = setOf("flac", "alac", "wav", "pcm", "aiff", "aif", "ape", "wv", "wavpack", "tta")

    fun isLossless(c: DupCandidate) = c.codec?.lowercase()?.let { codec -> LOSSLESS.any { codec.contains(it) } } == true

    /** Higher is better: lossless first, then bit depth, sample rate, bitrate, size. */
    val QUALITY: Comparator<DupCandidate> = compareBy<DupCandidate>(
        { if (isLossless(it)) 1 else 0 }, { it.bitDepth ?: 0 }, { it.sampleRate ?: 0 }, { it.bitrate ?: 0 }, { it.sizeBytes },
    ).thenByDescending { it.id }

    fun find(tracks: List<DupCandidate>): List<DuplicateGroup> {
        val out = ArrayList<DuplicateGroup>()
        val identicalIds = HashSet<Long>()
        tracks.filter { it.quickHash != null }.groupBy { it.quickHash to it.sizeBytes }.values.filter { it.size > 1 }.forEach { g ->
            out += group(DupKind.IDENTICAL_FILE, g)
            g.forEach { identicalIds += it.id }
        }
        tracks.filter { it.title.isNotBlank() && it.durationMs > 0 }.groupBy { TextKey.track(it.artist, it.title) }.values.filter { it.size > 1 }.forEach { same ->
            // chain tracks whose lengths are within the tolerance
            val sorted = same.sortedBy { it.durationMs }
            var run = arrayListOf(sorted.first())
            fun flush() {
                // a run made only of copies of one identical file is already reported
                val distinct = run.distinctBy { if (it.id in identicalIds) "${it.quickHash}/${it.sizeBytes}" else "id${it.id}" }
                if (distinct.size > 1) out += group(DupKind.SAME_SONG, run)
            }
            for (t in sorted.drop(1)) {
                if (abs(t.durationMs - run.last().durationMs) <= DURATION_TOLERANCE_MS) run += t else { flush(); run = arrayListOf(t) }
            }
            flush()
        }
        return out
    }

    private fun group(kind: DupKind, g: List<DupCandidate>): DuplicateGroup {
        val sorted = g.sortedWith(QUALITY.reversed())
        return DuplicateGroup(kind, sorted, sorted.first().id)
    }
}
