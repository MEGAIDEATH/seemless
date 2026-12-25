import XCTest
@testable import SeemlessCore

/// Recaps, calendar, achievements and text keys against goldens produced by the Kotlin core
/// (ios/scripts/kotlin_goldens/HistoryGoldens.kt) for the same 2,700-listen history.
final class HistoryParityTests: XCTestCase {
    private static func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    private lazy var records: [ListenRecord] = try! JSONDecoder().decode([ListenRecord].self, from: Self.fixture("history"))
    private lazy var golden: [String: Any] = try! JSONSerialization.jsonObject(with: Self.fixture("history_goldens")) as! [String: Any]
    private let today = LocalDate(2026, 3, 15)

    private func summaries() -> [DaySummary] {
        let fh = FirstHeard.of(records)
        return Dictionary(grouping: records, by: \.localDate).map { DayRecapBuilder.build($0.key, records: $0.value, firstHeardArtist: fh.artists, firstHeardTrack: fh.tracks) }
            .sorted { $0.date < $1.date }
    }

    func testLocalDateArithmetic() {
        XCTAssertEqual(LocalDate(1970, 1, 1).epochDay, 0)
        XCTAssertEqual(LocalDate(2025, 3, 4).dayOfWeek, 2) // Tuesday
        XCTAssertEqual(LocalDate(2024, 2, 29).plusYears(1), LocalDate(2025, 2, 28))
        XCTAssertEqual(LocalDate(2025, 1, 31).plusMonths(1), LocalDate(2025, 2, 28))
        XCTAssertEqual(LocalDate(2025, 1, 15).plusMonths(-1), LocalDate(2024, 12, 15))
        XCTAssertEqual(LocalDate(iso: "2026-12-25")?.description, "2026-12-25")
        for d in stride(from: -800_000, to: 800_000, by: 997) { let x = LocalDate(epochDay: d); let c = x.components; XCTAssertEqual(LocalDate(c.year, c.month, c.day), x) }
        // 23:30 UTC on 2025-01-01 is 2025-01-02 at UTC+1
        let ms: Int64 = 1_735_774_200_000
        XCTAssertEqual(LocalDate.of(epochMs: ms, offsetSeconds: 0), LocalDate(2025, 1, 1))
        XCTAssertEqual(LocalDate.of(epochMs: ms, offsetSeconds: 3600), LocalDate(2025, 1, 2))
        XCTAssertEqual(LocalDate.hourOf(epochMs: ms, offsetSeconds: 3600), 0)
    }

    func testTextKeysMatchKotlin() {
        for row in golden["textKeys"] as! [[Any]] {
            let input = row[0] as! String
            XCTAssertEqual(TextKey.artist(input), row[1] as? String, "artist key of \(input)")
            XCTAssertEqual(TextKey.title(input), row[2] as! String, "title key of \(input)")
        }
    }

    func testFirstHeardAndCountsMatchKotlin() {
        XCTAssertEqual(records.count, golden["recordCount"] as! Int)
        XCTAssertEqual(records.filter(\.meaningful).count, golden["meaningful"] as! Int)
        let f = FirstHeard.of(records), g = golden["firstHeard"] as! [String: Int]
        XCTAssertEqual(f.artists.count, g["artists"]); XCTAssertEqual(f.tracks.count, g["tracks"])
        XCTAssertEqual(f.albums.count, g["albums"]); XCTAssertEqual(f.genres.count, g["genres"]); XCTAssertEqual(f.days.count, g["days"])
    }

    func testDaySummariesMatchKotlin() {
        let mine = summaries(), gold = golden["days"] as! [[String: Any]]
        XCTAssertEqual(mine.count, gold.count)
        for (d, g) in zip(mine, gold) {
            XCTAssertEqual(d.date.description, g["date"] as! String)
            XCTAssertEqual(d.listenedMs, Int64(g["ms"] as! Int), "\(d.date)")
            XCTAssertEqual(d.plays, g["plays"] as! Int)
            XCTAssertEqual(d.tracks.count, g["tracks"] as! Int); XCTAssertEqual(d.artists.count, g["artists"] as! Int)
            XCTAssertEqual(d.albums.count, g["albums"] as! Int); XCTAssertEqual(d.genres.count, g["genres"] as! Int)
            XCTAssertEqual(d.hourlyMs, (g["hourly"] as! [Int]).map(Int64.init), "\(d.date)")
            XCTAssertEqual(Set(d.newArtists), Set(g["newArtists"] as! [String]))
            XCTAssertEqual(d.newTracks, g["newTracks"] as! Int)
        }
    }

    /// Ties keep HashMap order in Kotlin, so tied entries are compared as sets (except a tie cut by the top-N limit).
    private func assertTop(_ mine: [Tally], _ gold: [[String: Any]], _ what: String) {
        XCTAssertEqual(mine.map { "\($0.ms)/\($0.plays)" }, gold.map { "\($0["ms"] as! Int)/\($0["p"] as! Int)" }, what)
        guard mine.count == gold.count, let last = gold.last else { return }
        let lastSig = "\(last["ms"] as! Int)/\(last["p"] as! Int)"
        var groupsMine: [String: Set<String>] = [:], groupsGold: [String: Set<String>] = [:]
        for t in mine { groupsMine["\(t.ms)/\(t.plays)", default: []].insert(t.key) }
        for t in gold { groupsGold["\(t["ms"] as! Int)/\(t["p"] as! Int)", default: []].insert(t["k"] as! String) }
        for (sig, keys) in groupsGold where sig != lastSig { XCTAssertEqual(groupsMine[sig], keys, "\(what) \(sig)") }
    }

    func testPeriodRecapsMatchKotlin() {
        let days = summaries()
        for g in golden["recaps"] as! [[String: Any]] {
            let period = RecapPeriod(rawValue: (g["period"] as! String).lowercased())!
            let any = LocalDate(iso: g["any"] as! String)!
            let (s, _) = PeriodRecaps.range(period, any)
            let prevStart = PeriodRecaps.previous(period, s)
            let r = PeriodRecaps.build(period, anyDay: any, days: days.filter { $0.date >= s }, today: today,
                                       previousDays: days.filter { $0.date >= prevStart && $0.date < s })
            let tag = "\(period) \(any)"
            XCTAssertEqual(r.start.description, g["start"] as! String, tag); XCTAssertEqual(r.end.description, g["end"] as! String, tag)
            XCTAssertEqual(r.listenedMs, Int64(g["ms"] as! Int), tag); XCTAssertEqual(r.plays, g["plays"] as! Int, tag)
            assertTop(r.topTracks, g["topTracks"] as! [[String: Any]], "\(tag) tracks")
            assertTop(r.topArtists, g["topArtists"] as! [[String: Any]], "\(tag) artists")
            assertTop(r.topAlbums, g["topAlbums"] as! [[String: Any]], "\(tag) albums")
            assertTop(r.topGenres, g["topGenres"] as! [[String: Any]], "\(tag) genres")
            XCTAssertEqual([r.uniqueTracks, r.uniqueArtists, r.uniqueAlbums, r.uniqueGenres], g["unique"] as! [Int], tag)
            XCTAssertEqual(r.activeDays, g["active"] as! Int, tag)
            XCTAssertEqual(r.monthlyMs, (g["monthly"] as! [Int]).map(Int64.init), tag)
            XCTAssertEqual(r.mostActiveDays.count, (g["mostActive"] as! [String]).count, tag)
            XCTAssertEqual(r.milestones, g["milestones"] as! [String], tag)
            XCTAssertEqual(r.change?.minutesPercent, g["changePercent"] as? Int, tag)
            XCTAssertEqual(r.complete, g["complete"] as! Bool, tag)
        }
    }

    func testCalendarMatchesKotlin() {
        var daily: [LocalDate: Int64] = [:]
        for r in records { daily[r.localDate, default: 0] += r.listenedMs }
        let c = ListeningCalendar.month(year: 2025, month: 2, listenedMs: daily), g = golden["calendar"] as! [String: Any]
        XCTAssertEqual(c.activeDays, g["active"] as! Int)
        XCTAssertEqual(c.totalMs, Int64(g["total"] as! Int))
        XCTAssertEqual(c.weeks.flatMap { $0 }.map { $0?.level ?? -1 }, g["levels"] as! [Int])
    }

    func testAchievementsMatchKotlin() {
        let seamless = [LocalDate(2025, 2, 1), LocalDate(2025, 5, 9), LocalDate(2025, 5, 9)]
        var inputs = AchievementInputs.from(records: records, seamlessSavedDates: seamless, today: today, librarySize: 120)
        // the Kotlin fixture marks every 7th record as a loop pass; from() counts loopPass > 0 the same way
        XCTAssertEqual(inputs.dailyLoopPasses.values.reduce(0, +), (records.count + 6) / 7)
        inputs.firstHeard = FirstHeard.of(records)
        let states = Achievements.evaluate(inputs, stored: ["day-7": LocalDate(2024, 12, 1)])
        let gold = golden["achievements"] as! [[String: Any]]
        XCTAssertEqual(states.count, 54); XCTAssertEqual(states.count, gold.count)
        for (s, g) in zip(states, gold) {
            XCTAssertEqual(s.def.id, g["id"] as! String)
            XCTAssertEqual(s.progress, g["progress"] as! Int, s.def.id)
            XCTAssertEqual(s.unlockedAt?.description, g["unlocked"] as? String, s.def.id)
        }
        XCTAssertEqual(Set(Achievements.all.map(\.id)).count, 54, "ids are unique")
    }

    func testStoredUnlockNeverMovesAndNewUnlocksAreInsertOnly() {
        let r = ListenRecord(trackKey: "a\u{1}b", title: "b", artist: "a", album: nil, albumArtist: nil, genre: nil,
                             startedAt: 1_735_689_600_000, utcOffsetSeconds: 0, listenedMs: 120_000, durationMs: 180_000, completed: false, skipped: false, loopPass: 0)
        let inputs = AchievementInputs.from(records: [r], seamlessSavedDates: [LocalDate(2025, 1, 1)], today: LocalDate(2025, 1, 3), librarySize: 1)
        let first = Achievements.evaluate(inputs, stored: [:])
        let new = Achievements.newUnlocks(first, stored: [:])
        XCTAssertEqual(Set(new.map(\.def.id)), ["loop-1", "rec-day"])
        let stored = Dictionary(uniqueKeysWithValues: new.map { ($0.def.id, $0.unlockedAt!) })
        XCTAssertTrue(Achievements.newUnlocks(Achievements.evaluate(inputs, stored: stored), stored: stored).isEmpty)
        // even if the loop is later removed, the stored unlock stays
        let after = Achievements.evaluate(AchievementInputs.from(records: [r], seamlessSavedDates: [], today: LocalDate(2025, 1, 3), librarySize: 1), stored: stored)
        XCTAssertEqual(after.first { $0.def.id == "loop-1" }?.unlockedAt, LocalDate(2025, 1, 1))
    }
}

/// Port of ListenTracker semantics (the Android tests in core/src/test cover the same rules).
final class ListenTrackerTests: XCTestCase {
    private var now: Int64 = 1_700_000_000_000
    private lazy var tracker = ListenTracker(clock: { [unowned self] in self.now }, offset: { _ in 0 })
    private let song = TrackSnapshot(trackId: UUID(), trackKey: "k", title: "T", artist: "A", album: nil, albumArtist: nil, genre: nil, trackNumber: nil, durationMs: 200_000)

    func testOnlyPlayingTimeCounts() {
        tracker.start(song, playing: true, previousEnd: .stopped)
        now += 30_000; tracker.onPlayingChanged(false)
        now += 600_000; tracker.onPlayingChanged(true)
        now += 10_000
        let r = tracker.close(.stopped)!
        XCTAssertEqual(r.listenedMs, 40_000); XCTAssertFalse(r.skipped); XCTAssertFalse(r.completed)
        XCTAssertTrue(r.meaningful)
    }

    func testSkipOnlyForEarlyNext() {
        tracker.start(song, playing: true, previousEnd: .stopped)
        now += 10_000
        let skipped = tracker.start(song, playing: true, previousEnd: .userNext)!
        XCTAssertTrue(skipped.skipped)
        now += 10_000
        XCTAssertFalse(tracker.start(song, playing: true, previousEnd: .userPrevious)!.skipped)
        now += 25_000
        XCTAssertFalse(tracker.close(.userNext)!.skipped, "past 20 s is not a skip")
    }

    func testCompletionAt90Percent() {
        tracker.start(song, playing: true, previousEnd: .stopped)
        now += 180_000
        XCTAssertTrue(tracker.close(.userNext)!.completed)
    }

    func testEachLoopPassIsOneListenAndNeverDoubleCounted() {
        tracker.start(song, playing: true, previousEnd: .stopped)
        now += 16_000
        let pass0 = tracker.onLoopPass()!
        now += 16_000
        let pass1 = tracker.onLoopPass()!
        now += 5_000
        let last = tracker.close(.userNext)!
        XCTAssertEqual([pass0.loopPass, pass1.loopPass, last.loopPass], [0, 1, 2])
        XCTAssertEqual(pass0.listenedMs + pass1.listenedMs + last.listenedMs, 37_000)
        XCTAssertTrue(pass0.completed); XCTAssertFalse(last.skipped, "a later loop pass is never a skip")
        XCTAssertEqual(Set([pass0.id, pass1.id, last.id]).count, 3)
        XCTAssertNil(tracker.close(.stopped), "closing twice produces nothing")
    }

    func testNothingHeardProducesNoRecord() {
        tracker.start(song, playing: false, previousEnd: .stopped)
        now += 50_000
        XCTAssertNil(tracker.close(.stopped))
    }

    func testCheckpointRecovery() throws {
        tracker.start(song, playing: true, previousEnd: .stopped)
        now += 42_000
        let c = try XCTUnwrap(tracker.checkpoint())
        let data = try JSONEncoder().encode(c)
        let back = try JSONDecoder().decode(ListenTracker.Checkpoint.self, from: data)
        let r = try XCTUnwrap(ListenTracker.recover(back))
        XCTAssertEqual(r.listenedMs, 42_000); XCTAssertEqual(r.id, c.id); XCTAssertFalse(r.skipped)
    }
}

final class ListeningPatternTests: XCTestCase {
    func testColdStartThenMorningHabit() {
        let a = ListeningPatternAnalyzer()
        let now: Int64 = 1_766_000_000_000
        XCTAssertEqual(a.analyze([], now: now), .insufficientData(meaningfulListens: 0, needed: 20, progress: 0))
        let morning = (0..<4).map { _ in UUID() }, evening = (0..<4).map { _ in UUID() }
        var h: [HistoryEntry] = []
        for day in 0..<6 {
            let dayStart = now - Int64(day + 1) * 86_400_000 - (now % 86_400_000)
            for id in morning { h.append(HistoryEntry(trackId: id, timestamp: dayStart + 8 * 3_600_000, offsetSeconds: 0, listenedMs: 200_000, completed: true, skipped: false)) }
            for id in evening { h.append(HistoryEntry(trackId: id, timestamp: dayStart + 19 * 3_600_000, offsetSeconds: 0, listenedMs: 200_000, completed: true, skipped: false)) }
        }
        guard case .ready(let sections) = a.analyze(h, now: now) else { return XCTFail("enough history") }
        let m = sections.first { $0.key == "part:morning" }
        XCTAssertEqual(Set(m?.trackIds ?? []), Set(morning))
        XCTAssertEqual(m?.title, "Your Morning Music")
        XCTAssertEqual(Set(sections.first { $0.key == "part:evening" }?.trackIds ?? []), Set(evening))
    }
}
