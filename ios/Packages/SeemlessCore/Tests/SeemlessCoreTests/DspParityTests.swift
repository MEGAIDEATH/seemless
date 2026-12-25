import XCTest
@testable import SeemlessCore

/// Loudness, equalizer and spectrum against the Kotlin loopengine (dsp_goldens.json).
final class DspParityTests: XCTestCase {
    private lazy var golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "dsp_goldens", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func testLoudnessMatchesKotlin() throws {
        let gold = golden["loudness"] as! [String: [String: Any]]
        for (name, g) in gold {
            let r = try LoudnessMeter.measure(WavSource(url: LoopDetectionParityTests.fixture("\(name).wav")))
            XCTAssertEqual(r.integratedLufs, g["lufs"] as! Double, accuracy: 1e-6, name)
            XCTAssertEqual(r.truePeakDb, g["tp"] as! Double, accuracy: 1e-6, name)
            XCTAssertEqual(r.samplePeakDb, g["sp"] as! Double, accuracy: 1e-6, name)
            XCTAssertEqual(r.measuredSeconds, g["sec"] as! Double, accuracy: 1e-9, name)
            let d = LoudnessNormalization.decide(r, targetLufs: -18, manualDb: 0)
            XCTAssertEqual(d.appliedDb, g["gain"] as! Double, accuracy: 1e-6, name)
            XCTAssertEqual(d.peakLimited, g["limited"] as! Bool, name)
        }
    }

    func testGainNeverPushesTruePeakOverCeiling() {
        let quietPeaky = LoudnessResult(integratedLufs: -30, truePeakDb: -3, samplePeakDb: -3, sampleRate: 44100, channels: 2, measuredSeconds: 10)
        let d = LoudnessNormalization.decide(quietPeaky, targetLufs: -14, manualDb: 6)
        XCTAssertEqual(d.appliedDb, 2, accuracy: 1e-12); XCTAssertTrue(d.peakLimited)
        XCTAssertEqual(LoudnessNormalization.decide(nil, targetLufs: -18, manualDb: 0).appliedDb, 0)
        let silent = LoudnessResult(integratedLufs: -120, truePeakDb: -200, samplePeakDb: -200, sampleRate: 44100, channels: 2, measuredSeconds: 1)
        XCTAssertEqual(LoudnessNormalization.decide(silent, targetLufs: -18, manualDb: 0).appliedDb, 0)
        // album gain: same gain for each track; ReplayGain without a peak never boosts past 0 dB headroom
        let a = LoudnessResult(integratedLufs: -20, truePeakDb: -6, samplePeakDb: -6, sampleRate: 44100, channels: 2, measuredSeconds: 0)
        let b = LoudnessResult(integratedLufs: -10, truePeakDb: -1.5, samplePeakDb: -2, sampleRate: 44100, channels: 2, measuredSeconds: 0)
        let album = LoudnessNormalization.album([(a, 100), (b, 100)])!
        XCTAssertEqual(album.integratedLufs, 10 * log10((pow(10, -2) + pow(10, -1)) / 2), accuracy: 1e-9); XCTAssertEqual(album.truePeakDb, -1.5)
        XCTAssertEqual(LoudnessNormalization.gainDb(LoudnessNormalization.fromReplayGain(gainDb: 6, peakLinear: nil)), 0, accuracy: 1e-12)
    }

    func testEqualizerMatchesKotlin() {
        for g in golden["eq"] as! [[String: Any]] {
            let name = g["name"] as! String
            let p = EqProfile.presets.first { $0.name == name }!
            let eq = GraphicEqualizer(sampleRate: 44100, channels: 2); eq.setProfile(p)
            let resp = [31.0, 100, 1000, 5000, 16000].map { eq.responseDb($0) }
            for (x, y) in zip(resp, g["resp"] as! [Double]) { XCTAssertEqual(x, y, accuracy: 1e-9, name) }
            var buf = (0..<1024).map { i -> Float in i / 2 == 3 ? 0.5 : Float(sin(Double(i) * 0.01) * 0.1) }
            buf.withUnsafeMutableBufferPointer { b in eq.process(b.baseAddress!, frames: 256); eq.process(b.baseAddress! + 512, frames: 256) }
            XCTAssertEqual(buf.reduce(0.0) { $0 + Double($1 * $1) }, g["energy"] as! Double, accuracy: 1e-4, name)
            XCTAssertEqual(Double(buf[200]), g["s100"] as! Double, accuracy: 1e-6, name)
            XCTAssertEqual(Double(buf[700]), g["s700"] as! Double, accuracy: 1e-6, name)
        }
    }

    func testClippingProtectionAndFlatBypass() {
        let boost = EqProfile.presets.first { $0.name == "Bass Boost" }!
        XCTAssertEqual(boost.effectivePreampDb, -6)
        let eq = GraphicEqualizer(sampleRate: 44100, channels: 1); eq.setProfile(boost)
        for hz in stride(from: 20.0, to: 20_000, by: 37) { XCTAssertLessThanOrEqual(eq.responseDb(hz), 1.5, "headroom keeps the boost near unity (only band overlap adds)") }
        let off = GraphicEqualizer(sampleRate: 44100, channels: 1)
        var x: [Float] = [0.3, -0.2, 0.1]
        x.withUnsafeMutableBufferPointer { off.process($0.baseAddress!, frames: 3) }
        XCTAssertEqual(x, [0.3, -0.2, 0.1], "no profile: untouched")
    }

    func testEqStateCarriesAcrossBuffersSoLoopJumpsStaySeamless() {
        let p = EqProfile.presets.first { $0.name == "Rock" }!
        let one = GraphicEqualizer(sampleRate: 48000, channels: 2), split = GraphicEqualizer(sampleRate: 48000, channels: 2)
        one.setProfile(p); split.setProfile(p)
        var zero: [Float] = [0, 0] // settles the preamp ramp on both
        zero.withUnsafeMutableBufferPointer { one.process($0.baseAddress!, frames: 1) }
        zero.withUnsafeMutableBufferPointer { split.process($0.baseAddress!, frames: 1) }
        let src = (0..<4000).map { Float(sin(Double($0) * 0.037) * 0.4) }
        var a = src, b = src
        a.withUnsafeMutableBufferPointer { one.process($0.baseAddress!, frames: 2000) }
        b.withUnsafeMutableBufferPointer { ptr in
            var f = 0
            for chunk in [7, 300, 1, 1024, 668] { split.process(ptr.baseAddress! + f * 2, frames: chunk); f += chunk }
        }
        for i in 0..<4000 { XCTAssertEqual(a[i], b[i], accuracy: 1e-6) }
    }

    func testSpectrumMatchesKotlin() {
        let g = golden["spectrum1k"] as! [String: Any]
        let sp = SpectrumAnalyzer(sampleRate: 44100)
        let sig = (0..<8192).map { i in Float(sin(2 * Double.pi * 1000 * Double(i / 2) / 44100) * 0.5) }
        sig.withUnsafeBufferPointer { sp.feed($0.baseAddress!, frames: 4096, channels: 2) }
        XCTAssertTrue(sp.update())
        for (x, y) in zip(sp.levels, (g["levels"] as! [Double])) { XCTAssertEqual(Double(x), y, accuracy: 1e-5) }
        XCTAssertEqual(sp.bandOf(1000), g["band"] as! Int)
        XCTAssertEqual(sp.waveformPoints().count, 128)
    }
}
