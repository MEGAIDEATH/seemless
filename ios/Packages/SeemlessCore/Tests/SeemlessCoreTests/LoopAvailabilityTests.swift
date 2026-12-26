import XCTest
@testable import SeemlessCore

final class LoopAvailabilityTests: XCTestCase {
    private func record(_ outcome: LoopAnalysisOutcome, candidates: Int, version: Int = loopAlgorithmVersion) -> AnalysisRecord {
        let cand = LoopCandidate(startFrame: 1_000, endFrame: 500_000, sampleRate: 44_100, score: 0.9,
                                 breakdown: ScoreBreakdown(timbre: 1, harmony: 1, energy: 1, seam: 1, beat: 1, length: 1, penalty: 1),
                                 seamCorrelation: 0.8, crossfadeMs: 50, beats: nil, explanation: "", coverage: 0.4)
        var r = LoopAnalysisResult(outcome: outcome, candidates: Array(repeating: cand, count: candidates), sampleRate: 44_100, channels: 2,
                                   totalFrames: 1_323_000, tempoBpm: nil, tempoConfidence: 0, waveform: [], waveformHopSeconds: 0.05, analysisMillis: 1)
        r.algorithmVersion = version
        return AnalysisRecord(trackId: UUID(), fileSize: 1, result: r)
    }

    func testEveryStateMeansOneThing() {
        typealias L = LoopAvailability
        XCTAssertEqual(L.of(featuresEnabled: true, excluded: false, savedLoops: 0, analysis: nil), .notAnalyzed)
        XCTAssertEqual(L.of(featuresEnabled: true, excluded: false, savedLoops: 0, analysis: record(.found, candidates: 3)), .candidates)
        XCTAssertEqual(L.of(featuresEnabled: true, excluded: false, savedLoops: 0, analysis: record(.noSuitableLoop, candidates: 0)), .noSuitableLoop)
        XCTAssertEqual(L.of(featuresEnabled: true, excluded: false, savedLoops: 2, analysis: record(.noSuitableLoop, candidates: 0)), .savedLoops,
                       "a manual loop on a song the detector could not loop")
        XCTAssertEqual(L.of(featuresEnabled: true, excluded: true, savedLoops: 2, analysis: record(.found, candidates: 1)), .excluded)
        XCTAssertEqual(L.of(featuresEnabled: false, excluded: true, savedLoops: 2, analysis: nil), .featuresDisabled)
        XCTAssertEqual(L.of(featuresEnabled: true, excluded: false, savedLoops: 0, analysis: record(.found, candidates: 2, version: 0)), .notAnalyzed,
                       "a result from an older detector counts as not analysed")
    }

    func testSettingDefaultsOnAndRoundTrips() throws {
        XCTAssertTrue(try JSONDecoder().decode(PlayerSettings.self, from: Data("{}".utf8)).loopFeaturesEnabled)
        var s = PlayerSettings(); s.loopFeaturesEnabled = false
        XCTAssertFalse(try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(s)).loopFeaturesEnabled)
    }

    /// Turning loop features off and excluding a song never deletes saved loops.
    func testSwitchesKeepSavedLoops() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("la-\(UUID().uuidString)")
        let store = try LibraryStore(directory: d)
        let t = Track(fileName: "a.wav", title: "A", durationMs: 30_000, format: "WAV", sampleRate: 44_100, channels: 2, fileSize: 1)
        store.add(t)
        store.saveLoop(SavedLoop(trackId: t.id, startFrame: 10, endFrame: 400_000, sampleRate: 44_100, crossfadeMs: 0, correlation: 1, origin: .manual,
                                 trackTitle: "A", trackArtist: nil), select: true)
        var s = store.settings; s.loopFeaturesEnabled = false; store.settings = s
        store.update(t.id) { $0.unloopable = true }
        try store.save()
        let back = try LibraryStore(directory: d)
        XCTAssertEqual(back.loops(for: t.id).count, 1)
        XCTAssertEqual(back.track(t.id)?.selectedLoopId, back.loops(for: t.id).first?.id)
        XCTAssertFalse(back.settings.loopFeaturesEnabled)
    }
}
