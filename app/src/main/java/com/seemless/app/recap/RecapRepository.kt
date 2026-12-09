package com.seemless.app.recap

import com.seemless.app.data.db.AchievementEntity
import com.seemless.app.data.db.DailyRecapEntity
import com.seemless.app.data.db.FirstHeardEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.YearlyRecapEntity
import com.seemless.core.recap.AchievementInputs
import com.seemless.core.recap.AchievementState
import com.seemless.core.recap.Achievements
import com.seemless.core.recap.DayRecapBuilder
import com.seemless.core.recap.DaySummary
import com.seemless.core.recap.FirstHeard
import com.seemless.core.recap.ListenRecord
import com.seemless.core.recap.PeriodRecap
import com.seemless.core.recap.PeriodRecaps
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.recap.YearComparison
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * Daily recaps are stored and updated incrementally: a new listen rebuilds only its own day (from
 * that day's listens). Weekly, monthly and yearly recaps are sums of stored days, so opening a recap
 * never re-reads the whole history. A finished year is archived once and never recalculated.
 */
class RecapRepository(private val db: SeemlessDatabase) {
    private val lock = Mutex()
    private val _unlocks = MutableSharedFlow<List<AchievementState>>(extraBufferCapacity = 4)
    /** Achievements unlocked by the latest listens (for a brief, unobtrusive notice). */
    val unlocks: SharedFlow<List<AchievementState>> = _unlocks
    fun observeChanges(): Flow<Long?> = db.recaps().observeLastUpdate()

    fun today(): LocalDate = LocalDate.now(ZoneId.systemDefault())

    suspend fun onListen(r: ListenRecord) = withContext(Dispatchers.IO) {
        lock.withLock {
            ensureBuiltLocked()
            addFirstHeard(r)
            rebuildDayLocked(r.localDate)
        }
        checkAchievements()
    }

    private suspend fun addFirstHeard(r: ListenRecord) {
        val f = FirstHeard.of(listOf(r))
        val rows = buildList {
            f.artists.forEach { (k, d) -> add(FirstHeardEntity("artist", k, d.toString())) }
            f.tracks.forEach { (k, d) -> add(FirstHeardEntity("track", k, d.toString())) }
            f.albums.forEach { (k, d) -> add(FirstHeardEntity("album", k, d.toString())) }
            f.genres.forEach { (k, d) -> add(FirstHeardEntity("genre", k, d.toString())) }
        }
        if (rows.isEmpty()) return
        db.recaps().insertFirstHeard(rows)
        rows.forEach { db.recaps().lowerFirstHeard(it.kind, it.key, it.date) } // a listen recovered late may be earlier
    }

    private suspend fun firstHeard(): FirstHeard {
        val f = FirstHeard()
        for (e in db.recaps().firstHeard()) {
            val d = LocalDate.parse(e.date)
            when (e.kind) { "artist" -> f.artists[e.key] = d; "track" -> f.tracks[e.key] = d; "album" -> f.albums[e.key] = d; "genre" -> f.genres[e.key] = d }
        }
        db.listens().dailyTotals().filter { it.ms > 0 }.forEach { f.days += LocalDate.parse(it.localDate) }
        return f
    }

    private suspend fun rebuildDayLocked(date: LocalDate) {
        val fh = firstHeard()
        val listens = db.listens().onDate(date.toString()).map { it.toRecord() }
        val d = DayRecapBuilder.build(date, listens, fh.artists, fh.tracks)
        db.recaps().upsertDay(DailyRecapEntity(date.toString(), DayRecapBuilder.toJson(d), System.currentTimeMillis()))
    }

    /** After an upgrade (or a cleared derived state) the days are rebuilt once from the listens. */
    private suspend fun ensureBuiltLocked() {
        if (db.recaps().allDays().isNotEmpty() || db.listens().count() == 0) return
        val all = db.listens().all().map { it.toRecord() }
        val f = FirstHeard.of(all)
        val rows = buildList {
            f.artists.forEach { (k, d) -> add(FirstHeardEntity("artist", k, d.toString())) }
            f.tracks.forEach { (k, d) -> add(FirstHeardEntity("track", k, d.toString())) }
            f.albums.forEach { (k, d) -> add(FirstHeardEntity("album", k, d.toString())) }
            f.genres.forEach { (k, d) -> add(FirstHeardEntity("genre", k, d.toString())) }
        }
        db.recaps().insertFirstHeard(rows)
        for ((date, recs) in all.groupBy { it.localDate }) {
            val d = DayRecapBuilder.build(date, recs, f.artists, f.tracks)
            db.recaps().upsertDay(DailyRecapEntity(date.toString(), DayRecapBuilder.toJson(d), System.currentTimeMillis()))
        }
    }

    suspend fun ensureBuilt() = withContext(Dispatchers.IO) { lock.withLock { ensureBuiltLocked() } }

    suspend fun day(date: LocalDate): DaySummary? = withContext(Dispatchers.IO) {
        db.recaps().days(date.toString(), date.toString()).firstOrNull()?.let { DayRecapBuilder.fromJson(it.json) }
    }

    /** Listening time per day of [month], for the calendar. */
    suspend fun calendar(month: java.time.YearMonth): com.seemless.core.recap.CalendarMonth = withContext(Dispatchers.IO) {
        ensureBuilt()
        val ms = db.recaps().days(month.atDay(1).toString(), month.atEndOfMonth().toString())
            .associate { e -> LocalDate.parse(e.date) to DayRecapBuilder.fromJson(e.json).listenedMs }
        com.seemless.core.recap.ListeningCalendar.month(month, ms)
    }

    /** Listens of one day, newest first (for the day's track list). */
    suspend fun listensOn(date: LocalDate) = withContext(Dispatchers.IO) { db.listens().onDate(date.toString()).sortedByDescending { it.startedAt } }

    suspend fun period(period: RecapPeriod, anyDay: LocalDate): PeriodRecap = withContext(Dispatchers.IO) {
        ensureBuilt()
        if (period == RecapPeriod.YEAR) db.recaps().year(anyDay.year)?.let { return@withContext PeriodRecaps.yearFromJson(it.json) }
        val (start, end) = PeriodRecaps.range(period, anyDay)
        val prevStart = PeriodRecaps.previous(period, start)
        val days = db.recaps().days(prevStart.toString(), end.toString()).map { DayRecapBuilder.fromJson(it.json) }
        val unlocked = db.achievements().all().mapNotNull { a -> Achievements.ALL.firstOrNull { it.id == a.id }?.let { it.title to LocalDate.parse(a.unlockedDate) } }
        PeriodRecaps.build(period, anyDay, days.filter { it.date >= start }, today(), days.filter { it.date < start }, unlocked)
    }

    /** Statistics for a range of days (inclusive); a null [start] means from the first day with listening. */
    suspend fun range(start: LocalDate?, end: LocalDate): PeriodRecap = withContext(Dispatchers.IO) {
        ensureBuilt()
        val s = start ?: db.recaps().allDays().minOfOrNull { LocalDate.parse(it.date) } ?: end
        val days = db.recaps().days(s.toString(), end.toString()).map { DayRecapBuilder.fromJson(it.json) }
        PeriodRecaps.buildRange(s, end, days, today())
    }

    /** Archives every finished year that has listening and is not archived yet. */
    suspend fun finalizeCompletedYears() = withContext(Dispatchers.IO) {
        val thisYear = today().year
        val years = db.recaps().allDays().map { LocalDate.parse(it.date).year }.distinct().filter { it < thisYear }
        for (y in years) {
            if (db.recaps().year(y) != null) continue
            val r = period(RecapPeriod.YEAR, LocalDate.of(y, 6, 1))
            if (r.hasListening) db.recaps().insertYear(YearlyRecapEntity(y, PeriodRecaps.yearToJson(r), System.currentTimeMillis()))
        }
    }

    /** Years that can be shown: archived ones plus the current year. */
    suspend fun years(): List<Int> = withContext(Dispatchers.IO) {
        (db.recaps().years().map { it.year } + db.recaps().allDays().map { LocalDate.parse(it.date).year }).distinct().sortedDescending()
    }

    suspend fun compare(a: Int, b: Int): YearComparison =
        YearComparison(period(RecapPeriod.YEAR, LocalDate.of(a, 6, 1)), period(RecapPeriod.YEAR, LocalDate.of(b, 6, 1)))

    // ------------------------------------------------------------------ achievements

    suspend fun achievements(): List<AchievementState> = withContext(Dispatchers.IO) {
        val stored = db.achievements().all().associate { it.id to LocalDate.parse(it.unlockedDate) }
        val daily = db.listens().dailyTotals().associate { LocalDate.parse(it.localDate) to it.ms }
        val zone = ZoneId.systemDefault()
        val seamless = db.loops().seamlessSavedDates().map { Instant.ofEpochMilli(it.at).atZone(zone).toLocalDate() }
        val plays = db.listens().dailyPlays().associate { LocalDate.parse(it.localDate) to it.n }
        val passes = db.listens().dailyLoopPasses().associate { LocalDate.parse(it.localDate) to it.n }
        Achievements.evaluate(AchievementInputs(daily, firstHeard(), seamless, today(), plays, passes, db.tracks().countPlayable()), stored)
    }

    /** Stores new unlocks (insert-only, so an unlock is never duplicated or moved). */
    suspend fun checkAchievements(): List<AchievementState> = withContext(Dispatchers.IO) {
        val before = db.achievements().all().map { it.id }.toSet()
        val now = achievements().filter { it.unlocked && it.def.id !in before }
        for (a in now) db.achievements().unlock(AchievementEntity(a.def.id, a.unlockedAt.toString(), System.currentTimeMillis()))
        if (now.isNotEmpty()) _unlocks.tryEmit(now)
        now
    }

    suspend fun clearDerived(alsoArchives: Boolean) = withContext(Dispatchers.IO) {
        db.recaps().clearDerived(includeYears = alsoArchives)
        if (alsoArchives) db.achievements().clear()
    }
}
