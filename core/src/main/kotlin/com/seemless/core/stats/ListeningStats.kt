package com.seemless.core.stats

import java.time.DayOfWeek
import java.time.Instant
import java.time.ZoneId
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** How a track stopped being the current track. */
enum class EndReason {
    /** User pressed Next (notification, headset, car, app). */
    USER_NEXT,
    /** User pressed Previous. */
    USER_PREVIOUS,
    /** User picked another track directly (manual selection). */
    USER_SELECTED,
    /** The track played to its end and playback advanced on its own. */
    COMPLETED,
    /** Playback was stopped, the queue cleared, or the app/service ended. */
    STOPPED,
}

/** A finished listening session for one track, produced exactly once. */
data class ListeningEvent(
    val trackId: Long,
    val startedAt: Long,
    val endedAt: Long,
    /** Wall-clock time actually spent playing (pauses excluded). */
    val listenedMs: Long,
    val trackDurationMs: Long,
    val completed: Boolean,
    val skipped: Boolean,
    /** True when the listen counts as meaningful (see [PlaybackSessionTracker]). */
    val meaningful: Boolean,
)

/**
 * Turns low-level player callbacks into clean per-track listening events.
 *
 * Rules:
 *  - A skip is counted only for an explicit USER_NEXT while less than 90 % of the track has been
 *    heard. Natural completion, pauses, interruptions, stops, Previous and direct selection never
 *    count as skips. A track that has looped past its full length is not "skipped" either.
 *  - A listen is *meaningful* if at least min(30 s, 50 % of the duration) was actually played.
 *  - Every session closes exactly once: repeated or duplicate callbacks for the same session are
 *    ignored, which prevents double-counting from internal player events.
 */
class PlaybackSessionTracker(private val clock: () -> Long = System::currentTimeMillis) {

    private var sessionId = 0L
    private var closedSession = -1L
    private var trackId: Long? = null
    private var durationMs = 0L
    private var startedAt = 0L
    private var playingSince: Long? = null
    private var accumulated = 0L

    val currentTrackId: Long? get() = trackId

    /** Starts a new session; closes the previous one with [previousEndReason] if still open. */
    fun onTrackStarted(id: Long, trackDurationMs: Long, playing: Boolean, previousEndReason: EndReason = EndReason.STOPPED): ListeningEvent? {
        val ended = close(previousEndReason)
        sessionId++
        trackId = id
        durationMs = trackDurationMs
        startedAt = clock()
        accumulated = 0
        playingSince = if (playing) startedAt else null
        return ended
    }

    fun onPlayingChanged(playing: Boolean) {
        if (trackId == null) return
        val now = clock()
        if (playing && playingSince == null) playingSince = now
        if (!playing && playingSince != null) { accumulated += now - playingSince!!; playingSince = null }
    }

    /** Closes the current session. Returns null if there is none or it was already closed. */
    fun close(reason: EndReason): ListeningEvent? {
        val id = trackId ?: return null
        if (closedSession == sessionId) return null
        closedSession = sessionId
        onPlayingChanged(false)
        val listened = accumulated
        val completed = reason == EndReason.COMPLETED || (durationMs > 0 && listened >= durationMs * 0.9)
        val skipped = reason == EndReason.USER_NEXT && !completed && listened < com.seemless.core.recap.SkipRule.THRESHOLD_MS
        val meaningfulThreshold = if (durationMs > 0) min(30_000L, durationMs / 2) else 30_000L
        trackId = null
        return ListeningEvent(id, startedAt, clock(), listened, durationMs, completed, skipped, listened >= meaningfulThreshold)
    }
}

enum class DayPart(val title: String, val hours: IntRange) {
    MORNING("Your Morning Music", 5..11),
    AFTERNOON("Afternoon Favorites", 12..16),
    EVENING("Your Usual Evening Tracks", 17..20),
    LATE_NIGHT("Late Night Listening", 21..28); // 21..23 and 0..4 (hour + 24)

    companion object {
        fun of(hour: Int): DayPart = when (hour) {
            in 5..11 -> MORNING
            in 12..16 -> AFTERNOON
            in 17..20 -> EVENING
            else -> LATE_NIGHT
        }
    }
}

/** Minimal listening history row used by the pattern analyser. */
data class HistoryEntry(val trackId: Long, val timestamp: Long, val listenedMs: Long, val completed: Boolean, val skipped: Boolean)

data class ContextualSection(
    val key: String,
    val title: String,
    val subtitle: String,
    val trackIds: List<Long>,
)

sealed interface PatternResult {
    data class Ready(val sections: List<ContextualSection>) : PatternResult
    /** Not enough history yet; [progress] is 0..1 towards the first recommendation. */
    data class InsufficientData(val meaningfulListens: Int, val needed: Int, val progress: Float) : PatternResult
}

/**
 * On-device discovery of time-of-day and day-of-week listening habits.
 *
 * For each track and context c (day part or weekday) we compute an exponentially time-decayed
 * listen weight (half-life [halfLifeDays]). A track belongs to context c when:
 *   - it was played in c on at least [minDistinctDays] different calendar days (a habit, not a binge),
 *   - its share of plays in c exceeds the overall share of c by the lift factor [minLift],
 *     with Laplace smoothing so that rare tracks cannot produce spurious lifts.
 * Skips count negatively. A context section appears only if it has at least [minTracksPerSection]
 * qualifying tracks; until then no pattern is claimed (cold start).
 */
class ListeningPatternAnalyzer(
    private val zone: ZoneId = ZoneId.systemDefault(),
    private val halfLifeDays: Double = 30.0,
    private val minDistinctDays: Int = 3,
    private val minLift: Double = 1.3,
    private val minTracksPerSection: Int = 3,
    private val minMeaningfulListens: Int = 20,
    private val maxTracksPerSection: Int = 25,
) {
    private data class Key(val track: Long, val ctx: String)

    fun analyze(history: List<HistoryEntry>, now: Long = System.currentTimeMillis()): PatternResult {
        val meaningful = history.filter { !it.skipped && (it.completed || it.listenedMs >= 30_000) }
        if (meaningful.size < minMeaningfulListens) {
            return PatternResult.InsufficientData(meaningful.size, minMeaningfulListens, meaningful.size.toFloat() / minMeaningfulListens)
        }
        val weight = HashMap<Key, Double>()
        val days = HashMap<Key, MutableSet<Long>>()
        val trackTotal = HashMap<Long, Double>()
        val ctxTotal = HashMap<String, Double>()
        var grand = 0.0
        for (e in history) {
            val ageDays = max(0.0, (now - e.timestamp) / 86_400_000.0)
            val decay = 0.5.pow(ageDays / halfLifeDays)
            val value = when {
                e.skipped -> -0.5
                e.completed || e.listenedMs >= 30_000 -> 1.0
                else -> 0.0
            } * decay
            if (value == 0.0) continue
            val dt = Instant.ofEpochMilli(e.timestamp).atZone(zone)
            val day = dt.toLocalDate().toEpochDay()
            for (ctx in listOf("part:" + DayPart.of(dt.hour).name, "dow:" + dt.dayOfWeek.name)) {
                val k = Key(e.trackId, ctx)
                weight[k] = (weight[k] ?: 0.0) + value
                if (value > 0) days.getOrPut(k) { HashSet() }.add(day)
                if (value > 0 && ctx.startsWith("part:")) {
                    ctxTotal[ctx] = (ctxTotal[ctx] ?: 0.0) + value
                }
                if (value > 0 && ctx.startsWith("dow:")) ctxTotal[ctx] = (ctxTotal[ctx] ?: 0.0) + value
            }
            if (value > 0) { trackTotal[e.trackId] = (trackTotal[e.trackId] ?: 0.0) + value; grand += value }
        }
        if (grand <= 0) return PatternResult.InsufficientData(meaningful.size, minMeaningfulListens, 1f)
        val sections = ArrayList<ContextualSection>()
        val contexts = DayPart.entries.map { "part:" + it.name } + DayOfWeek.entries.map { "dow:" + it.name }
        for (ctx in contexts) {
            val isDow = ctx.startsWith("dow:")
            val ctxShare = (ctxTotal[ctx] ?: 0.0) / grand
            if (ctxShare <= 0) continue
            val needDays = if (isDow) minDistinctDays else minDistinctDays
            val scored = ArrayList<Pair<Long, Double>>()
            for ((track, total) in trackTotal) {
                val k = Key(track, ctx)
                val w = weight[k] ?: continue
                if (w <= 0) continue
                val distinct = days[k]?.size ?: 0
                if (distinct < needDays) continue
                // smoothed share of this track's listens that happen in ctx
                val share = (w + ctxShare) / (total + 1.0)
                val lift = share / ctxShare
                if (lift >= minLift) scored += track to w * lift
            }
            if (scored.size >= minTracksPerSection) {
                val ids = scored.sortedByDescending { it.second }.take(maxTracksPerSection).map { it.first }
                val (title, subtitle) = if (isDow) {
                    val d = DayOfWeek.valueOf(ctx.removePrefix("dow:"))
                    val name = d.name.lowercase().replaceFirstChar { it.uppercase() }
                    "Your ${name}s" to "What you keep coming back to on ${name}s"
                } else {
                    val p = DayPart.valueOf(ctx.removePrefix("part:"))
                    p.title to when (p) {
                        DayPart.MORNING -> "Tracks you reach for between 5 and 11 am"
                        DayPart.AFTERNOON -> "Your midday and afternoon regulars"
                        DayPart.EVENING -> "What usually plays from 5 to 9 pm"
                        DayPart.LATE_NIGHT -> "Your after-9 pm listening"
                    }
                }
                sections += ContextualSection(ctx, title, subtitle, ids)
            }
        }
        return PatternResult.Ready(sections)
    }

    /** The day-part section matching the current time, if one exists. */
    fun currentDayPart(now: Long = System.currentTimeMillis()): DayPart =
        DayPart.of(Instant.ofEpochMilli(now).atZone(zone).hour)
}
