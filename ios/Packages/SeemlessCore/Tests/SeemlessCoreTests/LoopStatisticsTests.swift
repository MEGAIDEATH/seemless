import XCTest
@testable import SeemlessCore

final class LoopStatisticsTests: XCTestCase {
    private func r(_ key: String, pass: Int, ms: Int64, day: Int, source: String? = nil, loop: UUID? = nil) -> ListenRecord {
        var x = ListenRecord(trackKey: key, title: key.uppercased(), artist: "A", album: nil, albumArtist: nil, genre: nil,
                             startedAt: Int64(LocalDate(2026, 12, day).epochDay) * 86_400_000 + 3_600_000, utcOffsetSeconds: 0,
                             listenedMs: ms, durationMs: 200_000, completed: true, skipped: false, loopPass: pass, loopId: loop)
        x.loopSource = source
        return x
    }

    func testCountsOnlyWhatWasRecorded() {
        let manual = SavedLoop(trackId: UUID(), startFrame: 0, endFrame: 441_000, sampleRate: 44_100, crossfadeMs: 0, correlation: 1, origin: .manual, trackTitle: "a", trackArtist: nil)
        let records = [
            r("a", pass: 0, ms: 60_000, day: 1),                        // first play: not a repetition
            r("a", pass: 1, ms: 10_000, day: 1),                        // older record: source unknown
            r("a", pass: 2, ms: 10_000, day: 1),
            r("b", pass: 1, ms: 5_000, day: 20, source: "detected"),
            r("a", pass: 1, ms: 10_000, day: 21, loop: manual.id),      // source from the saved loop
            r("c", pass: 0, ms: 200_000, day: 21),
        ]
        let s = LoopStatistics.compute(records: records, loops: [manual], today: LocalDate(2026, 12, 21))
        XCTAssertEqual(s.repetitions, 4)
        XCTAssertEqual(s.loopedMs, 35_000)
        XCTAssertEqual(s.songsLooped, 2)
        XCTAssertEqual(s.mostLooped.first?.trackKey, "a"); XCTAssertEqual(s.mostLooped.first?.repetitions, 3)
        XCTAssertEqual(s.recentlyLooped.first?.lastLoopedAt, records[4].startedAt)
        XCTAssertEqual(s.manualRepetitions, 1); XCTAssertEqual(s.detectedRepetitions, 1); XCTAssertEqual(s.unrecordedSourceRepetitions, 2)
        XCTAssertEqual(s.sourceTrackingStarts, LocalDate(2026, 12, 20))
        XCTAssertEqual(s.historyStarts, LocalDate(2026, 12, 1))
        XCTAssertEqual(s.averageRepetitionMs, 8_750)
        XCTAssertEqual(s.daysWithLoops, 3); XCTAssertEqual(s.averageRepetitionsPerDay!, 4.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(s.daily.count, 14); XCTAssertEqual(s.daily.last?.repetitions, 1); XCTAssertEqual(s.daily[s.daily.count - 2].repetitions, 1)
        XCTAssertEqual(s.monthly.last?.repetitions, 4)
        XCTAssertEqual(s.weekly.reduce(0) { $0 + $1.repetitions }, 4)
        XCTAssertEqual(s.savedLoops, 1); XCTAssertEqual(s.averageSavedLoopMs, 10_000)
    }

    func testEmptyHistoryHasNoAverages() {
        let s = LoopStatistics.compute(records: [], loops: [], today: LocalDate(2026, 12, 21))
        XCTAssertEqual(s.repetitions, 0); XCTAssertNil(s.averageRepetitionMs); XCTAssertNil(s.averageRepetitionsPerDay); XCTAssertNil(s.historyStarts)
        XCTAssertTrue(s.mostLooped.isEmpty)
    }
}
