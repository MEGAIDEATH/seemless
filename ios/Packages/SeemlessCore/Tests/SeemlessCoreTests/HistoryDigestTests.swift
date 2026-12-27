import XCTest
@testable import SeemlessCore

/// The pure recap helpers (used by screens that work day summaries out once, off the main thread)
/// give exactly what the store's own methods give.
final class HistoryDigestTests: XCTestCase {
    private func r(_ key: String, artist: String, day: Int, month: Int = 12, ms: Int64 = 180_000) -> ListenRecord {
        ListenRecord(trackKey: key, title: key, artist: artist, album: "Al", albumArtist: nil, genre: "Rock",
                     startedAt: Int64(LocalDate(2026, month, day).epochDay) * 86_400_000 + 3_600_000, utcOffsetSeconds: 0,
                     listenedMs: ms, durationMs: 200_000, completed: true, skipped: false, loopPass: 0, loopId: nil)
    }

    func testPureRecapsMatchTheStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("digest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        let list = [r("a", artist: "X", day: 1, month: 11), r("b", artist: "Y", day: 20), r("a", artist: "X", day: 21),
                    r("c", artist: "Z", day: 22), r("a", artist: "X", day: 22, ms: 40_000)]
        for x in list { store.add(x) }
        let today = LocalDate(2026, 12, 22)
        let days = HistoryStore.daySummaries(store.records)
        XCTAssertEqual(days, store.daySummaries())
        for p in [RecapPeriod.week, .month, .year] {
            let a = store.recap(p, anyDay: today, today: today), b = HistoryStore.recap(p, anyDay: today, today: today, days: days)
            XCTAssertEqual(a, b)
            XCTAssertEqual(a.uniqueArtists, b.uniqueArtists)
            XCTAssertEqual(a.topArtists, b.topArtists)
        }
        let all = store.range(from: nil, to: today, today: today), pure = HistoryStore.range(from: nil, to: today, today: today, days: days)
        XCTAssertEqual(all, pure)
        XCTAssertEqual(pure.plays, 5)
        XCTAssertEqual(pure.uniqueTracks, all.uniqueTracks)
    }
}
