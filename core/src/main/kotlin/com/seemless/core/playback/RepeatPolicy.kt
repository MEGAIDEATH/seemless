package com.seemless.core.playback

/** How a track's end is handled. Shared by Android and desktop so both behave the same. */
enum class EndBehavior {
    /** The ending blends into the beginning; the song repeats until the user moves on. */
    SEAMLESS_LOOP,
    /** The song restarts from its first sample without a blend (the user's explicit choice). */
    PLAIN_REPEAT,
    /** The song plays to its real end and the queue continues (or stops if it is the last). */
    PLAY_THROUGH,
}

/** What the player knows about the current track's repeat situation. */
data class LoopStatus(
    val unloopable: Boolean,
    /** A valid transition for this exact file is applied (automatic seamless, selected or manual). */
    val transitionApplied: Boolean,
    /** The user chose plain repeat for this track. */
    val plainRepeatChosen: Boolean,
)

object RepeatPolicy {
    /**
     * With seamless repeat switched on, songs with a transition loop seamlessly; songs marked
     * unloopable always play to their end and the queue moves on (this overrides repeat-one, so an
     * unloopable song is never repeated indefinitely); songs without a usable transition also play
     * through unless the user chose plain repeat for them.
     */
    fun behavior(seamlessEnabled: Boolean, s: LoopStatus): EndBehavior = when {
        s.unloopable -> EndBehavior.PLAY_THROUGH
        !seamlessEnabled -> EndBehavior.PLAY_THROUGH
        s.transitionApplied -> EndBehavior.SEAMLESS_LOOP
        s.plainRepeatChosen -> EndBehavior.PLAIN_REPEAT
        else -> EndBehavior.PLAY_THROUGH
    }

    /** Repeat-one of the regular player never applies to an unloopable song. */
    fun repeatOneAllowed(s: LoopStatus): Boolean = !s.unloopable
}

/** Eligibility for the "Loopable tracks only" shuffle. */
data class LoopCandidate(val trackId: Long, val unloopable: Boolean, val hasValidTransition: Boolean, val available: Boolean = true)

data class LoopableSelection(val eligible: List<Long>, val total: Int, val unloopable: Int, val withoutTransition: Int) {
    val enough: Boolean get() = eligible.size >= MIN_TRACKS
    val summary: String get() = when {
        total == 0 -> "There are no songs here."
        eligible.isEmpty() -> "None of these $total songs has a seamless repeat yet${if (unloopable > 0) " ($unloopable marked unloopable)" else ""}. Analyse them in Seamless › Library scan."
        !enough -> "Only one of these $total songs has a seamless repeat; at least $MIN_TRACKS are needed to shuffle."
        else -> "${eligible.size} of $total songs can repeat seamlessly" +
            listOfNotNull(
                withoutTransition.takeIf { it > 0 }?.let { "$it without a transition" },
                unloopable.takeIf { it > 0 }?.let { "$it marked unloopable" },
            ).joinToString(", ").let { if (it.isEmpty()) "." else " ($it left out)." }
    }

    companion object { const val MIN_TRACKS = 2 }
}

object LoopableShuffle {
    /** Never includes unanalysed tracks, tracks without a valid transition, or unloopable ones. */
    fun select(candidates: List<LoopCandidate>): LoopableSelection {
        val avail = candidates.filter { it.available }.distinctBy { it.trackId }
        val unl = avail.count { it.unloopable }
        val without = avail.count { !it.unloopable && !it.hasValidTransition }
        return LoopableSelection(avail.filter { !it.unloopable && it.hasValidTransition }.map { it.trackId }, avail.size, unl, without)
    }
}
