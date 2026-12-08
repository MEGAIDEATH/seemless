package com.seemless.core.playback

/** How a track's end is handled. Shared by Android and desktop so both behave the same. */
enum class EndBehavior {
    /** The loop section repeats seamlessly until the user moves on. */
    SEAMLESS_LOOP,
    /** The song plays to its real end and the queue continues (or stops if it is the last). */
    PLAY_THROUGH,
}

/** What the player knows about the current track's repeat situation. */
data class LoopStatus(
    val unloopable: Boolean,
    /** A valid loop for this exact file is applied (automatic, selected or manual). */
    val loopApplied: Boolean,
)

object RepeatPolicy {
    /**
     * With seamless repeat switched on, songs with a loop repeat it seamlessly; songs marked
     * unloopable always play to their end and the queue moves on (this overrides repeat-one, so an
     * unloopable song is never repeated indefinitely); songs without a loop also play
     * through.
     */
    fun behavior(seamlessEnabled: Boolean, s: LoopStatus): EndBehavior = when {
        s.unloopable -> EndBehavior.PLAY_THROUGH
        !seamlessEnabled -> EndBehavior.PLAY_THROUGH
        s.loopApplied -> EndBehavior.SEAMLESS_LOOP
        else -> EndBehavior.PLAY_THROUGH
    }

    /** Repeat-one of the regular player never applies to an unloopable song. */
    fun repeatOneAllowed(s: LoopStatus): Boolean = !s.unloopable
}

/** Eligibility for the "Loopable tracks only" shuffle. */
data class LoopCandidate(val trackId: Long, val unloopable: Boolean, val hasValidLoop: Boolean, val available: Boolean = true)

data class LoopableSelection(val eligible: List<Long>, val total: Int, val unloopable: Int, val withoutLoop: Int) {
    val enough: Boolean get() = eligible.size >= MIN_TRACKS
    val summary: String get() = when {
        total == 0 -> "There are no songs here."
        eligible.isEmpty() -> "None of these $total songs has a seamless loop yet${if (unloopable > 0) " ($unloopable marked unloopable)" else ""}. Analyse them in Seamless › Library scan."
        !enough -> "Only one of these $total songs has a seamless loop; at least $MIN_TRACKS are needed to shuffle."
        else -> "${eligible.size} of $total songs can loop seamlessly" +
            listOfNotNull(
                withoutLoop.takeIf { it > 0 }?.let { "$it without a loop" },
                unloopable.takeIf { it > 0 }?.let { "$it marked unloopable" },
            ).joinToString(", ").let { if (it.isEmpty()) "." else " ($it left out)." }
    }

    companion object { const val MIN_TRACKS = 2 }
}

object LoopableShuffle {
    /** Never includes unanalysed tracks, tracks without a valid loop, or unloopable ones. */
    fun select(candidates: List<LoopCandidate>): LoopableSelection {
        val avail = candidates.filter { it.available }.distinctBy { it.trackId }
        val unl = avail.count { it.unloopable }
        val without = avail.count { !it.unloopable && !it.hasValidLoop }
        return LoopableSelection(avail.filter { !it.unloopable && it.hasValidLoop }.map { it.trackId }, avail.size, unl, without)
    }
}
