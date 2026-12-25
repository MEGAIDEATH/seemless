import XCTest
@testable import SeemlessCore

/// AutoMix analysis, planning and transition rendering against the Kotlin loopengine.
final class AutoMixParityTests: XCTestCase {
    private lazy var golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "dsp_goldens", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func testAnalysisMatchesKotlin() throws {
        for (name, g) in golden["mix"] as! [String: [String: Any]] {
            let url = LoopDetectionParityTests.fixture("\(name).wav")
            let m = try MixAnalyzer.analyze({ try WavSource(url: url) })
            func eq(_ a: Double, _ k: String, _ acc: Double = 1e-6) { XCTAssertEqual(a, g[k] as! Double, accuracy: acc, "\(name).\(k)") }
            eq(m.durationSec, "dur"); eq(m.soundStartSec, "s0"); eq(m.soundEndSec, "s1"); eq(m.bpm, "bpm", 1e-4); eq(m.tempoStability, "stab", 1e-4)
            eq(m.firstBeatSec, "b0", 1e-4); eq(m.downbeatConfidence, "dc", 1e-4); eq(m.keyConfidence, "kc", 1e-4)
            eq(m.introEndSec, "intro", 1e-4); eq(m.outroStartSec, "outro", 1e-4)
            XCTAssertEqual(m.downbeatPhase, g["dp"] as! Int, name); XCTAssertEqual(m.keyRoot, g["key"] as! Int, name); XCTAssertEqual(m.keyMinor, g["minor"] as! Bool, name)
            let e = g["energy"] as! [Double], b = g["bass"] as! [Double]
            XCTAssertEqual(m.barEnergyDb.count, e.count, name)
            for (x, y) in zip(m.barEnergyDb, e) { XCTAssertEqual(x, y, accuracy: 1e-3, name) }
            for (x, y) in zip(m.barBassShare, b) { XCTAssertEqual(x, y, accuracy: 1e-4, name) }
        }
    }

    private func ma(_ bpm: Double, _ key: Int, _ minor: Bool, _ dur: Double, _ outro: Double, _ bass: Double) -> MixAnalysis {
        MixAnalysis(durationSec: dur, soundStartSec: 0.4, soundEndSec: dur - 1, bpm: bpm, tempoStability: 0.9, firstBeatSec: 0.37, downbeatPhase: 1,
                    downbeatConfidence: 0.7, keyRoot: key, keyMinor: minor, keyConfidence: 0.5, barEnergyDb: Array(repeating: -12, count: 80),
                    barBassShare: Array(repeating: bass, count: 80), barMidBusy: Array(repeating: 0.1, count: 80), introEndSec: 8, outroStartSec: outro)
    }

    func testPlannerMatchesKotlin() {
        var cf = MixPreferences(); cf.style = .crossfade; cf.crossfadeSec = 8
        let cases: [(MixAnalysis, MixAnalysis, MixPreferences)] = [
            (ma(124, 0, false, 240, 200, 0.4), ma(126, 7, false, 200, 180, 0.3), MixPreferences()),
            (ma(124, 0, false, 240, 230, 0.1), ma(62.5, 9, true, 200, 180, 0.3), MixPreferences()),
            (ma(124, 0, false, 240, 200, 0.4), ma(140, 3, false, 200, 180, 0.3), MixPreferences()),
            (ma(124, 0, false, 240, 200, 0.4), ma(124, 0, false, 200, 180, 0.3), cf),
        ]
        let kotlinStyle: [MixStyle: String] = [.beatMatched: "BEAT_MATCHED", .crossfade: "CROSSFADE", .none: "NONE"]
        let kotlinBypass: [MixBypass: String] = [.tempoTooFar: "TEMPO_TOO_FAR", .crossfadePreference: "CROSSFADE_PREFERENCE"]
        for ((a, b, pr), g) in zip(cases, golden["plans"] as! [[String: Any]]) {
            let p = MixPlanner.plan(a, b, sameAlbumInOrder: false, prefs: pr)
            XCTAssertEqual(kotlinStyle[p.style], g["style"] as? String)
            XCTAssertEqual(p.bypass.flatMap { kotlinBypass[$0] }, g["bypass"] as? String)
            XCTAssertEqual(p.outStartSec, g["out"] as! Double, accuracy: 1e-9); XCTAssertEqual(p.inStartSec, g["in"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(p.overlapSec, g["overlap"] as! Double, accuracy: 1e-9); XCTAssertEqual(p.stretch, g["stretch"] as! Double, accuracy: 1e-12)
            XCTAssertEqual(p.bassSwap, g["swap"] as! Bool); XCTAssertEqual(p.compatibility, g["compat"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(p.explanation, g["why"] as! String)
        }
        XCTAssertEqual(MixPlanner.plan(cases[0].0, cases[0].1, sameAlbumInOrder: true).bypass, .sameAlbum)
        var off = MixPreferences(); off.enabled = false
        XCTAssertEqual(MixPlanner.plan(cases[0].0, cases[0].1, sameAlbumInOrder: false, prefs: off).style, MixStyle.none)
    }

    func testTransitionRenderMatchesKotlin() throws {
        let g = golden["transition"] as! [String: Any]
        let url = LoopDetectionParityTests.fixture("groove.wav")
        let sa = try WavSource(url: url), sb = try WavSource(url: url)
        try sa.seek(to: 220_500); try sb.seek(to: 44_100)
        let plan = MixPlan(style: .beatMatched, bypass: nil, outStartSec: 10, inStartSec: 2, overlapSec: 4, stretch: 1.03, bassSwap: true, compatibility: 0.8, explanation: "test")
        let tr = MixTransition(readA: { try sa.read(into: $0, maxFrames: $1) }, readB: { try sb.read(into: $0, maxFrames: $1) },
                               channels: sa.channels, sampleRate: sa.sampleRate, plan: plan, gainA: 0.9, gainB: 0.8, beatSec: 0.48)
        var out = [Float](repeating: 0, count: 1000 * sa.channels)
        var total: Int64 = 0, energy = 0.0, check = 0.0
        while true {
            let n = try out.withUnsafeMutableBufferPointer { try tr.render(into: $0.baseAddress!, frames: 1000) }
            if n == 0 { break }
            for i in 0..<(n * sa.channels) { energy += Double(out[i] * out[i]); check += Double(out[i] * Float((Int(total) * sa.channels + i) % 97)) }
            total += Int64(n)
        }
        XCTAssertEqual(total, Int64(g["frames"] as! Int)); XCTAssertEqual(tr.bFrames, Int64(g["bFrames"] as! Int))
        XCTAssertEqual(energy, g["energy"] as! Double, accuracy: 1e-2)
        XCTAssertEqual(check, g["check"] as! Double, accuracy: 0.5)
    }

    func testWsolaAtSpeedOneReproducesInputAndKeepsPitch() throws {
        let rate = 22050
        let sine = (0..<(rate * 2)).map { Float(sin(2 * Double.pi * 440 * Double($0) / Double(rate)) * 0.5) }
        var pos = 0
        let w = Wsola(channels: 1, sampleRate: rate) { dst, k in let n = min(k, sine.count - pos); for i in 0..<n { dst[i] = sine[pos + i] }; pos += n; return n }
        var out = [Float](repeating: 0, count: rate)
        _ = try out.withUnsafeMutableBufferPointer { try w.render(into: $0.baseAddress!, frames: rate, speed: 1) }
        for i in 0..<rate { XCTAssertEqual(out[i], sine[i], accuracy: 1e-4) }
        // at 1.05× the zero-crossing rate (pitch) stays the same
        pos = 0
        let fast = Wsola(channels: 1, sampleRate: rate) { dst, k in let n = min(k, sine.count - pos); for i in 0..<n { dst[i] = sine[pos + i] }; pos += n; return n }
        _ = try out.withUnsafeMutableBufferPointer { try fast.render(into: $0.baseAddress!, frames: rate, speed: 1.05) }
        var crossings = 0
        for i in 1..<rate where (out[i - 1] < 0) != (out[i] < 0) { crossings += 1 }
        XCTAssertEqual(Double(crossings), 880, accuracy: 20)
        XCTAssertEqual(Double(fast.inputPosition), Double(rate) * 1.05, accuracy: 1200)
    }
}
