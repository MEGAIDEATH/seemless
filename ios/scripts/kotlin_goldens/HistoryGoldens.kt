// Generates a deterministic listening history and the Kotlin reference results for it (day recaps,
// period recaps, calendar, achievements, text keys). Output: history.json (input) and
// history_goldens.json. See ios/scripts/make_history_goldens.sh.
import com.seemless.core.recap.*
import com.seemless.core.text.TextKey
import java.io.File
import java.time.LocalDate
import java.time.YearMonth

private var seed = 12345L
private fun rnd(n: Int): Int { seed = (seed * 6364136223846793005L + 1442695040888963407L); return ((seed ushr 33) % n).toInt() }

private fun q(s: String?): String = if (s == null) "null" else "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\u0001", "\\u0001") + "\""

fun main(args: Array<String>) {
    val out = File(args[0])
    val artists = listOf("The Beatles", "Beatles", "Björk", "Bjork feat. Guest", "Daft Punk", "Unknown artist", null, "Nils Frahm", "Aphex Twin", "Röyksopp & Robyn",
        "Artist 10", "Artist 11", "Artist 12")
    val genres = listOf("Rock", "Electronic", "Ambient", null, "Other", "Jazz", "Classical")
    val records = ArrayList<ListenRecord>()
    // ~420 days starting 2025-01-01, with gaps; offsets vary (timezone travel)
    var t = LocalDate.of(2025, 1, 1).atStartOfDay().toEpochSecond(java.time.ZoneOffset.UTC) * 1000
    var n = 0
    for (day in 0 until 430) {
        if (rnd(10) < 2) { t += 86_400_000L; continue }
        val listens = 1 + rnd(14)
        var tt = t + rnd(20) * 3_600_000L
        for (i in 0 until listens) {
            val ai = rnd(artists.size)
            val dur = 60_000L + rnd(300) * 1000L
            val heard = when (rnd(5)) { 0 -> rnd(25) * 1000L; 1 -> dur; else -> rnd(dur.toInt()).toLong() }
            val offset = listOf(0, 3 * 3600, -5 * 3600, 5 * 1800)[rnd(4)]
            val title = "Song ${rnd(60)}"
            val skipped = heard < 20_000 && rnd(2) == 0
            val completed = heard >= dur * 9 / 10
            records += ListenRecord("id-${n++}", TextKey.track(artists[ai], title), title, artists[ai], if (rnd(4) == 0) null else "Album ${rnd(15)}",
                null, genres[rnd(genres.size)], tt, offset, heard, dur, completed, skipped, null)
            tt += heard + rnd(600) * 1000L
        }
        t += 86_400_000L
    }
    // input fixture
    File(out, "history.json").writeText(buildString {
        append("[\n")
        records.forEachIndexed { i, r ->
            append("{\"id\":${q(r.id)},\"trackKey\":${q(r.trackKey)},\"title\":${q(r.title)},\"artist\":${q(r.artist)},\"album\":${q(r.album)},")
            append("\"albumArtist\":null,\"genre\":${q(r.genre)},\"startedAt\":${r.startedAt},\"utcOffsetSeconds\":${r.utcOffsetSeconds},")
            append("\"listenedMs\":${r.listenedMs},\"durationMs\":${r.durationMs},\"completed\":${r.completed},\"skipped\":${r.skipped},\"loopPass\":${if (i % 7 == 0) 1 else 0}}")
            append(if (i < records.size - 1) ",\n" else "\n")
        }
        append("]\n")
    })
    val fh = FirstHeard.of(records)
    val byDay = records.groupBy { it.localDate }
    val summaries = byDay.map { (d, rs) -> DayRecapBuilder.build(d, rs, fh.artists, fh.tracks) }.sortedBy { it.date }
    val today = LocalDate.of(2026, 3, 15)
    val sb = StringBuilder("{\n")
    sb.append("\"recordCount\": ${records.size},\n")
    sb.append("\"meaningful\": ${records.count { it.meaningful }},\n")
    sb.append("\"firstHeard\": {\"artists\": ${fh.artists.size}, \"tracks\": ${fh.tracks.size}, \"albums\": ${fh.albums.size}, \"genres\": ${fh.genres.size}, \"days\": ${fh.days.size}},\n")
    sb.append("\"days\": [\n")
    sb.append(summaries.joinToString(",\n") { d ->
        "{\"date\":\"${d.date}\",\"ms\":${d.listenedMs},\"plays\":${d.plays},\"tracks\":${d.tracks.size},\"artists\":${d.artists.size},\"albums\":${d.albums.size}," +
            "\"genres\":${d.genres.size},\"hourly\":[${d.hourlyMs.joinToString(",")}],\"newArtists\":[${d.newArtists.joinToString(",") { q(it) }}],\"newTracks\":${d.newTracks}}"
    })
    sb.append("\n],\n")
    fun recap(p: RecapPeriod, any: LocalDate): String {
        val (s, _) = PeriodRecaps.range(p, any)
        val prevStart = PeriodRecaps.previous(p, s)
        val r = PeriodRecaps.build(p, any, summaries.filter { it.date >= s }, today, summaries.filter { it.date >= prevStart && it.date < s })
        fun tl(l: List<Tally>) = l.joinToString(",") { "{\"k\":${q(it.key)},\"ms\":${it.ms},\"p\":${it.plays}}" }
        return "{\"period\":\"$p\",\"any\":\"$any\",\"start\":\"${r.start}\",\"end\":\"${r.end}\",\"ms\":${r.listenedMs},\"plays\":${r.plays}," +
            "\"topTracks\":[${tl(r.topTracks)}],\"topArtists\":[${tl(r.topArtists)}],\"topAlbums\":[${tl(r.topAlbums)}],\"topGenres\":[${tl(r.topGenres)}]," +
            "\"unique\":[${r.uniqueTracks},${r.uniqueArtists},${r.uniqueAlbums},${r.uniqueGenres}],\"active\":${r.activeDays}," +
            "\"monthly\":[${r.monthlyMs.joinToString(",")}],\"mostActive\":[${r.mostActiveDays.joinToString(",") { "\"${it.first}\"" }}]," +
            "\"milestones\":[${r.milestones.joinToString(",") { q(it) }}],\"changePercent\":${r.change?.minutesPercent ?: "null"},\"complete\":${r.complete}}"
    }
    val recaps = listOf(
        recap(RecapPeriod.DAY, LocalDate.of(2025, 3, 4)), recap(RecapPeriod.WEEK, LocalDate.of(2025, 3, 4)),
        recap(RecapPeriod.WEEK, LocalDate.of(2025, 12, 31)), recap(RecapPeriod.MONTH, LocalDate.of(2025, 2, 10)),
        recap(RecapPeriod.MONTH, LocalDate.of(2026, 3, 1)), recap(RecapPeriod.YEAR, LocalDate.of(2025, 6, 1)),
    )
    sb.append("\"recaps\": [\n").append(recaps.joinToString(",\n")).append("\n],\n")
    val dailyMs = records.groupBy { it.localDate }.mapValues { e -> e.value.sumOf { it.listenedMs } }
    val cal = ListeningCalendar.month(YearMonth.of(2025, 2), dailyMs)
    sb.append("\"calendar\": {\"active\": ${cal.activeDays}, \"total\": ${cal.totalMs}, \"levels\": [${cal.weeks.flatten().joinToString(",") { it?.level?.toString() ?: "-1" }}]},\n")
    val plays = records.filter { it.meaningful }.groupBy { it.localDate }.mapValues { it.value.size }
    val passes = records.withIndex().filter { it.index % 7 == 0 }.groupBy { it.value.localDate }.mapValues { it.value.size }
    val seamless = listOf(LocalDate.of(2025, 2, 1), LocalDate.of(2025, 5, 9), LocalDate.of(2025, 5, 9))
    val stored = mapOf("day-7" to LocalDate.of(2024, 12, 1))
    val ach = Achievements.evaluate(AchievementInputs(dailyMs, fh, seamless, today, plays, passes, 120), stored)
    sb.append("\"achievements\": [\n").append(ach.joinToString(",\n") { "{\"id\":\"${it.def.id}\",\"progress\":${it.progress},\"unlocked\":${it.unlockedAt?.let { d -> "\"$d\"" } ?: "null"}}" }).append("\n],\n")
    val keys = listOf("The Beatles", "beatles ", "Björk", "Artist feat. Guest", "Artist (feat. X)", "<unknown>", "Unknown Artist", "AC/DC", "Simon & Garfunkel", "Sigur Rós; Other")
    sb.append("\"textKeys\": [").append(keys.joinToString(",") { "[${q(it)},${q(TextKey.artist(it))},${q(TextKey.title(it))}]" }).append("]\n")
    sb.append("}\n")
    File(out, "history_goldens.json").writeText(sb.toString())
}
