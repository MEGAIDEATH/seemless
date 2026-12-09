package com.seemless.core.recap

import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import com.seemless.core.text.TextKey
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.temporal.IsoFields
import java.time.temporal.TemporalAdjusters
import kotlin.math.min

/**
 * One stretch of listening to one track: the single source of truth for recaps, achievements and
 * scrobbling. Everything else is derived from these records.
 *
 * Time is stored as UTC plus the UTC offset in effect when listening started, so the local day of a
 * listen never moves when the user later changes time zone or the clocks change for daylight saving.
 */
data class ListenRecord(
    /** Random UUID; unique across devices, so merged histories never double count. */
    val id: String,
    /** Location-independent track key (content hash, else normalised artist + title). */
    val trackKey: String,
    val title: String,
    val artist: String?,
    val album: String?,
    val albumArtist: String?,
    val genre: String?,
    val startedAt: Long,
    val utcOffsetSeconds: Int,
    /** Time actually heard: pauses excluded, seeking does not add time. */
    val listenedMs: Long,
    val durationMs: Long,
    val completed: Boolean,
    val skipped: Boolean,
    /** Local library id for artwork (device-specific, may be null). */
    val localTrackId: Long? = null,
) {
    /** A real listen: not skipped, and completed or heard for 30 s / half the track. */
    val meaningful: Boolean get() = !skipped && (completed || listenedMs >= MeaningfulListen.thresholdMs(durationMs))
    val localDate: LocalDate get() = Instant.ofEpochMilli(startedAt).atOffset(ZoneOffset.ofTotalSeconds(utcOffsetSeconds)).toLocalDate()
    val localHour: Int get() = Instant.ofEpochMilli(startedAt).atOffset(ZoneOffset.ofTotalSeconds(utcOffsetSeconds)).hour
    val artistKey: String? get() = TextKey.artist(artist ?: albumArtist)
    val albumKey: String? get() = TextKey.album(albumArtist ?: artist, album)
    val genreKey: String? get() = TextKey.genre(genre)
}

object MeaningfulListen {
    fun thresholdMs(durationMs: Long): Long = if (durationMs > 0) min(30_000L, durationMs / 2) else 30_000L
}

/** Totals for one key (a track, artist, album or genre) within a period. */
data class Tally(val key: String, val label: String, val sub: String?, val ms: Long, val plays: Int, val artTrackId: Long?) {
    operator fun plus(o: Tally) = Tally(key, label, sub ?: o.sub, ms + o.ms, plays + o.plays, artTrackId ?: o.artTrackId)
}

/** The stored daily recap. Weekly, monthly and yearly recaps are sums of these. */
data class DaySummary(
    val date: LocalDate,
    val listenedMs: Long,
    /** Meaningful listens. */
    val plays: Int,
    val tracks: Map<String, Tally>,
    val artists: Map<String, Tally>,
    val albums: Map<String, Tally>,
    val genres: Map<String, Tally>,
    val hourlyMs: LongArray,
    /** Artists (labels) heard for the first time ever on this day. */
    val newArtists: List<String>,
    val newTracks: Int,
) {
    val hasListening: Boolean get() = listenedMs >= 60_000 || plays > 0
}

object DayRecapBuilder {
    /**
     * Builds the summary of [date] from that day's records. [firstHeard] maps artist keys to the
     * date they were first heard (from all history), to find the day's discoveries.
     */
    fun build(date: LocalDate, records: List<ListenRecord>, firstHeardArtist: Map<String, LocalDate>, firstHeardTrack: Map<String, LocalDate>): DaySummary {
        val day = records.filter { it.localDate == date }.distinctBy { it.id }
        val tracks = HashMap<String, Tally>(); val artists = HashMap<String, Tally>(); val albums = HashMap<String, Tally>(); val genres = HashMap<String, Tally>()
        val hourly = LongArray(24)
        var ms = 0L; var plays = 0
        for (r in day) {
            ms += r.listenedMs
            hourly[r.localHour] += r.listenedMs
            val p = if (r.meaningful) 1 else 0
            plays += p
            fun add(m: HashMap<String, Tally>, key: String?, label: String?, sub: String?) {
                if (key == null || label == null) return
                val t = Tally(key, label, sub, r.listenedMs, p, r.localTrackId)
                m[key] = m[key]?.plus(t) ?: t
            }
            add(tracks, r.trackKey, r.title, r.artist)
            add(artists, r.artistKey, r.artist ?: r.albumArtist, null)
            add(albums, r.albumKey, r.album, r.albumArtist ?: r.artist)
            add(genres, r.genreKey, r.genre, null)
        }
        val newArtists = artists.values.filter { firstHeardArtist[it.key] == date }.sortedByDescending { it.ms }.map { it.label }
        val newTracks = tracks.keys.count { firstHeardTrack[it] == date }
        return DaySummary(date, ms, plays, tracks, artists, albums, genres, hourly, newArtists, newTracks)
    }

    fun toJson(d: DaySummary): String = Json.write(linkedMapOf(
        "date" to d.date.toString(), "listenedMs" to d.listenedMs, "plays" to d.plays,
        "tracks" to tallies(d.tracks), "artists" to tallies(d.artists), "albums" to tallies(d.albums), "genres" to tallies(d.genres),
        "hourlyMs" to d.hourlyMs, "newArtists" to d.newArtists, "newTracks" to d.newTracks,
    ), indent = null)

    private fun tallies(m: Map<String, Tally>) = m.values.map { linkedMapOf("k" to it.key, "l" to it.label, "s" to it.sub, "ms" to it.ms, "p" to it.plays, "a" to it.artTrackId) }

    @Suppress("UNCHECKED_CAST")
    fun fromJson(s: String): DaySummary {
        val o = JsonObj(Json.parse(s) as Map<String, Any?>)
        fun t(k: String) = o.objects(k).associate { x -> x.str("k")!! to Tally(x.str("k")!!, x.str("l") ?: "", x.str("s"), x.long("ms") ?: 0, x.int("p") ?: 0, x.long("a")) }
        val h = o.list("hourlyMs").map { (it as Number).toLong() }.toLongArray()
        return DaySummary(LocalDate.parse(o.str("date")), o.long("listenedMs") ?: 0, o.int("plays") ?: 0, t("tracks"), t("artists"), t("albums"), t("genres"),
            if (h.size == 24) h else LongArray(24), o.list("newArtists").map { it.toString() }, o.int("newTracks") ?: 0)
    }
}

enum class RecapPeriod { DAY, WEEK, MONTH, YEAR }

/** A week, month or year, aggregated from daily summaries (each listen belongs to exactly one day). */
data class PeriodRecap(
    val period: RecapPeriod,
    val start: LocalDate,
    /** Inclusive. */
    val end: LocalDate,
    val listenedMs: Long,
    val plays: Int,
    val topTracks: List<Tally>,
    val topArtists: List<Tally>,
    val topAlbums: List<Tally>,
    val topGenres: List<Tally>,
    val uniqueTracks: Int,
    val uniqueArtists: Int,
    val uniqueAlbums: Int,
    val uniqueGenres: Int,
    /** Listening per day of the period, in order. */
    val dailyMs: List<Pair<LocalDate, Long>>,
    /** Listening per month (yearly recaps only), January first. */
    val monthlyMs: List<Long>,
    val hourlyMs: LongArray,
    val activeDays: Int,
    val mostActiveDays: List<Pair<LocalDate, Long>>,
    val newArtists: List<String>,
    val newTracks: Int,
    val milestones: List<String>,
    /** Comparison with the previous period of the same kind (null when it had no listening). */
    val change: PeriodChange?,
    val complete: Boolean,
) {
    val minutes: Long get() = listenedMs / 60_000
    val hasListening: Boolean get() = listenedMs >= 60_000 || plays > 0
}

data class PeriodChange(val minutesBefore: Long, val minutesNow: Long, val artistsBefore: Int, val artistsNow: Int, val topArtistBefore: String?, val topArtistNow: String?) {
    val minutesPercent: Int? get() = if (minutesBefore > 0) (((minutesNow - minutesBefore) * 100.0) / minutesBefore).toInt() else null
}

object PeriodRecaps {
    fun weekOf(d: LocalDate): Pair<LocalDate, LocalDate> { val s = d.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY)); return s to s.plusDays(6) }
    fun monthOf(d: LocalDate): Pair<LocalDate, LocalDate> { val s = d.withDayOfMonth(1); return s to s.plusMonths(1).minusDays(1) }
    fun yearOf(d: LocalDate): Pair<LocalDate, LocalDate> = LocalDate.of(d.year, 1, 1) to LocalDate.of(d.year, 12, 31)

    fun range(period: RecapPeriod, d: LocalDate) = when (period) {
        RecapPeriod.DAY -> d to d
        RecapPeriod.WEEK -> weekOf(d)
        RecapPeriod.MONTH -> monthOf(d)
        RecapPeriod.YEAR -> yearOf(d)
    }

    fun previous(period: RecapPeriod, start: LocalDate): LocalDate = when (period) {
        RecapPeriod.DAY -> start.minusDays(1)
        RecapPeriod.WEEK -> start.minusWeeks(1)
        RecapPeriod.MONTH -> start.minusMonths(1)
        RecapPeriod.YEAR -> start.minusYears(1)
    }

    /**
     * Aggregates [days] (any order, only those inside the period are used) into a recap.
     * [previousDays] are the days of the previous period, for the comparison.
     */
    fun build(period: RecapPeriod, anyDay: LocalDate, days: List<DaySummary>, today: LocalDate, previousDays: List<DaySummary> = emptyList(), unlocked: List<Pair<String, LocalDate>> = emptyList()): PeriodRecap {
        val (start, end) = range(period, anyDay)
        return buildSpan(period, start, end, days, today, previousDays, unlocked)
    }

    /**
     * Any date range (statistics for all time or a custom range): [period] only tells the kind of
     * comparison, which needs [previousDays]; without them there is none.
     */
    fun buildRange(start: LocalDate, end: LocalDate, days: List<DaySummary>, today: LocalDate): PeriodRecap =
        buildSpan(RecapPeriod.MONTH, start, end, days, today, emptyList(), emptyList())

    private fun buildSpan(period: RecapPeriod, start: LocalDate, end: LocalDate, days: List<DaySummary>, today: LocalDate, previousDays: List<DaySummary>, unlocked: List<Pair<String, LocalDate>>): PeriodRecap {
        val inside = days.filter { it.date in start..end }.sortedBy { it.date }
        fun merge(sel: (DaySummary) -> Map<String, Tally>): Map<String, Tally> {
            val m = HashMap<String, Tally>()
            for (d in inside) for ((k, t) in sel(d)) m[k] = m[k]?.plus(t) ?: t
            return m
        }
        val tracks = merge { it.tracks }; val artists = merge { it.artists }; val albums = merge { it.albums }; val genres = merge { it.genres }
        val ms = inside.sumOf { it.listenedMs }
        val hourly = LongArray(24).also { h -> for (d in inside) for (i in 0 until 24) h[i] += d.hourlyMs[i] }
        val byDay = generateSequence(start) { it.plusDays(1) }.takeWhile { !it.isAfter(end) }
            .map { d -> d to (inside.firstOrNull { it.date == d }?.listenedMs ?: 0L) }.toList()
        val monthly = if (period == RecapPeriod.YEAR) (1..12).map { m -> inside.filter { it.date.monthValue == m }.sumOf { it.listenedMs } } else emptyList()
        val active = inside.count { it.hasListening }
        val prev = if (previousDays.any { it.hasListening }) build(period, previous(period, start), previousDays, today) else null
        val topArtist = artists.values.maxByOrNull { it.ms }?.label
        val change = prev?.let { PeriodChange(it.minutes, ms / 60_000, it.uniqueArtists, artists.size, it.topArtists.firstOrNull()?.label, topArtist) }
        val milestones = ArrayList<String>()
        val minutes = ms / 60_000
        for (m in listOf(10_000L, 5_000L, 1_000L, 500L, 100L)) if (minutes >= m) { milestones += "%,d minutes of music".format(m); break }
        if (period == RecapPeriod.WEEK && active == 7) milestones += "Music every day this week"
        if (period == RecapPeriod.MONTH && active >= start.lengthOfMonth()) milestones += "Music every day this month"
        val newArtists = inside.flatMap { it.newArtists }.distinct()
        if (newArtists.size >= 5) milestones += "${newArtists.size} new artists discovered"
        unlocked.filter { it.second in start..end }.forEach { milestones += "Achievement: ${it.first}" }
        fun top(m: Map<String, Tally>, n: Int, byPlays: Boolean) =
            m.values.sortedWith(if (byPlays) compareByDescending<Tally> { it.plays }.thenByDescending { it.ms } else compareByDescending<Tally> { it.ms }.thenByDescending { it.plays }).take(n)
        return PeriodRecap(
            period, start, end, ms, inside.sumOf { it.plays },
            top(tracks, 10, true), top(artists, 10, false), top(albums, 10, false), top(genres, 5, false),
            tracks.size, artists.size, albums.size, genres.size, byDay, monthly, hourly, active,
            byDay.filter { it.second > 0 }.sortedByDescending { it.second }.take(3),
            newArtists, inside.sumOf { it.newTracks }, milestones, change, complete = today.isAfter(end),
        )
    }

    // ------------------------------------------------------------- yearly archive (stored permanently)

    fun yearToJson(r: PeriodRecap): String = Json.write(linkedMapOf(
        "year" to r.start.year, "listenedMs" to r.listenedMs, "plays" to r.plays,
        "topTracks" to r.topTracks.map(::tallyMap), "topArtists" to r.topArtists.map(::tallyMap), "topAlbums" to r.topAlbums.map(::tallyMap), "topGenres" to r.topGenres.map(::tallyMap),
        "uniqueTracks" to r.uniqueTracks, "uniqueArtists" to r.uniqueArtists, "uniqueAlbums" to r.uniqueAlbums, "uniqueGenres" to r.uniqueGenres,
        "monthlyMs" to r.monthlyMs, "hourlyMs" to r.hourlyMs, "activeDays" to r.activeDays,
        "mostActiveDays" to r.mostActiveDays.map { linkedMapOf("date" to it.first.toString(), "ms" to it.second) },
        "newArtists" to r.newArtists, "newTracks" to r.newTracks, "milestones" to r.milestones,
    ), indent = null)

    private fun tallyMap(t: Tally) = linkedMapOf("k" to t.key, "l" to t.label, "s" to t.sub, "ms" to t.ms, "p" to t.plays, "a" to t.artTrackId)

    @Suppress("UNCHECKED_CAST")
    fun yearFromJson(s: String): PeriodRecap {
        val o = JsonObj(Json.parse(s) as Map<String, Any?>)
        val y = o.int("year")!!
        fun t(k: String) = o.objects(k).map { x -> Tally(x.str("k") ?: "", x.str("l") ?: "", x.str("s"), x.long("ms") ?: 0, x.int("p") ?: 0, x.long("a")) }
        val start = LocalDate.of(y, 1, 1)
        val monthly = o.list("monthlyMs").map { (it as Number).toLong() }
        return PeriodRecap(RecapPeriod.YEAR, start, LocalDate.of(y, 12, 31), o.long("listenedMs") ?: 0, o.int("plays") ?: 0,
            t("topTracks"), t("topArtists"), t("topAlbums"), t("topGenres"), o.int("uniqueTracks") ?: 0, o.int("uniqueArtists") ?: 0,
            o.int("uniqueAlbums") ?: 0, o.int("uniqueGenres") ?: 0, emptyList(), monthly, o.list("hourlyMs").map { (it as Number).toLong() }.toLongArray().let { if (it.size == 24) it else LongArray(24) },
            o.int("activeDays") ?: 0, o.objects("mostActiveDays").map { LocalDate.parse(it.str("date")) to (it.long("ms") ?: 0) },
            o.list("newArtists").map { it.toString() }, o.int("newTracks") ?: 0, o.list("milestones").map { it.toString() }, null, complete = true)
    }
}

/** Two yearly recaps side by side. */
data class YearComparison(val a: PeriodRecap, val b: PeriodRecap) {
    val minutesChange: Long get() = b.minutes - a.minutes
    val listenedMore: Boolean get() = b.listenedMs > a.listenedMs
    val discoveredMore: Boolean get() = b.newArtists.size > a.newArtists.size
    val favoriteArtistChanged: Boolean get() = a.topArtists.firstOrNull()?.key != b.topArtists.firstOrNull()?.key
    /** Share of listening time per genre in each year (genres present in either). */
    val genreShares: List<Triple<String, Double, Double>> get() {
        val keys = (a.topGenres + b.topGenres).map { it.key }.distinct()
        fun share(r: PeriodRecap, k: String) = r.topGenres.firstOrNull { it.key == k }?.ms?.toDouble()?.div(r.listenedMs.coerceAtLeast(1)) ?: 0.0
        return keys.map { k -> Triple((a.topGenres + b.topGenres).first { it.key == k }.label, share(a, k), share(b, k)) }
    }
    /** The songs that defined each year: its five most played. */
    val definingSongs: Pair<List<Tally>, List<Tally>> get() = a.topTracks.take(5) to b.topTracks.take(5)
}

/** First time each artist, track, album, genre and day appears in the history (achievements and discoveries). */
class FirstHeard {
    val artists = HashMap<String, LocalDate>()
    val tracks = HashMap<String, LocalDate>()
    val albums = HashMap<String, LocalDate>()
    val genres = HashMap<String, LocalDate>()
    val days = sortedSetOf<LocalDate>()

    /** Only meaningful listens count as discovering something. */
    fun add(r: ListenRecord) {
        if (r.listenedMs > 0) days += r.localDate
        if (!r.meaningful) return
        val d = r.localDate
        fun put(m: HashMap<String, LocalDate>, k: String?) { if (k != null) m.merge(k, d) { a, b -> if (a <= b) a else b } }
        put(artists, r.artistKey); put(tracks, r.trackKey); put(albums, r.albumKey); put(genres, r.genreKey)
    }

    companion object {
        fun of(records: Iterable<ListenRecord>) = FirstHeard().also { f -> records.forEach(f::add) }
    }
}

@Suppress("unused")
private val ISO_WEEK = IsoFields.WEEK_OF_WEEK_BASED_YEAR
