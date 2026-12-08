package com.seemless.core.identity

import com.seemless.loopengine.SeekableInput
import java.security.MessageDigest

/**
 * Cheap content fingerprint: SHA-256 over the file size plus three 64 KiB samples (start, middle,
 * end). Reading 192 KiB instead of the whole file keeps it fast and battery-friendly on large
 * FLAC/WAV files while still changing when audio data or tags are rewritten. It is computed only
 * when the cheap checks (URI, size, modification time) are inconclusive.
 */
object FileIdentity {
    const val SAMPLE_BYTES = 64 * 1024

    fun quickHash(input: SeekableInput): String {
        val md = MessageDigest.getInstance("SHA-256")
        val size = input.size
        md.update(size.toString().toByteArray())
        val offsets = if (size <= 3L * SAMPLE_BYTES) listOf(0L) else listOf(0L, size / 2 - SAMPLE_BYTES / 2, size - SAMPLE_BYTES)
        for (o in offsets) {
            val len = if (offsets.size == 1) size.toInt() else SAMPLE_BYTES
            md.update(input.readFully(o, len))
        }
        return md.digest().take(16).joinToString("") { "%02x".format(it) }
    }
}

data class StoredIdentity(val uri: String, val size: Long, val modified: Long, val quickHash: String?)

enum class IdentityMatch {
    /** Same file, unchanged. */
    SAME,
    /** Same content found under a different URI (moved/renamed). */
    MOVED,
    /** Same location, but the content changed. Saved loops need verification. */
    MODIFIED,
    /** A different file. */
    DIFFERENT,
}

object IdentityMatcher {
    /**
     * Compares a stored identity with what is observed now. [hash] is invoked lazily, only when the
     * cheap signals cannot decide.
     */
    fun compare(stored: StoredIdentity, uri: String, size: Long, modified: Long, hash: () -> String?): IdentityMatch {
        if (uri == stored.uri) {
            if (size == stored.size && modified == stored.modified) return IdentityMatch.SAME
            val h = hash()
            return if (h != null && h == stored.quickHash) IdentityMatch.SAME else IdentityMatch.MODIFIED
        }
        if (size != stored.size || stored.quickHash == null) return IdentityMatch.DIFFERENT
        val h = hash() ?: return IdentityMatch.DIFFERENT
        return if (h == stored.quickHash) IdentityMatch.MOVED else IdentityMatch.DIFFERENT
    }
}

/** Decision for a saved loop whose file content changed. */
object LoopValidity {
    const val MAX_DURATION_DRIFT_MS = 50L
    const val MIN_SIGNATURE_SIMILARITY = 0.85

    /**
     * A loop survives a file change only if the audio length is (almost) unchanged and the loudness
     * envelopes around both loop points still match what was saved. Otherwise it must be re-analysed
     * rather than silently applied to different audio.
     */
    fun stillValid(oldDurationMs: Long, newDurationMs: Long, similarityAtA: Double, similarityAtB: Double): Boolean =
        kotlin.math.abs(oldDurationMs - newDurationMs) <= MAX_DURATION_DRIFT_MS &&
            similarityAtA >= MIN_SIGNATURE_SIMILARITY && similarityAtB >= MIN_SIGNATURE_SIMILARITY
}

/** Saved-loop priority as specified: manual > user-selected automatic > default automatic > none. */
/** How the transition for a track was chosen. */
enum class LoopSelectionType(val priority: Int) {
    /** Created in the transition editor. */
    MANUAL(3),
    /** The user chose ordinary repeat for this track instead of a transition. */
    PLAIN_REPEAT(3),
    AUTO_SELECTED(2),
    AUTO_DEFAULT(1);

    companion object {
        /**
         * Whether a new selection may replace the existing one. Automatic analysis never replaces a
         * manual loop; any explicit user action may replace anything.
         */
        fun mayReplace(existing: LoopSelectionType?, incoming: LoopSelectionType, userInitiated: Boolean): Boolean {
            if (existing == null) return true
            if (userInitiated) return true
            return incoming.priority > existing.priority
        }
    }
}
