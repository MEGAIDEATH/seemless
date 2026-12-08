package com.seemless.core.recap

import java.time.DayOfWeek
import java.time.LocalDate

enum class AchievementCategory(val title: String) {
    TIME("Listening time"),
    ARTISTS("Artists"),
    TRACKS("Songs"),
    ALBUMS("Albums"),
    GENRES("Genres"),
    DAYS("Listening days"),
    RECAPS("Recaps"),
    SEAMLESS("Seamless repeats"),
}

/** What is counted for an achievement. */
enum class Measure { MINUTES, ARTISTS, TRACKS, ALBUMS, GENRES, DAYS, STREAK, WEEK_RECAP, MONTH_RECAP, YEAR_RECAP, SEAMLESS_TRACKS }

data class AchievementDef(val id: String, val title: String, val description: String, val category: AchievementCategory, val measure: Measure, val target: Int)

data class AchievementState(val def: AchievementDef, val progress: Int, val unlockedAt: LocalDate?) {
    val unlocked: Boolean get() = unlockedAt != null
    val fraction: Float get() = if (unlocked) 1f else (progress.toFloat() / def.target).coerceIn(0f, 1f)
}

/** Everything achievements are computed from (all derived from listen records and saved transitions). */
data class AchievementInputs(
    /** Listening per local day. */
    val dailyMs: Map<LocalDate, Long>,
    val firstHeard: FirstHeard,
    /** Dates on which each saved seamless transition was saved (one per track). */
    val seamlessSavedDates: List<LocalDate>,
    val today: LocalDate,
)

/**
 * Seemless's own milestones. Each unlock date is when the threshold was actually crossed (replayed
 * from history), and once stored an unlock is permanent: [evaluate] never moves or removes it.
 */
object Achievements {
    private fun d(id: String, title: String, desc: String, c: AchievementCategory, m: Measure, t: Int) = AchievementDef(id, title, desc, c, m, t)

    val ALL: List<AchievementDef> = listOf(
        d("min-60", "First Hour", "Listen for 60 minutes", AchievementCategory.TIME, Measure.MINUTES, 60),
        d("min-100", "Hundred Minutes", "Listen for 100 minutes", AchievementCategory.TIME, Measure.MINUTES, 100),
        d("min-500", "Settling In", "Listen for 500 minutes", AchievementCategory.TIME, Measure.MINUTES, 500),
        d("min-1000", "Thousand Minutes", "Listen for 1,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 1_000),
        d("min-5000", "Long Player", "Listen for 5,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 5_000),
        d("min-10000", "Ten Thousand", "Listen for 10,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 10_000),
        d("art-10", "New Voices", "Discover 10 different artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 10),
        d("art-25", "Wider Circle", "Discover 25 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 25),
        d("art-50", "Full Room", "Discover 50 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 50),
        d("art-100", "Hundred Voices", "Discover 100 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 100),
        d("art-250", "Festival", "Discover 250 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 250),
        d("art-500", "Atlas of Sound", "Discover 500 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 500),
        d("trk-50", "Fifty Songs", "Listen to 50 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 50),
        d("trk-100", "Hundred Songs", "Listen to 100 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 100),
        d("trk-500", "Deep Shelves", "Listen to 500 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 500),
        d("trk-1000", "Thousand Songs", "Listen to 1,000 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 1_000),
        d("trk-5000", "Collector", "Listen to 5,000 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 5_000),
        d("alb-10", "Ten Albums", "Explore 10 different albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 10),
        d("alb-25", "Crate Digger", "Explore 25 albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 25),
        d("alb-50", "Record Shelf", "Explore 50 albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 50),
        d("alb-100", "Hundred Albums", "Explore 100 albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 100),
        d("gen-5", "Genre Curious", "Listen to 5 different genres", AchievementCategory.GENRES, Measure.GENRES, 5),
        d("gen-10", "Genre Explorer", "Listen to 10 different genres", AchievementCategory.GENRES, Measure.GENRES, 10),
        d("gen-25", "Genre Atlas", "Listen to 25 different genres", AchievementCategory.GENRES, Measure.GENRES, 25),
        d("day-7", "A Week of Music", "Listen on 7 different days", AchievementCategory.DAYS, Measure.DAYS, 7),
        d("day-30", "Thirty Days", "Listen on 30 different days", AchievementCategory.DAYS, Measure.DAYS, 30),
        d("streak-30", "Unbroken", "Listen on 30 consecutive days", AchievementCategory.DAYS, Measure.STREAK, 30),
        d("rec-week", "First Week Recap", "Complete your first weekly recap", AchievementCategory.RECAPS, Measure.WEEK_RECAP, 1),
        d("rec-month", "First Month Recap", "Complete your first monthly recap", AchievementCategory.RECAPS, Measure.MONTH_RECAP, 1),
        d("rec-year", "First Year Recap", "Complete your first yearly recap", AchievementCategory.RECAPS, Measure.YEAR_RECAP, 1),
        d("loop-10", "Endless", "Save seamless repeats for 10 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 10),
        d("loop-50", "Loop Library", "Save seamless repeats for 50 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 50),
        d("loop-100", "Infinite Shelf", "Save seamless repeats for 100 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 100),
    )

    /** A day counts towards listening days when at least a minute was heard. */
    private const val DAY_MS = 60_000L

    fun evaluate(inputs: AchievementInputs, stored: Map<String, LocalDate>): List<AchievementState> {
        val days = inputs.dailyMs.filter { it.value >= DAY_MS }.keys.sorted()
        // cumulative minutes by day
        val cumulative = ArrayList<Pair<LocalDate, Long>>()
        var acc = 0L
        for ((date, ms) in inputs.dailyMs.toSortedMap()) { acc += ms; cumulative += date to acc / 60_000 }
        val totalMinutes = acc / 60_000
        fun crossedDate(n: Int, dates: List<LocalDate>): LocalDate? = dates.sorted().getOrNull(n - 1)
        val (streakNow, streakDates) = streaks(days)
        fun recapDates(kind: Measure): List<LocalDate> {
            // a recap is complete when its period has ended and it contains listening
            val periods = days.map { when (kind) {
                Measure.WEEK_RECAP -> PeriodRecaps.weekOf(it)
                Measure.MONTH_RECAP -> PeriodRecaps.monthOf(it)
                else -> PeriodRecaps.yearOf(it)
            } }.distinct()
            return periods.map { it.second.plusDays(1) }.filter { !it.isAfter(inputs.today) }
        }
        return ALL.map { def ->
            val (progress, reached) = when (def.measure) {
                Measure.MINUTES -> totalMinutes.toInt() to cumulative.firstOrNull { it.second >= def.target }?.first
                Measure.ARTISTS -> inputs.firstHeard.artists.size to crossedDate(def.target, inputs.firstHeard.artists.values.toList())
                Measure.TRACKS -> inputs.firstHeard.tracks.size to crossedDate(def.target, inputs.firstHeard.tracks.values.toList())
                Measure.ALBUMS -> inputs.firstHeard.albums.size to crossedDate(def.target, inputs.firstHeard.albums.values.toList())
                Measure.GENRES -> inputs.firstHeard.genres.size to crossedDate(def.target, inputs.firstHeard.genres.values.toList())
                Measure.DAYS -> days.size to days.getOrNull(def.target - 1)
                Measure.STREAK -> streakNow to streakDates[def.target]
                Measure.WEEK_RECAP, Measure.MONTH_RECAP, Measure.YEAR_RECAP -> recapDates(def.measure).let { it.size to it.minOrNull() }
                Measure.SEAMLESS_TRACKS -> inputs.seamlessSavedDates.size to crossedDate(def.target, inputs.seamlessSavedDates)
            }
            AchievementState(def, progress, stored[def.id] ?: reached)
        }
    }

    /** Longest run so far (as progress) and, for each run length, the first day it was reached. */
    private fun streaks(days: List<LocalDate>): Pair<Int, Map<Int, LocalDate>> {
        val firstReached = HashMap<Int, LocalDate>()
        var run = 0; var best = 0; var prev: LocalDate? = null
        for (d in days) {
            run = if (prev != null && prev.plusDays(1) == d) run + 1 else 1
            if (run > best) { for (k in best + 1..run) firstReached.putIfAbsent(k, d); best = run }
            prev = d
        }
        return best to firstReached
    }

    @Suppress("unused")
    private val WEEK_START = DayOfWeek.MONDAY
}
