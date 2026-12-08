package com.seemless.loopengine

/**
 * Version of the full-song transition analysis. Stored with every result so stale results can be
 * found. Version 1 was the retired internal-section loop detector; its results are never read as
 * transitions.
 */
const val TRANSITION_ALGORITHM_VERSION = 3

/** How the two sides are weighted across the overlap. */
enum class FadeShape {
    /** Both sides fade (correlation-adaptive constant power): for comparable levels. */
    EQUAL_POWER,

    /**
     * The introduction enters at full level (after a few milliseconds) while the ending fades
     * under it: for endings that are already decaying or fading out, so the intro's first beat
     * is not softened into an artificial fade-in.
     */
    INTRO_AT_FULL,
}

/**
 * How the end of a song joins its own beginning. The song plays from frame 0 through
 * [outStartFrame]; from there the ending ([outStartFrame] … [outEndFrame]) and the introduction
 * ([inStartFrame] … [inEndFrame]) overlap for [crossfadeFrames]; then the song continues from
 * [inEndFrame] through the whole song again. Only the overlap is engineered — everything else is
 * the song as recorded.
 */
data class SongTransition(
    val outStartFrame: Long,
    val inStartFrame: Long,
    val crossfadeFrames: Int,
    val shape: FadeShape = FadeShape.EQUAL_POWER,
    /** Waveform correlation of the two overlapping regions (-1..1), drives the equal-power curve. */
    val correlation: Double = 0.0,
) {
    init {
        require(crossfadeFrames >= 0) { "Negative crossfade" }
        require(inStartFrame >= 0) { "Intro start before the beginning" }
        require(outStartFrame > inStartFrame + crossfadeFrames) { "The ending must come after the introduction" }
    }

    val outEndFrame: Long get() = outStartFrame + crossfadeFrames
    val inEndFrame: Long get() = inStartFrame + crossfadeFrames

    /** Output length of one repetition after the first (from the intro entry to the next transition). */
    val cycleFrames: Long get() = outStartFrame - inStartFrame

    /** The same transition in frames of a source decoded at [toRate]. */
    fun rescaled(fromRate: Int, toRate: Int): SongTransition {
        if (fromRate == toRate) return this
        fun s(v: Long) = v * toRate / fromRate
        return copy(outStartFrame = s(outStartFrame), inStartFrame = s(inStartFrame), crossfadeFrames = (crossfadeFrames.toLong() * toRate / fromRate).toInt())
    }
}

/** Component scores, each 0..1 (1 = ideal). */
data class TransitionScores(
    /** Spectral envelope of the ending vs the introduction. */
    val timbre: Double,
    /** Chroma similarity combined with key compatibility. */
    val harmony: Double,
    /** Loudness continuity from before the transition to after it. */
    val loudness: Double,
    /** Beat-grid continuity (bars line up) — 0.5 is neutral when either side has no clear beat. */
    val rhythm: Double,
    /** Freedom from clashing transients (flams) inside the overlap. */
    val transients: Double,
    /** How little audible music is skipped at either boundary. */
    val completeness: Double,
    /** Similar stereo image on both sides. */
    val stereo: Double,
    /** Little time with two full-level passages sounding on top of each other. */
    val clarity: Double,
    /** Measured on the rendered transition: smooth loudness path, no dip, no bump, no silence. */
    val rendered: Double,
)

data class TransitionCandidate(
    val transition: SongTransition,
    val sampleRate: Int,
    /** Estimated transition quality 0..1. */
    val quality: Double,
    /** How much the estimate can be trusted 0..1 (clear beat, clear key, render agrees with features). */
    val confidence: Double,
    val scores: TransitionScores,
    val beatMatched: Boolean,
    /** Seconds of audible music skipped after the transition point at the end. */
    val skippedEndSeconds: Double,
    /** Seconds of audible music skipped at the beginning on repetitions. */
    val skippedIntroSeconds: Double,
    val explanation: String,
) {
    val outStartMs: Long get() = transition.outStartFrame * 1000 / sampleRate
    val inStartMs: Long get() = transition.inStartFrame * 1000 / sampleRate
    val crossfadeMs: Long get() = transition.crossfadeFrames.toLong() * 1000 / sampleRate
    val confidenceLevel: ConfidenceLevel get() = ConfidenceLevel.of(confidence)
}

enum class ConfidenceLevel(val label: String) {
    HIGH("High"), MEDIUM("Medium"), LOW("Low");

    companion object {
        fun of(c: Double) = when {
            c >= 0.72 -> HIGH
            c >= 0.5 -> MEDIUM
            else -> LOW
        }
    }
}

enum class TransitionOutcome {
    /** At least one transition good enough to be unnoticeable. */
    SEAMLESS,

    /** No high-quality transition; the best available ones are offered with lower confidence. */
    BEST_AVAILABLE,

    /** Nothing worth offering; ordinary repeat is the honest choice. */
    NONE,
}

/** What the analysis found at the two ends of the song (frames of the analysed source). */
data class SongBoundaries(
    /** First audible sample (after leading silence). */
    val introStartFrame: Long,
    /** Last audible sample (before trailing silence). */
    val contentEndFrame: Long,
    /** Where a fade-out or long final decay begins, if there is one. */
    val fadeOutStartFrame: Long?,
    /** Where a fade-in at the start reaches full level, if there is one. */
    val fadeInEndFrame: Long?,
)

data class TransitionAnalysisResult(
    val outcome: TransitionOutcome,
    val candidates: List<TransitionCandidate>,
    val sampleRate: Int,
    val channels: Int,
    val totalFrames: Long,
    val boundaries: SongBoundaries?,
    val introTempoBpm: Double?,
    val endingTempoBpm: Double?,
    val introKey: String?,
    val endingKey: String?,
    /** Peak envelope of the whole song: one byte (0..255, sqrt-scaled) per [waveformHopSeconds]. */
    val waveform: ByteArray,
    val waveformHopSeconds: Double,
    val analysisMillis: Long,
    val algorithmVersion: Int = TRANSITION_ALGORITHM_VERSION,
    /** Plain-language summary when no seamless transition was found. */
    val message: String? = null,
    /** Loudness measured in the same decoding pass (null for files decoded at both ends only). */
    val loudness: LoudnessResult? = null,
)

/**
 * Limits that keep any transition — automatic or made by hand — a join from the END of the song
 * to its BEGINNING, never a jump into the middle.
 */
object TransitionRules {
    /** The transition may begin at most this long before the end (and never before the midpoint). */
    const val MAX_ENDING_SECONDS = 90.0

    /** Repetitions may enter the song at most this far in (and within its first fifth). */
    const val MAX_INTRO_ENTRY_SECONDS = 30.0
    const val MIN_CROSSFADE_SECONDS = 0.02
    const val MAX_CROSSFADE_SECONDS = 15.0

    data class Bounds(val minOut: Long, val maxOut: Long, val minIn: Long, val maxIn: Long, val minCrossfade: Int, val maxCrossfade: Int)

    fun bounds(totalFrames: Long, sampleRate: Int): Bounds {
        val minOut = maxOf(totalFrames / 2, totalFrames - (MAX_ENDING_SECONDS * sampleRate).toLong())
        val maxIn = minOf((MAX_INTRO_ENTRY_SECONDS * sampleRate).toLong(), totalFrames / 5)
        return Bounds(
            minOut = minOut, maxOut = totalFrames, minIn = 0, maxIn = maxIn,
            minCrossfade = (MIN_CROSSFADE_SECONDS * sampleRate).toInt(), maxCrossfade = (MAX_CROSSFADE_SECONDS * sampleRate).toInt(),
        )
    }

    /** Moves each point into its allowed range. */
    fun clamp(t: SongTransition, b: Bounds): SongTransition {
        val out = t.outStartFrame.coerceIn(b.minOut, b.maxOut)
        val inn = t.inStartFrame.coerceIn(b.minIn, b.maxIn)
        val xf = t.crossfadeFrames.coerceIn(b.minCrossfade, b.maxCrossfade).coerceAtMost((out - inn - 1).toInt())
        return t.copy(outStartFrame = out, inStartFrame = inn, crossfadeFrames = xf)
    }

    /** Null when [t] is an end-to-beginning join, otherwise the reason it is not. */
    fun problem(t: SongTransition, totalFrames: Long, sampleRate: Int): String? {
        val b = bounds(totalFrames, sampleRate)
        return when {
            t.outStartFrame < b.minOut -> "The transition must start in the ending of the song."
            t.outStartFrame > b.maxOut -> "The transition must start before the song ends."
            t.inStartFrame > b.maxIn -> "The song must continue from its introduction."
            t.crossfadeFrames < b.minCrossfade || t.crossfadeFrames > b.maxCrossfade -> "The crossfade length is out of range."
            else -> null
        }
    }
}
