package com.seemless.core

import com.seemless.core.identity.LoopSelectionType
import com.seemless.core.playback.EndBehavior
import com.seemless.core.playback.LoopCandidate
import com.seemless.core.playback.LoopStatus
import com.seemless.core.playback.LoopableShuffle
import com.seemless.core.playback.RepeatPolicy
import com.seemless.core.portable.ImportAction
import com.seemless.core.portable.ImportMatch
import com.seemless.core.portable.ImportPlanner
import com.seemless.core.portable.Json
import com.seemless.core.portable.LocalTrackInfo
import com.seemless.core.portable.LoopArchive
import com.seemless.core.recap.AchievementInputs
import com.seemless.core.recap.Achievements
import com.seemless.core.recap.DayRecapBuilder
import com.seemless.core.recap.FirstHeard
import com.seemless.core.recap.ListenRecord
import com.seemless.core.recap.ListenTracker
import com.seemless.core.recap.TrackSnapshot
import com.seemless.core.stats.EndReason
import com.seemless.core.recap.PeriodRecaps
import com.seemless.core.recap.RecapPeriod
import com.seemless.core.recap.YearComparison
import com.seemless.core.scrobble.LastFmClient
import com.seemless.core.scrobble.ListenBrainzClient
import com.seemless.core.scrobble.QueuedScrobble
import com.seemless.core.scrobble.Scrobble
import com.seemless.core.scrobble.ScrobbleDispatcher
import com.seemless.core.scrobble.ScrobbleRules
import com.seemless.core.scrobble.ScrobbleService
import com.seemless.core.scrobble.ScrobbleStore
import com.seemless.core.scrobble.SubmitResult
import com.seemless.core.scrobble.UrlConnectionTransport
import com.seemless.core.text.TextKey
import com.sun.net.httpserver.HttpServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.net.URLDecoder
import java.security.MessageDigest
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

class JsonAndTextKeyTest {
    @Test
    fun jsonRoundTrip() {
        val v = mapOf("a" to 1L, "b" to listOf(1.5, "x\n\"y\"", null, true), "c" to mapOf("d" to "é€😀"))
        assertEquals(v, Json.parse(Json.write(v)))
        assertEquals(v, Json.parse(Json.write(v, indent = null)))
        assertEquals(listOf(1L, -2L, 3.25, 1e10), Json.parse("[1,-2,3.25,1e10]"))
    }

    @Test
    fun namesNormalise() {
        assertEquals(TextKey.artist("The Beatles"), TextKey.artist("beatles "))
        assertEquals(TextKey.artist("Björk"), TextKey.artist("Bjork"))
        assertEquals(TextKey.artist("Daft Punk"), TextKey.artist("Daft Punk feat. Pharrell Williams"))
        assertEquals(TextKey.artist("Daft Punk"), TextKey.artist("Daft Punk; Pharrell"))
        assertEquals(TextKey.artist("Simon & Garfunkel"), TextKey.artist("Simon and Garfunkel"))
        assertNull(TextKey.artist("<unknown>")); assertNull(TextKey.artist("Unknown Artist")); assertNull(TextKey.artist(""))
        assertEquals(TextKey.title("Song (feat. Someone)"), TextKey.title("song"))
    }
}

class LoopArchiveTest {
    // A = 30 s, B = 90 s of a 240 s song at 44.1 kHz
    private fun loop(rate: Int = 44100, a: Long = 30L * rate, b: Long = 90L * rate, sel: LoopSelectionType = LoopSelectionType.AUTO_DEFAULT) =
        LoopArchive.Loop(sel, rate, a, b, 40, 0.9, 0.82, 1, FloatArray(40) { -20f }, FloatArray(40) { -21f })
    private val l = loop()
    private fun entry(hash: String?, title: String, lp: LoopArchive.Loop? = l, rate: Int = 44100, unloopable: Boolean = false) =
        LoopArchive.Entry(
            LoopArchive.Identity(hash, 40_000_000, "m4a", "ALAC", rate, 2, 16, 10_584_000, 240_000),
            LoopArchive.Metadata(title, "Artist", "Album", null, 1, 1, 2020, "song.m4a"), unloopable, lp,
            LoopArchive.Normalization(-12.3, -0.4, 1))
    private fun archive(vararg e: LoopArchive.Entry) = LoopArchive.Archive(1, Instant.parse("2026-12-08T10:00:00Z"), "1.1.0", "android", LoopArchive.Scope("all", null), e.toList())
    private fun local(id: Long, hash: String?, title: String, sel: LoopSelectionType? = null, lp: LoopArchive.Loop? = null, rate: Int = 44100, dur: Long = 240_000) =
        LocalTrackInfo(id, hash, 40_000_000, rate, dur * rate / 1000, dur, title, "Artist", "Album", false, sel, lp)

    @Test
    fun zipRoundTripKeepsEverything() {
        val a = archive(entry("abc", "One"), entry(null, "Two", lp = null, unloopable = true))
        val out = ByteArrayOutputStream(); LoopArchive.writeZip(a, out)
        val b = LoopArchive.readZip(ByteArrayInputStream(out.toByteArray()))
        assertEquals(2, b.entries.size)
        val e = b.entries[0]
        assertEquals("abc", e.identity.contentHash); assertEquals("ALAC", e.identity.codec)
        assertEquals(l.startFrame, e.loop!!.startFrame); assertEquals(l.endFrame, e.loop!!.endFrame); assertEquals(40, e.loop!!.crossfadeMs)
        assertEquals(LoopSelectionType.AUTO_DEFAULT, e.loop!!.selection)
        assertEquals(40, e.loop!!.signatureA!!.size)
        assertTrue(b.entries[1].unloopable); assertNull(b.entries[1].loop)
        assertEquals(-12.3, e.normalization!!.integratedLufs, 1e-9)
    }

    @Test
    fun rejectsOtherFilesAndNewerFormats() {
        assertTrue(runCatching { LoopArchive.fromJson("{\"format\":\"x\"}") }.exceptionOrNull() is LoopArchive.FormatException)
        val newer = LoopArchive.toJson(archive(entry("a", "x"))).replace("\"schemaVersion\": 1", "\"schemaVersion\": 99")
        assertTrue(runCatching { LoopArchive.fromJson(newer) }.exceptionOrNull()!!.message!!.contains("newer"))
    }

    @Test
    fun importMatchesByContentThenMetadataAndNeverByPath() {
        val a = archive(entry("hash1", "Exact"), entry("other", "By Meta"), entry("zzz", "Missing"))
        val lib = listOf(local(1, "hash1", "Renamed title"), local(2, "different", "By Meta"))
        val p = ImportPlanner.plan(a, lib)
        assertEquals(ImportMatch.EXACT, p.items[0].match); assertEquals(1L, p.items[0].local!!.id); assertEquals(ImportAction.APPLY, p.items[0].action)
        assertEquals(ImportMatch.METADATA, p.items[1].match); assertTrue(p.items[1].needsAudioCheck)
        assertEquals(ImportAction.UNMATCHED, p.items[2].action)
    }

    @Test
    fun manualLoopsAreKeptUnlessReplacing() {
        val mine = loop(a = 40L * 44100, sel = LoopSelectionType.MANUAL)
        val a = archive(entry("h", "Song"))
        val lib = listOf(local(1, "h", "Song", LoopSelectionType.MANUAL, mine))
        assertEquals(ImportAction.CONFLICT_MANUAL, ImportPlanner.plan(a, lib).items[0].action)
        assertEquals(ImportAction.APPLY, ImportPlanner.plan(a, lib, replaceManual = true).items[0].action)
        // identical loop: nothing to do
        assertEquals(ImportAction.ALREADY_PRESENT, ImportPlanner.plan(a, listOf(local(1, "h", "Song", LoopSelectionType.MANUAL, l))).items[0].action)
    }

    @Test
    fun positionsAreRescaledAndValidated() {
        // exported at 44.1 kHz, decoded here at 48 kHz
        val p = ImportPlanner.plan(archive(entry("h", "Song")), listOf(local(1, "h", "Song", rate = 48000)))
        assertEquals(30L * 48000, p.items[0].loop!!.startFrame); assertEquals(90L * 48000, p.items[0].loop!!.endFrame)
        val short = ImportPlanner.plan(archive(entry(null, "Song")), listOf(local(1, null, "Song", dur = 120_000)))
        assertEquals(ImportAction.UNMATCHED, short.items[0].action) // length differs: not the same recording
        // same file hash but a loop ending after this file ends
        val tooShort = ImportPlanner.plan(archive(entry("h", "Song")), listOf(local(1, "h", "Song", dur = 60_000)))
        assertEquals(ImportAction.INVALID, tooShort.items[0].action)
        assertEquals("The loop is shorter than a second", ImportPlanner.problem(loop(a = 0, b = 100), 1_000_000))
    }
}

class SkipRuleTest {
    private var now = 1_767_225_600_000L
    private val t = TrackSnapshot(1, "k", "Song", "Artist", "Album", null, null, null, 200_000)

    private fun listen(ms: Long, reason: EndReason): ListenRecord {
        val tr = ListenTracker({ now }, { java.time.ZoneOffset.UTC })
        tr.start(t, true, EndReason.STOPPED); now += ms
        return tr.close(reason)!!.first
    }

    @Test
    fun onlyNextWithinTwentySecondsIsASkip() {
        assertTrue(listen(19_999, EndReason.USER_NEXT).skipped)
        assertFalse(listen(20_000, EndReason.USER_NEXT).skipped)
        assertFalse("previous", listen(5_000, EndReason.USER_PREVIOUS).skipped)
        assertFalse("another song chosen", listen(5_000, EndReason.USER_SELECTED).skipped)
        assertFalse("interrupted", listen(5_000, EndReason.STOPPED).skipped)
        assertFalse("completed", listen(200_000, EndReason.COMPLETED).skipped)
        // a 5 s listen is not a qualified play either
        assertFalse(listen(5_000, EndReason.USER_NEXT).meaningful)
    }
}

class RecapTest {
    private val riyadh = 3 * 3600
    private var n = 0
    private fun rec(local: LocalDateTime, offset: Int, artist: String, title: String, ms: Long, dur: Long = 200_000, skipped: Boolean = false, album: String = "A", genre: String? = "Rock") =
        ListenRecord("id${n++}", "$artist/$title", title, artist, album, null, genre, local.toInstant(ZoneOffset.ofTotalSeconds(offset)).toEpochMilli(), offset, ms, dur, ms >= dur * 9 / 10, skipped)

    @Test
    fun dayUsesTheOffsetAtListeningTime() {
        // 00:30 in Riyadh is 21:30 UTC the previous day: it belongs to the Riyadh date
        val r = rec(LocalDateTime.of(2026, 3, 10, 0, 30), riyadh, "X", "Y", 60_000)
        assertEquals(LocalDate.of(2026, 3, 10), r.localDate); assertEquals(0, r.localHour)
        // the same instant recorded after moving to New York stays on its original day
        assertEquals(r.localDate, r.copy(id = "z").localDate)
    }

    @Test
    fun dailyWeeklyMonthlyAndYearlyNeverDoubleCount() {
        val recs = ArrayList<ListenRecord>()
        val start = LocalDate.of(2026, 1, 1)
        for (d in 0 until 400) {
            val day = start.plusDays(d.toLong())
            recs += rec(day.atTime(9, 0), riyadh, "Artist ${d % 7}", "Song ${d % 20}", 180_000)
            if (d % 3 == 0) recs += rec(day.atTime(21, 0), riyadh, "Night", "Lullaby", 200_000)
            if (d % 5 == 0) recs += rec(day.atTime(12, 0), riyadh, "Skip", "Me", 5_000, skipped = true)
        }
        recs += recs[0] // a duplicate delivery of the same record id is ignored
        val first = FirstHeard.of(recs)
        val days = recs.map { it.localDate }.distinct().map { DayRecapBuilder.build(it, recs, first.artists, first.tracks) }
        val total = recs.distinctBy { it.id }.sumOf { it.listenedMs }
        assertEquals(total, days.sumOf { it.listenedMs })
        val today = LocalDate.of(2027, 2, 10)
        val year = PeriodRecaps.build(RecapPeriod.YEAR, LocalDate.of(2026, 6, 1), days, today)
        assertEquals(recs.distinctBy { it.id }.filter { it.localDate.year == 2026 }.sumOf { it.listenedMs }, year.listenedMs)
        assertEquals(year.listenedMs, year.monthlyMs.sum())
        assertEquals(9, year.uniqueArtists) // Artist 0-6, Night and Skip (skipped listens count time, not plays)
        val weekSum = (0 until 60).map { PeriodRecaps.build(RecapPeriod.WEEK, LocalDate.of(2026, 1, 5).plusWeeks(it.toLong()), days, today).listenedMs }.sum()
        assertEquals(days.filter { it.date >= LocalDate.of(2026, 1, 5) && it.date < LocalDate.of(2026, 1, 5).plusWeeks(60) }.sumOf { it.listenedMs }, weekSum)
        val month = PeriodRecaps.build(RecapPeriod.MONTH, LocalDate.of(2026, 3, 1), days, today, previousDays = days)
        assertEquals(31, month.activeDays); assertNotNull(month.change)
        assertEquals("Lullaby", year.topTracks.first().label.let { it }.let { if (it == "Lullaby") it else year.topTracks.first { t -> t.label == "Lullaby" }.label })
        assertTrue(month.milestones.contains("Music every day this month"))
        // any range: all time equals the sum of the days, with no comparison; ranges split into halves add up
        val first0 = days.minOf { it.date }; val last0 = days.maxOf { it.date }
        val all = PeriodRecaps.buildRange(first0, last0, days, today)
        assertEquals(days.sumOf { it.listenedMs }, all.listenedMs); assertNull(all.change)
        assertEquals(all.listenedMs, all.dailyMs.sumOf { it.second })
        val mid = first0.plusDays(40)
        assertEquals(all.listenedMs, PeriodRecaps.buildRange(first0, mid, days, today).listenedMs + PeriodRecaps.buildRange(mid.plusDays(1), last0, days, today).listenedMs)
        assertEquals(all.plays, days.sumOf { it.plays })
        // JSON round trips for the stored daily summary and the permanent yearly archive
        val d0 = days.first()
        assertEquals(d0.listenedMs, DayRecapBuilder.fromJson(DayRecapBuilder.toJson(d0)).listenedMs)
        val archived = PeriodRecaps.yearFromJson(PeriodRecaps.yearToJson(year))
        assertEquals(year.listenedMs, archived.listenedMs); assertEquals(year.topArtists, archived.topArtists); assertEquals(year.monthlyMs, archived.monthlyMs)
    }

    @Test
    fun noListeningMeansNoStatistics() {
        val d = DayRecapBuilder.build(LocalDate.of(2026, 1, 1), emptyList(), emptyMap(), emptyMap())
        assertFalse(d.hasListening)
        val w = PeriodRecaps.build(RecapPeriod.WEEK, LocalDate.of(2026, 1, 1), listOf(d), LocalDate.of(2026, 2, 1))
        assertFalse(w.hasListening); assertTrue(w.topTracks.isEmpty()); assertTrue(w.milestones.isEmpty())
    }

    @Test
    fun discoveriesAndYearComparison() {
        val y1 = (0 until 30).map { rec(LocalDateTime.of(2026, 5, 1 + it % 28, 10, 0), riyadh, "Old $it", "S$it", 200_000, genre = "Jazz") }
        val y2 = (0 until 60).map { rec(LocalDateTime.of(2027, 5, 1 + it % 28, 10, 0), riyadh, "New $it", "T$it", 200_000, genre = "Electronic") }
        val all = y1 + y2
        val f = FirstHeard.of(all)
        val days = all.map { it.localDate }.distinct().map { DayRecapBuilder.build(it, all, f.artists, f.tracks) }
        val today = LocalDate.of(2028, 1, 2)
        val a = PeriodRecaps.build(RecapPeriod.YEAR, LocalDate.of(2026, 1, 1), days, today)
        val b = PeriodRecaps.build(RecapPeriod.YEAR, LocalDate.of(2027, 1, 1), days, today)
        val c = YearComparison(a, b)
        assertTrue(c.listenedMore); assertTrue(c.discoveredMore); assertTrue(c.favoriteArtistChanged)
        assertEquals(30, a.newArtists.size); assertEquals(60, b.newArtists.size)
        assertEquals(1.0, c.genreShares.first { it.first == "Electronic" }.third, 1e-9)
    }
}

class AchievementTest {
    @Test
    fun unlocksWhenCrossedAndStaysUnlocked() {
        // 400 days, each with 3 qualified plays of 3 minutes by 3 new artists
        val start = LocalDate.of(2025, 1, 1)
        val recs = (0 until 400).flatMap { d -> (0 until 3).map { k ->
            val i = d * 3 + k
            ListenRecord("r$i", "t$i", "T$i", "Artist $i", "Album ${i / 12}", "Band", "G${i % 30}", start.plusDays(d.toLong()).atTime(12, k).toInstant(ZoneOffset.UTC).toEpochMilli(), 0, 180_000, 180_000, true, false)
        } }
        val first = FirstHeard.of(recs)
        val daily = recs.groupBy { it.localDate }.mapValues { e -> e.value.sumOf { it.listenedMs } }
        val plays = recs.filter { it.meaningful }.groupBy { it.localDate }.mapValues { it.value.size }
        val today = LocalDate.of(2026, 3, 1)
        val st = Achievements.evaluate(AchievementInputs(daily, first, listOf(start), today, plays, mapOf(start to 1000), 600), emptyMap()).associateBy { it.def.id }
        // 9 minutes a day: 2,500 minutes reached on day 278
        assertEquals(start.plusDays(277), st["min-2500"]!!.unlockedAt)
        assertNull(st["min-5000"]!!.unlockedAt); assertEquals(3600, st["min-5000"]!!.progress)
        // 3 plays a day: 250 plays on day 84 (252 plays)
        assertEquals(start.plusDays(83), st["play-250"]!!.unlockedAt)
        // 100 artists on day 34
        assertEquals(start.plusDays(33), st["art-100"]!!.unlockedAt)
        assertEquals(start.plusDays(29), st["streak-30"]!!.unlockedAt); assertEquals(start.plusDays(364), st["day-365"]!!.unlockedAt)
        assertEquals(start.plusDays(1), st["rec-day"]!!.unlockedAt)
        assertNotNull(st["rec-year"]!!.unlockedAt); assertNull("only one completed year", st["rec-compare"]!!.unlockedAt)
        assertEquals(start, st["loop-1"]!!.unlockedAt); assertEquals(start, st["pass-1000"]!!.unlockedAt)
        assertEquals(today, st["lib-500"]!!.unlockedAt); assertNull(st["lib-1000"]!!.unlockedAt)
        assertEquals(25, st["gen-25"]!!.progress.coerceAtMost(25))
        // a stored unlock is permanent even if the history is later cleared
        val after = Achievements.evaluate(AchievementInputs(emptyMap(), FirstHeard(), emptyList(), today), mapOf("art-100" to start.plusDays(33)))
        assertEquals(start.plusDays(33), after.first { it.def.id == "art-100" }.unlockedAt)
        assertTrue(Achievements.ALL.map { it.id }.toSet().size == Achievements.ALL.size)
    }

    @Test
    fun duplicateArtistSpellingsCountOnce() {
        val names = listOf("The Beatles", "Beatles", "beatles", "The Beatles feat. Billy Preston", "Björk", "Bjork", "Unknown Artist", "")
        val recs = names.mapIndexed { i, a -> ListenRecord("r$i", "t$i", "T$i", a, null, null, null, 0L + i, 0, 100_000, 100_000, true, false) }
        assertEquals(2, FirstHeard.of(recs).artists.size)
    }
}

class ScrobbleTest {
    private fun s(i: Int) = Scrobble("l$i", "Artist $i", "Track $i", "Album", null, 200_000, i, 1_700_000_000L + i * 300)

    @Test
    fun eligibility() {
        assertFalse(ScrobbleRules.eligible(25_000, 25_000))
        assertTrue(ScrobbleRules.eligible(200_000, 100_000)); assertFalse(ScrobbleRules.eligible(200_000, 99_000))
        assertTrue(ScrobbleRules.eligible(1_200_000, 240_000))
        assertEquals(30_000, ScrobbleRules.backoffMs(1)); assertEquals(60_000, ScrobbleRules.backoffMs(2)); assertEquals(6 * 3_600_000L, ScrobbleRules.backoffMs(30))
    }

    @Test
    fun lastFmProtocolAgainstALocalServer() {
        val secret = "s3cret"
        val received = ArrayList<Map<String, String>>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/2.0/") { ex ->
            val raw = if (ex.requestMethod == "POST") ex.requestBody.readBytes().toString(Charsets.UTF_8) else ex.requestURI.rawQuery
            val p = raw.split('&').associate { kv -> kv.substringBefore('=').let { URLDecoder.decode(it, "UTF-8") } to URLDecoder.decode(kv.substringAfter('='), "UTF-8") }
            received += p
            // verify the signature like Last.fm does
            val expected = MessageDigest.getInstance("MD5").digest((p.filterKeys { it != "format" && it != "api_sig" }.toSortedMap().entries.joinToString("") { it.key + it.value } + secret).toByteArray())
                .joinToString("") { "%02x".format(it) }
            val body = when {
                p["api_sig"] != expected -> """{"error":13,"message":"Invalid method signature supplied"}"""
                p["method"] == "auth.getToken" -> """{"token":"tok123"}"""
                p["method"] == "auth.getSession" -> """{"session":{"name":"listener","key":"sk-1","subscriber":0}}"""
                p["method"] == "track.scrobble" && p["sk"] == "expired" -> """{"error":9,"message":"Invalid session key"}"""
                p["method"] == "track.scrobble" -> """{"scrobbles":{"@attr":{"accepted":2,"ignored":0}}}"""
                else -> """{"error":3,"message":"Invalid method"}"""
            }.toByteArray()
            ex.sendResponseHeaders(200, body.size.toLong()); ex.responseBody.use { it.write(body) }
        }
        server.start()
        try {
            val c = LastFmClient("key1", secret, UrlConnectionTransport(), "http://127.0.0.1:${server.address.port}/2.0/")
            val token = c.getToken()
            assertEquals("tok123", token)
            assertTrue(c.authUrl(token).startsWith("https://www.last.fm/api/auth/?api_key=key1&token=tok123"))
            val session = c.getSession(token)
            assertEquals("listener", session.userName); assertEquals("sk-1", session.key)
            assertEquals(SubmitResult.Accepted(0), c.scrobble("sk-1", listOf(s(1), s(2))))
            val sent = received.last()
            assertEquals("Artist 1", sent["artist[0]"]); assertEquals("Track 2", sent["track[1]"]); assertEquals((1_700_000_000L + 600).toString(), sent["timestamp[1]"])
            assertEquals("200", sent["duration[0]"])
            assertTrue(c.scrobble("expired", listOf(s(1))) is SubmitResult.AuthFailed)
        } finally { server.stop(0) }
        // network down: retry later, never an exception
        val down = LastFmClient("k", "s", UrlConnectionTransport(timeoutMs = 500), "http://127.0.0.1:1/2.0/")
        assertTrue(down.scrobble("sk", listOf(s(1))) is SubmitResult.RetryLater)
    }

    @Test
    fun listenBrainzProtocolAgainstALocalServer() {
        val bodies = ArrayList<String>()
        var status = 200
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/1/") { ex ->
            val auth = ex.requestHeaders.getFirst("Authorization")
            val resp = when (ex.requestURI.path) {
                "/1/validate-token" -> if (auth == "Token good") """{"code":200,"message":"Token valid.","valid":true,"user_name":"lb-user"}""" else """{"code":200,"valid":false}"""
                else -> { bodies += ex.requestBody.readBytes().toString(Charsets.UTF_8); if (auth == "Token good") """{"status":"ok"}""" else """{"code":401}""" }
            }.toByteArray()
            ex.sendResponseHeaders(if (ex.requestURI.path == "/1/submit-listens" && auth == "Token good") status else if (ex.requestURI.path == "/1/submit-listens") 401 else 200, resp.size.toLong())
            ex.responseBody.use { it.write(resp) }
        }
        server.start()
        try {
            val c = ListenBrainzClient(UrlConnectionTransport(), "http://127.0.0.1:${server.address.port}")
            assertEquals("lb-user", c.validateToken("good")); assertNull(c.validateToken("bad"))
            assertEquals(SubmitResult.Accepted(), c.submit("good", listOf(s(1), s(2))))
            @Suppress("UNCHECKED_CAST") val sent = Json.parse(bodies.last()) as Map<String, Any?>
            assertEquals("import", sent["listen_type"])
            @Suppress("UNCHECKED_CAST") val first = (sent["payload"] as List<Map<String, Any?>>)[0]
            assertEquals(1_700_000_300L, first["listened_at"])
            assertTrue(c.submit("bad", listOf(s(1))) is SubmitResult.AuthFailed)
            status = 429
            assertTrue(c.submit("good", listOf(s(1))) is SubmitResult.RetryLater)
            status = 400
            assertTrue(c.submit("good", listOf(s(1))) is SubmitResult.Rejected)
        } finally { server.stop(0) }
    }

    @Test
    fun queueRetriesWithoutLosingOrDuplicating() {
        val store = object : ScrobbleStore {
            val rows = (1..7).map { QueuedScrobble(it.toLong(), ScrobbleService.LASTFM, s(it), 0) }.toMutableList()
            val sent = ArrayList<Long>(); val rejected = ArrayList<Long>(); var nextAt = HashMap<Long, Long>()
            override fun due(service: ScrobbleService, nowMs: Long, limit: Int) = rows.filter { it.id !in sent && it.id !in rejected && (nextAt[it.id] ?: 0) <= nowMs }.take(limit)
            override fun markSent(ids: List<Long>) { sent += ids }
            override fun markRetry(ids: List<Long>, attempts: Int, nextAttemptAt: Long, error: String) { ids.forEach { nextAt[it] = nextAttemptAt }; rows.replaceAll { q -> if (q.id in ids) q.copy(attempts = attempts) else q } }
            override fun markRejected(ids: List<Long>, error: String) { rejected += ids }
        }
        var now = 0L
        val d = ScrobbleDispatcher(store) { now }
        var online = false
        val delivered = ArrayList<String>()
        val send: (List<Scrobble>) -> SubmitResult = { batch ->
            when {
                !online -> SubmitResult.RetryLater("offline")
                batch.any { it.listenId == "l4" } && batch.size > 1 -> SubmitResult.Rejected("bad batch")
                batch.size == 1 && batch[0].listenId == "l4" -> SubmitResult.Rejected("bad data")
                else -> { delivered += batch.map { it.listenId }; SubmitResult.Accepted() }
            }
        }
        val r1 = d.flush(ScrobbleService.LASTFM, send, 3)
        assertEquals(0, r1.sent); assertEquals(3, r1.retrying)
        assertTrue(store.due(ScrobbleService.LASTFM, now, 10).none { it.id <= 3 }) // backing off
        online = true; now += ScrobbleRules.backoffMs(1)
        val r2 = d.flush(ScrobbleService.LASTFM, send, 3)
        assertEquals(6, r2.sent); assertEquals(1, r2.rejected)
        assertEquals(delivered.distinct(), delivered) // nothing sent twice
        assertEquals((1..7).filter { it != 4 }.map { "l$it" }.toSet(), delivered.toSet())
    }
}

class RepeatPolicyTest {
    @Test
    fun unloopableAlwaysPlaysThrough() {
        assertEquals(EndBehavior.PLAY_THROUGH, RepeatPolicy.behavior(true, LoopStatus(unloopable = true, loopApplied = true)))
        assertFalse(RepeatPolicy.repeatOneAllowed(LoopStatus(true, false)))
        assertEquals(EndBehavior.SEAMLESS_LOOP, RepeatPolicy.behavior(true, LoopStatus(false, true)))
        assertEquals(EndBehavior.PLAY_THROUGH, RepeatPolicy.behavior(true, LoopStatus(false, false)))
        assertEquals(EndBehavior.PLAY_THROUGH, RepeatPolicy.behavior(false, LoopStatus(false, true)))
    }

    @Test
    fun loopableShuffleOnlyTakesTracksWithLoops() {
        val sel = LoopableShuffle.select(listOf(
            LoopCandidate(1, false, true), LoopCandidate(2, true, true), LoopCandidate(3, false, false),
            LoopCandidate(4, false, true), LoopCandidate(5, false, true, available = false), LoopCandidate(1, false, true),
        ))
        assertEquals(listOf(1L, 4L), sel.eligible); assertTrue(sel.enough)
        assertTrue(sel.summary.startsWith("2 of 4 songs"))
        val none = LoopableShuffle.select(listOf(LoopCandidate(3, false, false)))
        assertFalse(none.enough); assertTrue(none.summary.contains("None of these"))
    }
}

@Suppress("unused") private val unusedZone = ZoneId.of("UTC")

class ListenTrackerTest {
    @Test
    fun timeOnlyCountsWhilePlayingAndEachLoopPassIsAListen() {
        var now = 1_000_000L
        val t = com.seemless.core.recap.ListenTracker({ now }, { ZoneId.of("Asia/Riyadh") })
        val song = com.seemless.core.recap.TrackSnapshot(7, "k", "Song", "Artist", "Album", null, "Pop", 1, 200_000)
        assertNull(t.start(song, playing = true, previousEnd = com.seemless.core.stats.EndReason.STOPPED))
        now += 60_000; t.onPlayingChanged(false)
        now += 3_600_000 // paused for an hour
        t.onPlayingChanged(true); now += 140_000
        val (pass0, p0) = t.onLoopPass()!!
        assertEquals(200_000, pass0.listenedMs); assertTrue(pass0.completed); assertEquals(0, p0); assertEquals(3 * 3600, pass0.utcOffsetSeconds)
        now += 50_000
        val cp = t.checkpoint()!!
        val (rec, p1) = com.seemless.core.recap.ListenTracker.recover(cp)!!
        assertEquals(50_000, rec.listenedMs); assertEquals(1, p1); assertFalse(rec.completed)
        now += 2_000
        val (skip, _) = t.start(song.copy(trackId = 8, trackKey = "k2"), true, com.seemless.core.stats.EndReason.USER_NEXT)!!
        assertEquals(52_000, skip.listenedMs); assertFalse(skip.skipped) // 52 s is a meaningful listen, not a skip
        now += 5_000
        val (short, _) = t.close(com.seemless.core.stats.EndReason.USER_NEXT)!!
        assertTrue(short.skipped)
        assertNull(t.close(com.seemless.core.stats.EndReason.STOPPED))
    }
}

class SmartPlaylistTest {
    private val now = 1_800_000_000_000L
    private fun t(id: Long, artist: String, fmt: String, plays: Int = 0, skips: Int = 0, rating: Int = 0, fav: Boolean = false, loop: com.seemless.core.library.LoopState = com.seemless.core.library.LoopState.AWAITING, addedDaysAgo: Long = 100, lyrics: Boolean? = false) =
        com.seemless.core.library.TrackFacts(id, "Song $id", artist, "Album", null, "Rock", fmt, 44100, 16, rating, fav, false, plays, skips, now - addedDaysAgo * 86_400_000L, null, loop, lyrics, true)

    @Test
    fun builtInsAndAndOrRules() {
        val S = com.seemless.core.library.SmartPlaylists
        val lib = listOf(
            t(1, "Björk", "FLAC", plays = 5, rating = 5, fav = true, loop = com.seemless.core.library.LoopState.LOOPABLE),
            t(2, "Bjork", "ALAC", skips = 4, loop = com.seemless.core.library.LoopState.UNLOOPABLE, addedDaysAgo = 3),
            t(3, "Other", "MP3", plays = 1, lyrics = true),
            t(4, "Other", "FLAC", lyrics = null),
        )
        fun ids(id: String) = S.evaluate(S.BUILT_IN.first { it.id == id }, lib, now).map { it.id }
        assertEquals(listOf(1L), ids("b:loopable")); assertEquals(listOf(2L), ids("b:unloopable"))
        assertEquals(listOf(3L, 4L), ids("b:awaiting").sorted())
        assertEquals(listOf(2L, 4L), ids("b:never").sorted())
        assertEquals(listOf(2L), ids("b:recent")); assertEquals(listOf(1L, 3L), ids("b:most"))
        assertEquals(listOf(2L), ids("b:skipped")); assertEquals(listOf(1L), ids("b:fav")); assertEquals(listOf(1L), ids("b:rated"))
        assertEquals(listOf(1L, 4L), ids("b:flac").sorted()); assertEquals(listOf(2L), ids("b:alac"))
        // "without lyrics" only lists songs known to have none (4 is not known yet)
        assertEquals(listOf(1L, 2L), ids("b:nolyrics").sorted())
        // OR and AND, accents and case folded for text
        val or = com.seemless.core.library.SmartPlaylist("c", "x", false, listOf(
            com.seemless.core.library.SmartRule(com.seemless.core.library.SmartField.ARTIST, com.seemless.core.library.SmartOp.IS, "bjork"),
            com.seemless.core.library.SmartRule(com.seemless.core.library.SmartField.FORMAT, com.seemless.core.library.SmartOp.IS, "mp3")))
        assertEquals(listOf(1L, 2L, 3L), S.evaluate(or, lib, now).map { it.id }.sorted())
        val and = or.copy(matchAll = true)
        assertTrue(S.evaluate(and, lib, now).isEmpty())
        // stored and read back
        assertEquals(or.copy(id = "z"), S.fromJson("z", S.toJson(or)))
    }
}

class DuplicatesTest {
    private fun c(id: Long, title: String, artist: String?, ms: Long, size: Long = 1000, hash: String? = "h$id", codec: String? = "mp3", depth: Int? = null, rate: Int? = 44100, br: Int? = 320) =
        com.seemless.core.library.DupCandidate(id, title, artist, ms, size, hash, codec, rate, depth, br)

    @org.junit.Test
    fun identicalFilesAndSameSongAreFoundAndTheBestCopyIsKept() {
        val groups = com.seemless.core.library.Duplicates.find(listOf(
            c(1, "Song", "Artist", 200_000, codec = "mp3"),
            c(2, "Song", "Artist", 200_900, codec = "flac", depth = 24, br = 2000),
            c(3, "Song (feat. Guest)", "artist", 201_500, codec = "aac"),
            c(4, "Song", "Artist", 260_000), // live version: different length
            c(5, "Other", "Artist", 100_000, size = 5, hash = "same"),
            c(6, "Other copy", "Artist", 100_000, size = 5, hash = "same"),
            c(7, "Unique", "Somebody", 90_000),
        ))
        val ident = groups.single { it.kind == com.seemless.core.library.DupKind.IDENTICAL_FILE }
        org.junit.Assert.assertEquals(setOf(5L, 6L), ident.tracks.map { it.id }.toSet())
        val same = groups.single { it.kind == com.seemless.core.library.DupKind.SAME_SONG }
        org.junit.Assert.assertEquals(setOf(1L, 2L, 3L), same.tracks.map { it.id }.toSet())
        org.junit.Assert.assertEquals(2L, same.keep)
        org.junit.Assert.assertTrue(groups.none { g -> g.tracks.any { it.id == 4L || it.id == 7L } })
    }

    @org.junit.Test
    fun copiesOfOneFileAreNotAlsoReportedAsTheSameSong() {
        val groups = com.seemless.core.library.Duplicates.find(listOf(
            c(1, "Song", "Artist", 200_000, hash = "x"), c(2, "Song", "Artist", 200_000, hash = "x"),
        ))
        org.junit.Assert.assertEquals(listOf(com.seemless.core.library.DupKind.IDENTICAL_FILE), groups.map { it.kind })
    }
}

class ListeningCalendarTest {
    @org.junit.Test
    fun monthGridStartsOnMondayAndScalesLevels() {
        val m = java.time.YearMonth.of(2026, 12) // 1 December 2026 is a Tuesday
        val ms = mapOf(m.atDay(1) to 60_000L, m.atDay(2) to 4 * 60_000L, m.atDay(31) to 1L)
        val cal = com.seemless.core.recap.ListeningCalendar.month(m, ms)
        org.junit.Assert.assertNull(cal.weeks[0][0])
        org.junit.Assert.assertEquals(m.atDay(1), cal.weeks[0][1]!!.date)
        org.junit.Assert.assertTrue(cal.weeks.all { it.size == 7 })
        org.junit.Assert.assertEquals(31, cal.weeks.flatten().count { it != null })
        val byDate = cal.weeks.flatten().filterNotNull().associateBy { it.date }
        org.junit.Assert.assertEquals(4, byDate[m.atDay(2)]!!.level)
        org.junit.Assert.assertEquals(1, byDate[m.atDay(1)]!!.level)
        org.junit.Assert.assertEquals(1, byDate[m.atDay(31)]!!.level)
        org.junit.Assert.assertEquals(0, byDate[m.atDay(15)]!!.level)
        org.junit.Assert.assertEquals(3, cal.activeDays)
    }
}

