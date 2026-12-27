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
