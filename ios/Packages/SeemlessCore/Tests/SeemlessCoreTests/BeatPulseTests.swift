import XCTest
@testable import SeemlessCore

final class BeatPulseTests: XCTestCase {
    /// A kick drum every 0.5 s (120 BPM) at 40 frames a second, over a little noise.
    private func frames(seconds: Double, bpm: Double = 120, fps: Double = 40) -> [[Float]] {
        let n = Int(seconds * fps), period = 60 / bpm
        var rng = SystemRandomNumberGenerator()
        return (0..<n).map { i in
            let t = Double(i) / fps
            let phase = t.truncatingRemainder(dividingBy: period)
            let kick = Float(max(0, 1 - phase / 0.09))       // a sharp attack, short tail
            let noise = Float.random(in: 0...0.05, using: &rng)
            return (0..<32).map { b in b < 6 ? 0.15 + 0.7 * kick + noise : 0.2 + noise }
        }
    }

    func testPulsesOnEveryBeatAndSettlesBetween() {
        var p = BeatPulse()
        var peaks: [Double] = [], troughs: [Double] = []
        for (i, f) in frames(seconds: 8).enumerated() {
            let v = p.step(levels: f, dt: 1.0 / 40, playing: true)
            let t = Double(i) / 40
            if t > 1.5 {
                let phase = t.truncatingRemainder(dividingBy: 0.5)
                if phase < 0.03 { peaks.append(v) }
                if phase > 0.4 { troughs.append(v) }
            }
        }
        // 8 s at 120 BPM: 16 kicks; the first second only learns the level
        XCTAssertGreaterThanOrEqual(p.beats, 13)
        XCTAssertLessThanOrEqual(p.beats, 16, "no double triggers")
        XCTAssertGreaterThan(peaks.reduce(0, +) / Double(peaks.count), 0.5, "visible on the beat")
        XCTAssertLessThan(troughs.max() ?? 1, 0.1, "settled before the next beat")
    }

    /// Real sound through the analyser: a kick on every beat under a loud bass line, chords and hiss, at 40 and at 20 pictures a second.
    func testFindsTheBeatsOfLoudMusic() {
        for (bpm, fps) in [(120.0, 40.0), (92.0, 40.0), (128.0, 20.0)] {
            let rate = 44_100, period = 60 / bpm, total = 12.0
            let sp = SpectrumAnalyzer(sampleRate: rate)
            var p = BeatPulse(), noise = SystemRandomNumberGenerator(), hits = 0, n = 0
            var last = 0
            let hop = Int(Double(rate) / fps)
            var smooth = 0.0, biggest = 0.0
            while Double(n) / Double(rate) < total {
                var block = [Float](repeating: 0, count: hop)
                for i in 0..<hop {
                    let t = Double(n + i) / Double(rate), phase = t.truncatingRemainder(dividingBy: period)
                    let kick = 0.8 * exp(-phase / 0.07) * sin(2 * .pi * (50 * phase + 6 * (1 - exp(-phase / 0.02))))
                    let bass = 0.18 * sin(2 * .pi * (t.truncatingRemainder(dividingBy: 4) < 2 ? 82.4 : 98) * t)
                    let chord = 0.08 * (sin(2 * .pi * 330 * t) + sin(2 * .pi * 415 * t) + sin(2 * .pi * 494 * t))
                    block[i] = Float(tanh(1.4 * (kick + bass + chord))) + Float.random(in: -0.02...0.02, using: &noise)
                }
                sp.feed(block, frames: hop, channels: 1); sp.update(); n += hop
                p.step(levels: sp.levels, dt: 1 / fps, playing: true)
                biggest = max(biggest, p.shown - smooth); smooth = p.shown
                if p.beats > last {
                    last = p.beats
                    let phase = (Double(n) / Double(rate)).truncatingRemainder(dividingBy: period)
                    if phase < 0.11 || phase > period - 0.03 { hits += 1 }
                }
            }
            let kicks = total / period
            print("BENCH beats", bpm, fps, "found", p.beats, "on the kick", hits, "of", kicks)
            XCTAssertGreaterThan(Double(hits), kicks * 0.75, "most kicks are found at \(bpm)")
            XCTAssertLessThan(Double(p.beats - hits), kicks * 0.15, "hardly any beat where there is none")
        }
    }

    func testTheBeatingCoverSavesPower() {
        func rate(_ low: Bool, _ heat: ThermalLevel, saver: Bool = false, reduce: Bool = false) -> Double {
            MotionPolicy(reduceMotion: reduce, lowPower: low, visible: true, thermal: heat).beatRate(batterySaver: saver)
        }
        XCTAssertEqual([rate(false, .nominal), rate(true, .nominal), rate(false, .serious), rate(true, .serious), rate(false, .critical)], [40, 20, 20, 0, 0])
        XCTAssertEqual([rate(false, .nominal, saver: true), rate(false, .nominal, reduce: true)], [0, 0])
    }

    func testPlayersPageIsCalmAndDarkEnough() {
        for c in [RGB(1, 1, 1), RGB(0.64, 0.6, 0.64), RGB(0.9, 0.1, 0.1), RGB(0, 0, 0)] {
            let p = ArtworkPalette(primary: c, secondary: c, tertiary: c, deep: c, average: c).page
            XCTAssertLessThan(p.top.luminance, 0.16); XCTAssertGreaterThan(p.top.luminance, 0.005)
            XCTAssertLessThan(p.bottom.luminance, p.top.luminance)
        }
    }

    func testSteadySoundAndPauseDoNotPulse() {
        var p = BeatPulse()
        for _ in 0..<200 { p.step(levels: Array(repeating: 0.5, count: 32), dt: 1.0 / 40, playing: true) }
        XCTAssertEqual(p.beats, 0, "a held note is not a beat")
        for f in frames(seconds: 2) { p.step(levels: f, dt: 1.0 / 40, playing: true) }
        XCTAssertGreaterThan(p.beats, 0)
        for _ in 0..<20 { p.step(levels: [], dt: 1.0 / 40, playing: false) }
        XCTAssertLessThan(p.value, 0.02, "paused: back at rest")
    }

    func testAuroraMovesSlowlyAndSwellsWithBass() {
        let a = AuroraFlow.ribbons(t: 100, bass: 0), b = AuroraFlow.ribbons(t: 100 + 1.0 / 30, bass: 0)
        let step = zip(a, b).map { zip($0.points, $1.points).map { abs($0.y - $1.y) }.max()! }.max()!
        XCTAssertLessThan(step, 0.003, "slow movement from frame to frame")
        XCTAssertGreaterThan(step, 0, "but moving")
        let loud = AuroraFlow.ribbons(t: 100, bass: 1)
        XCTAssertTrue(zip(a, loud).allSatisfy { $1.thickness > $0.thickness && $1.opacity > $0.opacity })
        XCTAssertTrue(loud.allSatisfy { $0.opacity <= 0.75 }, "no harsh flashing")
    }
}
