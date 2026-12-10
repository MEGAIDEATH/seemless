package com.seemless.loopengine

/** Version of the detection algorithm. Stored with every analysis so stale results can be found. */
/**
 * Version 4: the 1.0 section-loop detector, restored (same as version 1). Versions 2 and 3 were the
 * 1.2 Smart Loop rebuilds (70 % minimum, then longest good loop), both withdrawn.
 */
const val LOOP_ALGORITHM_VERSION = 4

/** Per-component scores, each 0..1. */
data class ScoreBreakdown(
    /** Spectral-envelope (timbre) similarity of the regions around A and B. */
    val timbre: Double,
    /** Pitch-class (harmonic) similarity. */
    val harmony: Double,
    /** Loudness match across the seam. */
    val energy: Double,
    /** Sample-level waveform continuity at the seam after alignment. */
    val seam: Double,
    /** Beat/bar alignment of the loop length and boundaries (0.5 = neutral when no tempo). */
    val beat: Double,
    /** Preference for loops long enough to keep the music developing. */
    val length: Double,
    /** Multiplicative penalty applied for silence, fade-outs or sudden loudness changes (1 = none). */
    val penalty: Double,
)

data class LoopCandidate(
    val startFrame: Long,
    val endFrame: Long,
    val sampleRate: Int,
    /** Overall compatibility 0..1. */
    val score: Double,
    val breakdown: ScoreBreakdown,
    /** Normalised waveform correlation at the seam (-1..1), drives the crossfade curve. */
    val seamCorrelation: Double,
    /** Recommended crossfade length in milliseconds. */
    val crossfadeMs: Int,
    /** Musical length in beats when a reliable tempo exists, otherwise null. */
    val beats: Int?,
    val explanation: String,
    /** Share of the usable song the loop repeats (0..1); shown to the user; not a requirement. */
    val coverage: Double = 0.0,
    /** How sure the analysis is that the score reflects what is heard (0..1). */
    val confidence: Double = 0.0,
) {
    val startMs: Long get() = startFrame * 1000 / sampleRate
    val endMs: Long get() = endFrame * 1000 / sampleRate
    val durationMs: Long get() = endMs - startMs
}

enum class LoopAnalysisOutcome { FOUND, NO_SUITABLE_LOOP }

data class LoopAnalysisResult(
    val outcome: LoopAnalysisOutcome,
    val candidates: List<LoopCandidate>,
    val sampleRate: Int,
    val channels: Int,
    val totalFrames: Long,
    val tempoBpm: Double?,
    val tempoConfidence: Double,
    /** Peak envelope for waveform display: one byte (0..255, sqrt-scaled) per [waveformHopSeconds]. */
    val waveform: ByteArray,
    val waveformHopSeconds: Double,
    val analysisMillis: Long,
    val algorithmVersion: Int = LOOP_ALGORITHM_VERSION,
    /** Human-readable reason when no loop was found. */
    val message: String? = null,
    /** True when only the first part of a very long file was analysed. */
    val truncated: Boolean = false,
    /** Integrated loudness and true peak of the whole file (null when only part of it was decoded). */
    val loudness: LoudnessResult? = null,
    /** Usable song length: up to the last audible sound (trailing silence excluded). */
    val usableFrames: Long = totalFrames,
    /** True when the thorough search (every frame, not only beats) was used. */
    val exhaustive: Boolean = false,
)

/** A loop region ready for playback. */
data class LoopRegion(
    val startFrame: Long,
    val endFrame: Long,
    val crossfadeFrames: Int,
    /** Seam correlation used for the adaptive crossfade curve (clamped to 0..1 at use). */
    val correlation: Double,
) {
    init {
        require(endFrame > startFrame) { "Loop end must be after loop start" }
    }
    val lengthFrames: Long get() = endFrame - startFrame
}
