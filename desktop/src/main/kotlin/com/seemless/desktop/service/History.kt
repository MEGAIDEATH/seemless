package com.seemless.desktop.service

import com.seemless.core.recap.AchievementInputs
import com.seemless.core.recap.AchievementState
import com.seemless.core.recap.Achievements
import com.seemless.core.recap.DayRecapBuilder
import com.seemless.core.recap.DaySummary
import com.seemless.core.recap.FirstHeard
import com.seemless.core.recap.ListenRecord
import com.seemless.core.recap.ListenTracker
import com.seemless.core.recap.PeriodRecap
import com.seemless.core.recap.PeriodRecaps
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.recap.TrackSnapshot
import com.seemless.core.recap.YearComparison
import com.seemless.core.stats.EndReason
import com.seemless.core.text.TextKey
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Timer
import kotlin.concurrent.timer

/** A stored listen (desktop copy of Android's `listens` row). */
data class ListenRow(val id: String, val trackId: Long?, val title: String, val artist: String?, val startedAt: Long, val offset: Int, val listenedMs: Long, val loopPass: Int)

/**
 * Listening history, recaps and achievements on the desktop, with the same shared logic and the
 * same rules as Android: listens are the source of truth, daily recaps are updated incrementally,
 * finished years are archived once, achievements are insert-only.
 */
class History(private val db: Database, private val scrobbles: Scrobbles?, private val clock: () -> Long = System::currentTimeMillis) {
    private val tracker = ListenTracker(clock)
    private val lock = Any()
    private var checkpoint: Timer? = null
    @Volatile var enabled = db.flag("history", true)

    init { recoverOpenListen() }

    private fun recoverOpenListen() {
        synchronized(lock) {
            val json = db.one("SELECT json FROM open_listen WHERE slot = 0") { it.getString(1) } ?: return
            ListenTracker.recover(json)?.let { (r, p) -> persist(r, p) }
            db.update("DELETE FROM open_listen")
        }
    }

    fun onTrackStarted(t: DTrack, playing: Boolean, previousEnd: EndReason) = synchronized(lock) {
        tracker.start(TrackSnapshot(t.id, t.hash ?: TextKey.track(t.artist, t.title), t.title, t.artist, t.album, t.albumArtist, t.genre, t.trackNumber, t.durationMs), playing, previousEnd)?.let { (r, p) -> persist(r, p) }
        scheduleCheckpoint()
        if (playing) scrobbles?.nowPlaying(t)
    }

    fun onPlayingChanged(playing: Boolean) = synchronized(lock) { tracker.onPlayingChanged(playing); saveCheckpoint() }
    fun onLoopPass() = synchronized(lock) { tracker.onLoopPass()?.let { (r, p) -> persist(r, p) } }
    fun onStopped(reason: EndReason) = synchronized(lock) { tracker.close(reason)?.let { (r, p) -> persist(r, p) }; db.update("DELETE FROM open_listen") }

    private fun scheduleCheckpoint() {
        if (checkpoint != null) return
        checkpoint = timer("SeemlessCheckpoint", daemon = true, initialDelay = 15_000, period = 15_000) { synchronized(lock) { saveCheckpoint() } }
    }

    private fun saveCheckpoint() {
        val json = tracker.checkpoint()
        if (json == null || !enabled) db.update("DELETE FROM open_listen")
        else db.update("INSERT OR REPLACE INTO open_listen(slot, json, savedAt) VALUES (0, ?, ?)", json, clock())
    }

    /** Records one listen (also used by tests and imports of history). */
    fun persist(r: ListenRecord, pass: Int, platform: String = platformName()) {
        if (r.skipped) r.localTrackId?.let { db.countSkip(it) }
        if (r.meaningful) r.localTrackId?.let { db.countPlay(it, r.startedAt + r.listenedMs) }
        val track = r.localTrackId?.let { db.track(it) }
        scrobbles?.enqueue(r, track?.trackNumber)
        if (!enabled) return
        val inserted = db.update("INSERT OR IGNORE INTO listens(id, trackId, trackKey, title, artist, album, albumArtist, genre, trackNumber, startedAt, utcOffsetSeconds, localDate, listenedMs, durationMs, completed, skipped, loopPass, platform) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            r.id, r.localTrackId, r.trackKey, r.title, r.artist, r.album, r.albumArtist, r.genre, track?.trackNumber, r.startedAt, r.utcOffsetSeconds,
            r.localDate.toString(), r.listenedMs, r.durationMs, r.completed, r.skipped, pass, platform)
        if (inserted == 0) return
        val f = FirstHeard.of(listOf(r))
        for ((kind, m) in listOf("artist" to f.artists, "track" to f.tracks, "album" to f.albums, "genre" to f.genres)) for ((k, d) in m) {
            db.update("INSERT OR IGNORE INTO first_heard(kind, key, date) VALUES (?,?,?)", kind, k, d.toString())
            db.update("UPDATE first_heard SET date = ? WHERE kind = ? AND key = ? AND date > ?", d.toString(), kind, k, d.toString())
        }
        rebuildDay(r.localDate)
        checkAchievements()
    }

    private fun records(where: String, vararg args: Any?): List<ListenRecord> = db.query(
        "SELECT id, trackKey, title, artist, album, albumArtist, genre, startedAt, utcOffsetSeconds, listenedMs, durationMs, completed, skipped, trackId FROM listens $where", *args) {
        ListenRecord(it.getString(1), it.getString(2), it.getString(3), it.getString(4), it.getString(5), it.getString(6), it.getString(7), it.getLong(8), it.getInt(9),
            it.getLong(10), it.getLong(11), it.getInt(12) == 1, it.getInt(13) == 1, it.getLong(14).takeIf { _ -> !it.wasNull() })
    }

    private fun firstHeard(): FirstHeard {
        val f = FirstHeard()
        db.query("SELECT kind, key, date FROM first_heard") { Triple(it.getString(1), it.getString(2), LocalDate.parse(it.getString(3))) }.forEach { (k, key, d) ->
            when (k) { "artist" -> f.artists[key] = d; "track" -> f.tracks[key] = d; "album" -> f.albums[key] = d; "genre" -> f.genres[key] = d }
        }
        db.query("SELECT DISTINCT localDate FROM listens WHERE listenedMs > 0") { LocalDate.parse(it.getString(1)) }.forEach { f.days += it }
        return f
    }

    private fun rebuildDay(date: LocalDate) {
        val fh = firstHeard()
        val d = DayRecapBuilder.build(date, records("WHERE localDate = ?", date.toString()), fh.artists, fh.tracks)
        db.update("INSERT OR REPLACE INTO daily_recaps(date, json, updatedAt) VALUES (?,?,?)", date.toString(), DayRecapBuilder.toJson(d), clock())
    }

    fun today(): LocalDate = Instant.ofEpochMilli(clock()).atZone(ZoneId.systemDefault()).toLocalDate()

    fun day(date: LocalDate): DaySummary? = db.one("SELECT json FROM daily_recaps WHERE date = ?", date.toString()) { DayRecapBuilder.fromJson(it.getString(1)) }

    fun listensOn(date: LocalDate): List<ListenRow> = db.query("SELECT id, trackId, title, artist, startedAt, utcOffsetSeconds, listenedMs, loopPass FROM listens WHERE localDate = ? ORDER BY startedAt DESC", date.toString()) {
        ListenRow(it.getString(1), it.getLong(2).takeIf { _ -> !it.wasNull() }, it.getString(3), it.getString(4), it.getLong(5), it.getInt(6), it.getLong(7), it.getInt(8))
    }

    fun period(p: RecapPeriod, anyDay: LocalDate): PeriodRecap {
        if (p == RecapPeriod.YEAR) db.one("SELECT json FROM yearly_recaps WHERE year = ?", anyDay.year) { it.getString(1) }?.let { return PeriodRecaps.yearFromJson(it) }
        val (start, end) = PeriodRecaps.range(p, anyDay)
        val prev = PeriodRecaps.previous(p, start)
        val days = db.query("SELECT json FROM daily_recaps WHERE date BETWEEN ? AND ?", prev.toString(), end.toString()) { DayRecapBuilder.fromJson(it.getString(1)) }
        val unlocked = db.query("SELECT id, unlockedDate FROM achievements") { r -> Achievements.ALL.firstOrNull { it.id == r.getString(1) }?.let { it.title to LocalDate.parse(r.getString(2)) } }.filterNotNull()
        return PeriodRecaps.build(p, anyDay, days.filter { it.date >= start }, today(), days.filter { it.date < start }, unlocked)
    }

    fun finalizeCompletedYears() {
        val thisYear = today().year
        for (y in db.query("SELECT DISTINCT substr(date, 1, 4) FROM daily_recaps") { it.getString(1).toInt() }.filter { it < thisYear }) {
            if (db.one("SELECT 1 FROM yearly_recaps WHERE year = ?", y) { 1 } != null) continue
            val r = period(RecapPeriod.YEAR, LocalDate.of(y, 6, 1))
            if (r.hasListening) db.update("INSERT OR IGNORE INTO yearly_recaps(year, json, finalizedAt) VALUES (?,?,?)", y, PeriodRecaps.yearToJson(r), clock())
        }
    }

    fun years(): List<Int> = (db.query("SELECT year FROM yearly_recaps") { it.getInt(1) } + db.query("SELECT DISTINCT substr(date, 1, 4) FROM daily_recaps") { it.getString(1).toInt() }).distinct().sortedDescending()
    fun compare(a: Int, b: Int) = YearComparison(period(RecapPeriod.YEAR, LocalDate.of(a, 6, 1)), period(RecapPeriod.YEAR, LocalDate.of(b, 6, 1)))

    fun achievements(seamlessDates: List<LocalDate> = seamlessSaved()): List<AchievementState> {
        val stored = db.query("SELECT id, unlockedDate FROM achievements") { it.getString(1) to LocalDate.parse(it.getString(2)) }.toMap()
        val daily = db.query("SELECT localDate, SUM(listenedMs) FROM listens GROUP BY localDate") { LocalDate.parse(it.getString(1)) to it.getLong(2) }.toMap()
        val plays = db.query("SELECT localDate, COUNT(*) FROM listens WHERE skipped = 0 AND (completed = 1 OR listenedMs >= " +
            "MIN(30000, CASE WHEN durationMs > 0 THEN durationMs / 2 ELSE 30000 END)) GROUP BY localDate") { LocalDate.parse(it.getString(1)) to it.getInt(2) }.toMap()
        val passes = db.query("SELECT localDate, COUNT(*) FROM listens WHERE loopPass > 0 GROUP BY localDate") { LocalDate.parse(it.getString(1)) to it.getInt(2) }.toMap()
        val library = db.one("SELECT COUNT(*) FROM tracks WHERE available = 1 AND playable = 1") { it.getInt(1) } ?: 0
        return Achievements.evaluate(AchievementInputs(daily, firstHeard(), seamlessDates, today(), plays, passes, library), stored)
    }

    private fun seamlessSaved(): List<LocalDate> = db.query(
        "SELECT MIN(at) FROM (SELECT trackId, analyzedAt AS at FROM loop_analysis WHERE status = 'COMPLETED' AND analyzedAt IS NOT NULL " +
            "UNION ALL SELECT trackId, createdAt AS at FROM loop_selections WHERE valid = 1) GROUP BY trackId") {
        Instant.ofEpochMilli(it.getLong(1)).atZone(ZoneId.systemDefault()).toLocalDate()
    }

    /** Insert-only: an unlock is stored once and never moved. Returns the new unlocks. */
    fun checkAchievements(): List<AchievementState> {
        val before = db.query("SELECT id FROM achievements") { it.getString(1) }.toSet()
        val new = achievements().filter { it.unlocked && it.def.id !in before }
        for (a in new) db.update("INSERT OR IGNORE INTO achievements(id, unlockedDate, unlockedAt) VALUES (?,?,?)", a.def.id, a.unlockedAt.toString(), clock())
        return new
    }

    fun clear(alsoArchives: Boolean) = db.transaction {
        db.exec("DELETE FROM listens", "DELETE FROM open_listen", "DELETE FROM daily_recaps", "DELETE FROM first_heard")
        if (alsoArchives) db.exec("DELETE FROM yearly_recaps", "DELETE FROM achievements")
    }

    fun count(): Int = db.one("SELECT COUNT(*) FROM listens") { it.getInt(1) } ?: 0

    companion object {
        fun platformName(): String = if (System.getProperty("os.name").lowercase().contains("win")) "windows" else "linux"
    }
}
