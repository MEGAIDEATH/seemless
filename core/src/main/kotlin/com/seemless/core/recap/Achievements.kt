package com.seemless.core.recap

import java.time.DayOfWeek
import java.time.LocalDate

enum class AchievementCategory(val title: String) {
    TIME("Listening time"),
    PLAYS("Songs played"),
    ARTISTS("Artists"),
    TRACKS("Songs explored"),
    ALBUMS("Albums"),
    GENRES("Genres"),
    DAYS("Listening days"),
    RECAPS("Recaps"),
    SEAMLESS("Seamless loops"),
    COLLECTION("Collection"),
}

/** What is counted for an achievement. */
enum class Measure {
    MINUTES, PLAYS, ARTISTS, TRACKS, ALBUMS, GENRES, DAYS, STREAK,
    DAY_RECAP, WEEK_RECAP, MONTH_RECAP, YEAR_RECAP, YEAR_COMPARISON,
    SEAMLESS_TRACKS, LOOP_PASSES, LIBRARY,
}

data class AchievementDef(val id: String, val title: String, val description: String, val category: AchievementCategory, val measure: Measure, val target: Int)

data class AchievementState(val def: AchievementDef, val progress: Int, val unlockedAt: LocalDate?) {
    val unlocked: Boolean get() = unlockedAt != null
    val fraction: Float get() = if (unlocked) 1f else (progress.toFloat() / def.target).coerceIn(0f, 1f)
}

/** Everything achievements are computed from (all derived from listen records and saved loops). */
data class AchievementInputs(
    /** Listening per local day. */
    val dailyMs: Map<LocalDate, Long>,
    val firstHeard: FirstHeard,
    /** Dates on which each seamless loop was saved (one per track). */
    val seamlessSavedDates: List<LocalDate>,
    val today: LocalDate,
    /** Qualified plays (meaningful listens, each loop pass included) per local day. */
    val dailyPlays: Map<LocalDate, Int> = emptyMap(),
    /** Completed seamless loop passes per local day. */
    val dailyLoopPasses: Map<LocalDate, Int> = emptyMap(),
    /** Playable tracks in the library now (collection milestones unlock on the day they are seen). */
    val librarySize: Int = 0,
)

/**
 * Seemless's own milestones. Each unlock date is when the threshold was actually crossed (replayed
 * from history), and once stored an unlock is permanent: [evaluate] never moves or removes it.
 */
object Achievements {
    private fun d(id: String, title: String, desc: String, c: AchievementCategory, m: Measure, t: Int) = AchievementDef(id, title, desc, c, m, t)

    val ALL: List<AchievementDef> = listOf(
        // listening minutes (accumulated)
        d("min-2500", "First Milestone", "Listen for 2,500 minutes", AchievementCategory.TIME, Measure.MINUTES, 2_500),
        d("min-5000", "Bronze Listener", "Listen for 5,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 5_000),
        d("min-10000", "Dedicated Listener", "Listen for 10,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 10_000),
        d("min-25000", "Silver Listener", "Listen for 25,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 25_000),
        d("min-50000", "Gold Listener", "Listen for 50,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 50_000),
        d("min-75000", "Platinum Listener", "Listen for 75,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 75_000),
        d("min-100000", "Legendary Listener", "Listen for 100,000 minutes", AchievementCategory.TIME, Measure.MINUTES, 100_000),
        // qualified song plays
        d("play-250", "First Discovery", "Play 250 songs", AchievementCategory.PLAYS, Measure.PLAYS, 250),
        d("play-500", "Rising Listener", "Play 500 songs", AchievementCategory.PLAYS, Measure.PLAYS, 500),
        d("play-1000", "Regular Listener", "Play 1,000 songs", AchievementCategory.PLAYS, Measure.PLAYS, 1_000),
        d("play-2500", "Devoted Listener", "Play 2,500 songs", AchievementCategory.PLAYS, Measure.PLAYS, 2_500),
        d("play-5000", "Serious Collector", "Play 5,000 songs", AchievementCategory.PLAYS, Measure.PLAYS, 5_000),
        d("play-10000", "Music Enthusiast", "Play 10,000 songs", AchievementCategory.PLAYS, Measure.PLAYS, 10_000),
        d("play-15000", "Veteran Listener", "Play 15,000 songs", AchievementCategory.PLAYS, Measure.PLAYS, 15_000),
        d("play-20000", "Hall of Plays", "Play 20,000 songs", AchievementCategory.PLAYS, Measure.PLAYS, 20_000),
        // unique artists
        d("art-100", "First Explorer", "Listen to 100 different artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 100),
        d("art-250", "Explorer", "Listen to 250 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 250),
        d("art-500", "Adventurer", "Listen to 500 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 500),
        d("art-1000", "Connoisseur", "Listen to 1,000 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 1_000),
        d("art-1500", "Music Encyclopaedia", "Listen to 1,500 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 1_500),
        d("art-2000", "Legendary Explorer", "Listen to 2,000 artists", AchievementCategory.ARTISTS, Measure.ARTISTS, 2_000),
        // unique songs
        d("trk-100", "Hundred Songs", "Listen to 100 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 100),
        d("trk-500", "Deep Shelves", "Listen to 500 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 500),
        d("trk-1000", "Thousand Songs", "Listen to 1,000 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 1_000),
        d("trk-5000", "Bottomless Crate", "Listen to 5,000 different songs", AchievementCategory.TRACKS, Measure.TRACKS, 5_000),
        // albums
        d("alb-10", "Ten Albums", "Explore 10 different albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 10),
        d("alb-25", "Crate Digger", "Explore 25 albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 25),
        d("alb-50", "Record Shelf", "Explore 50 albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 50),
        d("alb-100", "Hundred Albums", "Explore 100 albums", AchievementCategory.ALBUMS, Measure.ALBUMS, 100),
        // genres
        d("gen-5", "Genre Curious", "Listen to music from 5 genres", AchievementCategory.GENRES, Measure.GENRES, 5),
        d("gen-10", "Genre Explorer", "Listen to music from 10 genres", AchievementCategory.GENRES, Measure.GENRES, 10),
        d("gen-25", "Genre Atlas", "Listen to music from 25 genres", AchievementCategory.GENRES, Measure.GENRES, 25),
        // listening days and streaks
        d("day-7", "A Week of Music", "Listen on 7 different days", AchievementCategory.DAYS, Measure.DAYS, 7),
        d("day-30", "Thirty Days", "Listen on 30 different days", AchievementCategory.DAYS, Measure.DAYS, 30),
        d("day-100", "Hundred Days", "Listen on 100 different days", AchievementCategory.DAYS, Measure.DAYS, 100),
        d("day-365", "Year-Round", "Listen on 365 different days", AchievementCategory.DAYS, Measure.DAYS, 365),
        d("streak-7", "Seven Straight", "Listen on 7 days in a row", AchievementCategory.DAYS, Measure.STREAK, 7),
        d("streak-30", "Unbroken", "Listen on 30 days in a row", AchievementCategory.DAYS, Measure.STREAK, 30),
        d("streak-100", "Hundred in a Row", "Listen on 100 days in a row", AchievementCategory.DAYS, Measure.STREAK, 100),
        // recaps
        d("rec-day", "Dear Diary", "Complete your first daily recap", AchievementCategory.RECAPS, Measure.DAY_RECAP, 1),
        d("rec-week", "First Week Recap", "Complete your first weekly recap", AchievementCategory.RECAPS, Measure.WEEK_RECAP, 1),
        d("rec-month", "First Month Recap", "Complete your first monthly recap", AchievementCategory.RECAPS, Measure.MONTH_RECAP, 1),
        d("rec-year", "First Year Recap", "Complete your first yearly recap", AchievementCategory.RECAPS, Measure.YEAR_RECAP, 1),
        d("rec-compare", "Then and Now", "Complete two yearly recaps to compare", AchievementCategory.RECAPS, Measure.YEAR_COMPARISON, 2),
        // seamless loops
        d("loop-1", "First Loop", "Save your first seamless loop", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 1),
        d("loop-10", "Endless", "Have seamless loops for 10 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 10),
        d("loop-50", "Loop Library", "Have seamless loops for 50 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 50),
        d("loop-100", "Infinite Shelf", "Have seamless loops for 100 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 100),
        d("loop-500", "Ouroboros", "Have seamless loops for 500 songs", AchievementCategory.SEAMLESS, Measure.SEAMLESS_TRACKS, 500),
        d("pass-1000", "Round and Round", "Hear 1,000 seamless loop passes", AchievementCategory.SEAMLESS, Measure.LOOP_PASSES, 1_000),
        // collection
        d("lib-100", "Starter Shelf", "Build a library of 100 songs", AchievementCategory.COLLECTION, Measure.LIBRARY, 100),
        d("lib-500", "Growing Collection", "Build a library of 500 songs", AchievementCategory.COLLECTION, Measure.LIBRARY, 500),
        d("lib-1000", "Thousand-Song Library", "Build a library of 1,000 songs", AchievementCategory.COLLECTION, Measure.LIBRARY, 1_000),
        d("lib-5000", "Archive", "Build a library of 5,000 songs", AchievementCategory.COLLECTION, Measure.LIBRARY, 5_000),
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
        /** Total of a per-day count and the day it first reached n. */
        fun cumulativeCount(perDay: Map<LocalDate, Int>, n: Int): Pair<Int, LocalDate?> {
            var sum = 0; var at: LocalDate? = null
            for ((date, k) in perDay.toSortedMap()) { sum += k; if (at == null && sum >= n) at = date }
            return sum to at
        }
        val (streakNow, streakDates) = streaks(days)
        fun recapDates(kind: Measure): List<LocalDate> {
            // a recap is complete when its period has ended and it contains listening
            if (kind == Measure.DAY_RECAP) return days.map { it.plusDays(1) }.filter { !it.isAfter(inputs.today) }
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
                Measure.DAY_RECAP, Measure.WEEK_RECAP, Measure.MONTH_RECAP, Measure.YEAR_RECAP -> recapDates(def.measure).let { it.size to it.minOrNull() }
                Measure.YEAR_COMPARISON -> recapDates(Measure.YEAR_RECAP).let { it.size to crossedDate(def.target, it) }
                Measure.SEAMLESS_TRACKS -> inputs.seamlessSavedDates.size to crossedDate(def.target, inputs.seamlessSavedDates)
                Measure.PLAYS -> cumulativeCount(inputs.dailyPlays, def.target)
                Measure.LOOP_PASSES -> cumulativeCount(inputs.dailyLoopPasses, def.target)
                Measure.LIBRARY -> inputs.librarySize to (if (inputs.librarySize >= def.target) inputs.today else null)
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
