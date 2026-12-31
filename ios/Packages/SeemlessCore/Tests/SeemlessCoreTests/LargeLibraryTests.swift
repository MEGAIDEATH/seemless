import XCTest
@testable import SeemlessCore

/// What was made faster for large libraries still gives the same results.
final class LargeLibraryTests: XCTestCase {
    private func slowly(_ input: [ShuffleItem], _ strength: Float, _ head: ShuffleItem?) -> [ShuffleItem] {
        var pool = input, out: [ShuffleItem] = [], prev = head
        let window = 1 + Int(strength * 8)
        func same(_ a: String?, _ b: String?) -> Bool { a != nil && a?.lowercased() == b?.lowercased() }
        while !pool.isEmpty {
            var pick = 0
            if let p = prev {
                let l = min(window, pool.count)
                pick = (0..<l).first { !same(pool[$0].artist, p.artist) && !same(pool[$0].album, p.album) } ?? (0..<l).first { !same(pool[$0].artist, p.artist) } ?? 0
            }
            let i = pool.remove(at: pick); out.append(i); prev = i
        }
        return out
    }

    func testMixingApartGivesTheSameOrderAsBefore() {
        let items = (0..<600).map { i in ShuffleItem(id: UUID(), artist: "A\((i * 7) % 5)", album: "B\((i * 3) % 11)", skipCount: 0, playCount: 0, lastPlayedAt: nil) }
        for strength: Float in [0.2, 0.5, 1] {
            XCTAssertEqual(ShuffleEngine<SeededShuffleRandom>.diversify(items, strength, items[3]).map(\.id), slowly(items, strength, items[3]).map(\.id))
        }
    }

    private func record(_ id: UUID, _ size: Int64) -> AnalysisRecord {
        AnalysisRecord(trackId: id, fileSize: size, result: LoopAnalysisResult(outcome: .noSuitableLoop, candidates: [], sampleRate: 44_100, channels: 2, totalFrames: 1,
                                                                          tempoBpm: nil, tempoConfidence: 0, waveform: [], waveformHopSeconds: 0.05, analysisMillis: 1))
    }

    func testAnalysesAreFoundAfterEveryKindOfChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try LibraryStore(directory: dir)
        XCTAssertNil(s.analysis(for: UUID()))
        let ids = (0..<4).map { _ in UUID() }
        for id in ids { s.setAnalysis(record(id, 1)) }
        for id in ids { XCTAssertEqual(s.analysis(for: id)?.fileSize, 1) }
        s.setAnalysis(record(ids[1], 2))
        for id in ids { XCTAssertEqual(s.analysis(for: id)?.trackId, id); XCTAssertEqual(s.analysis(for: id)?.fileSize, id == ids[1] ? 2 : 1) }
        s.remove(ids[0], deleteLoops: false)
        s.setAnalysis(record(ids[0], 3))
        for id in ids { XCTAssertEqual(s.analysis(for: id)?.trackId, id) }
        s.replaceSnapshot(LibrarySnapshot())
        XCTAssertNil(s.analysis(for: ids[2]))
    }
}
