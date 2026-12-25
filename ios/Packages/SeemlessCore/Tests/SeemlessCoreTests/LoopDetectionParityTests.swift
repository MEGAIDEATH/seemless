import XCTest
@testable import SeemlessCore

/// The Swift loop detector must find the same loops as the Kotlin original. `goldens.json` was
/// produced by running loopengine's LoopAnalyzer (Kotlin) on the same WAV files
/// (ios/scripts/kotlin_goldens). Frames must match exactly; scores to 1e-6.
final class LoopDetectionParityTests: XCTestCase {
    struct Golden: Decodable {
        struct Cand: Decodable {
            let start: Int64, end: Int64, score: Double, crossfadeMs: Int, correlation: Double, beats: Int?
            let timbre: Double, harmony: Double, energy: Double, seam: Double, beat: Double, length: Double, penalty: Double
        }
        let outcome: String, totalFrames: Int64, sampleRate: Int, tempoBpm: Double?, tempoConfidence: Double
        let waveformCount: Int, waveformSum: Int, candidates: [Cand]
    }

    static func fixture(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
    }

    lazy var goldens: [String: Golden] = {
        let data = try! Data(contentsOf: Self.fixture("goldens.json"))
        return try! JSONDecoder().decode([String: Golden].self, from: data)
    }()

    private func check(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = Self.fixture("\(name).wav")
        let r = try LoopAnalyzer().analyze({ try WavSource(url: url) })
        let g = goldens[name]!
        XCTAssertEqual(r.outcome == .found ? "FOUND" : "NO_SUITABLE_LOOP", g.outcome, "\(name) outcome", file: file, line: line)
        XCTAssertEqual(r.totalFrames, g.totalFrames, file: file, line: line)
        XCTAssertEqual(r.sampleRate, g.sampleRate, file: file, line: line)
        XCTAssertEqual(r.waveform.count, g.waveformCount, file: file, line: line)
        XCTAssertEqual(r.waveform.reduce(0) { $0 + Int($1) }, g.waveformSum, "\(name) waveform", file: file, line: line)
        XCTAssertEqual(r.tempoConfidence, g.tempoConfidence, accuracy: 1e-6, file: file, line: line)
        if let bpm = g.tempoBpm { XCTAssertEqual(r.tempoBpm ?? -1, bpm, accuracy: 1e-6, file: file, line: line) } else { XCTAssertNil(r.tempoBpm, file: file, line: line) }
        XCTAssertEqual(r.candidates.count, g.candidates.count, "\(name) candidate count", file: file, line: line)
        for (c, e) in zip(r.candidates, g.candidates) {
            XCTAssertEqual(c.startFrame, e.start, "\(name) start", file: file, line: line)
            XCTAssertEqual(c.endFrame, e.end, "\(name) end", file: file, line: line)
            XCTAssertEqual(c.score, e.score, accuracy: 1e-6, "\(name) score", file: file, line: line)
            XCTAssertEqual(c.crossfadeMs, e.crossfadeMs, file: file, line: line)
            XCTAssertEqual(c.seamCorrelation, e.correlation, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(c.beats, e.beats, file: file, line: line)
            XCTAssertEqual(c.breakdown.timbre, e.timbre, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(c.breakdown.harmony, e.harmony, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(c.breakdown.energy, e.energy, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(c.breakdown.beat, e.beat, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(c.breakdown.length, e.length, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(c.breakdown.penalty, e.penalty, accuracy: 1e-6, file: file, line: line)
        }
    }

    func testGrooveMatchesKotlin() throws { try check("groove") }
    func testAmbientMatchesKotlin() throws { try check("ambient") }
    func testNoiseHasNoLoopLikeKotlin() throws { try check("noise") }
    func testSilenceGapMatchesKotlin() throws { try check("silence_gap") }

    func testRulesKeptFromAndroid() throws {
        let r = try LoopAnalyzer().analyze({ try WavSource(url: Self.fixture("groove.wav")) })
        XCTAssertLessThanOrEqual(r.candidates.count, 3, "at most three candidates")
        for c in r.candidates {
            XCTAssertGreaterThanOrEqual(Double(c.endFrame - c.startFrame) / Double(c.sampleRate), minLoopSeconds - 0.5, "no suspiciously short loops")
            XCTAssertGreaterThanOrEqual(c.score, 0.55, "minimum score")
        }
        XCTAssertEqual(r.candidates.map(\.score), r.candidates.map(\.score).sorted(by: >), "ranked best first")
    }

    /// The 4-bar phrase starts at 2 s and repeats every 8 s: the best loop must start on a phrase or
    /// bar line and last a whole number of bars (2 s at 120 BPM).
    func testGrooveLoopIsMusicallyAligned() throws {
        let r = try LoopAnalyzer().analyze({ try WavSource(url: Self.fixture("groove.wav")) })
        let best = try XCTUnwrap(r.candidates.first)
        let lenSec = Double(best.endFrame - best.startFrame) / 22050
        XCTAssertEqual((lenSec / 2).rounded() * 2, lenSec, accuracy: 0.05, "whole bars")
        XCTAssertEqual(best.beats.map { $0 % 4 }, 0)
    }

    func testThoroughSearchStillFindsTheLoop() throws {
        let r = try LoopAnalyzer(config: LoopAnalysisConfig(exhaustive: true)).analyze({ try WavSource(url: Self.fixture("groove.wav")) })
        XCTAssertTrue(r.exhaustive)
        XCTAssertEqual(r.outcome, .found)
    }

    func testCancellation() {
        let flag = CancellationFlag()
        flag.cancel()
        XCTAssertThrowsError(try LoopAnalyzer().analyze({ try WavSource(url: Self.fixture("groove.wav")) }, cancel: flag)) {
            XCTAssertTrue($0 is AnalysisCancelledError)
        }
    }

    /// The same music through a lossy codec still yields the loop found in the WAV (within 30 ms).
    func testOggVorbisFindsTheSameLoop() throws {
        let wav = try LoopAnalyzer().analyze({ try WavSource(url: Self.fixture("groove.wav")) })
        let ogg = try LoopAnalyzer().analyze({ try VorbisSource(url: Self.fixture("groove.ogg")) })
        let a = try XCTUnwrap(wav.candidates.first), b = try XCTUnwrap(ogg.candidates.first)
        XCTAssertEqual(Double(a.startFrame), Double(b.startFrame), accuracy: 0.03 * 22050)
        XCTAssertEqual(Double(a.endFrame), Double(b.endFrame), accuracy: 0.03 * 22050)
    }
}
