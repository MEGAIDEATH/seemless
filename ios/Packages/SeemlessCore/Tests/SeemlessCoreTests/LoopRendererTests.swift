import XCTest
@testable import SeemlessCore

/// Offline audio tests of the loop renderer (the part that decides what is heard at every seam).
final class LoopRendererTests: XCTestCase {
    /// A mono "ramp" source whose sample value encodes its own frame index, so the output shows
    /// exactly which source frame was played.
    private func rampFactory(frames: Int, rate: Int = 1000) -> PcmSourceFactory {
        let data = (0..<frames).map { Float($0) }
        return { ArrayPcmSource(data: data, channels: 1, sampleRate: rate) }
    }

    private func render(_ r: LoopRenderer, _ frames: Int, block: Int = 333) throws -> [Float] {
        var out = [Float](repeating: 0, count: frames * r.channels)
        var done = 0
        try out.withUnsafeMutableBufferPointer { buf in
            while done < frames {
                let n = try r.render(into: buf.baseAddress! + done * r.channels, frames: min(block, frames - done))
                if n == 0 { break }
                done += n
            }
        }
        return Array(out.prefix(done * r.channels))
    }

    /// With no crossfade the jump is sample-exact: …B-2, B-1, A, A+1… and never drifts.
    func testHardCutIsSampleExactAndDoesNotDrift() throws {
        let r = try LoopRenderer(factory: rampFactory(frames: 10_000))
        r.setLoop(LoopRegion(startFrame: 2_000, endFrame: 5_000, crossfadeFrames: 0, correlation: 1), enabled: true)
        let out = try render(r, 2_000 + 3_000 * 50)
        XCTAssertEqual(out.count, 152_000, "no gaps: every requested frame was produced")
        for (i, v) in out.enumerated() {
            let expected = i < 5_000 ? i : 2_000 + (i - 5_000) % 3_000
            if Int(v) != expected { return XCTFail("frame \(i): played source frame \(Int(v)), expected \(expected)") }
        }
        XCTAssertEqual(r.transitionsCompleted, 49)
    }

    /// Across a crossfade the output is a weighted mix of the frame before B and the matching frame
    /// before A, and the gains follow the constant-power curve.
    func testCrossfadeMixesMatchingFrames() throws {
        let r = try LoopRenderer(factory: rampFactory(frames: 10_000))
        let xf = 200
        r.setLoop(LoopRegion(startFrame: 2_000, endFrame: 5_000, crossfadeFrames: xf, correlation: 0), enabled: true)
        let out = try render(r, 8_000)
        let g = Crossfade.gains(length: xf, rho: 0)
        let xfStart = 5_000 - xf / 2
        for i in 0..<xf {
            let outgoing = Float(xfStart + i), incoming = Float(2_000 - xf / 2 + i)
            XCTAssertEqual(out[xfStart + i], outgoing * g.gOut[i] + incoming * g.gIn[i], accuracy: 0.01)
        }
        // after the fade, playback continues from A + xf/2 with no frame skipped or repeated
        XCTAssertEqual(Int(out[xfStart + xf]), 2_000 + xf / 2)
        XCTAssertEqual(Int(out[xfStart + xf + 1]), 2_000 + xf / 2 + 1)
    }

    /// The renderer reports where each seam lands so the progress bar shows the real position.
    func testJumpsMapOutputToSourcePosition() throws {
        let r = try LoopRenderer(factory: rampFactory(frames: 10_000))
        r.setLoop(LoopRegion(startFrame: 2_000, endFrame: 5_000, crossfadeFrames: 100, correlation: 0.5), enabled: true)
        let map = PositionMap()
        let out = try render(r, 20_000)
        for j in r.drainJumps() { map.addAnchor(outputFrame: j.outputFrame, sourceFrame: j.sourceFrame) }
        for played in stride(from: 0, to: 20_000, by: 997) where played > 0 {
            // inside a 100-frame fade the audio is a mix of two positions; check the rest
            if played >= 4_900 && (played - 4_900) % 3_000 < 100 { continue }
            let src = map.sourceFrame(atOutput: Int64(played))
            // away from the 100-frame fades the sample value is the source frame itself
            let v = Int(out[played])
            if abs(Int(src) - v) > 60 { XCTFail("at output \(played): map says \(src), audio is \(v)") }
        }
    }

    func testDisablingLoopPlaysToTheEnd() throws {
        let r = try LoopRenderer(factory: rampFactory(frames: 10_000))
        r.setLoop(LoopRegion(startFrame: 2_000, endFrame: 5_000, crossfadeFrames: 0, correlation: 1), enabled: true)
        _ = try render(r, 6_000)
        r.setLoopEnabled(false)
        let rest = try render(r, 20_000)
        XCTAssertEqual(rest.count, 10_000 - 3_000, "continues past B and stops at the real end")
        XCTAssertEqual(Int(rest.last!), 9_999)
    }

    /// Turning the loop on after B: a longer fade brings playback back to A; the end is never reached.
    func testLateEngageReturnsToStart() throws {
        let r = try LoopRenderer(factory: rampFactory(frames: 10_000))
        r.lateEngageFrames = 300
        _ = try render(r, 7_000)
        r.setLoop(LoopRegion(startFrame: 2_000, endFrame: 5_000, crossfadeFrames: 50, correlation: 1), enabled: true)
        let out = try render(r, 20_000)
        XCTAssertEqual(out.count, 20_000)
        XCTAssertEqual(Int(out[300]), 2_300, "after the late fade playback is inside the loop")
        XCTAssertTrue(out.allSatisfy { $0 < 9_999 }, "never reaches the end of the file")
    }

    func testSeekResetsAndReportsJump() throws {
        let r = try LoopRenderer(factory: rampFactory(frames: 10_000))
        _ = try render(r, 1_000)
        try r.seek(to: 7_777)
        let out = try render(r, 10)
        XCTAssertEqual(Int(out[0]), 7_777)
        XCTAssertEqual(r.drainJumps().last, LoopRenderer.Jump(outputFrame: 1_000, sourceFrame: 7_777))
    }

    /// Real music: 200 repetitions of the detected groove loop. Measures the largest sample-to-sample
    /// step in every seam window against the largest step anywhere else in the music: a click or a gap
    /// would stand out. Also checks that the loop does not drift after 200 repetitions.
    func testDetectedLoopHasNoClicksOverManyRepetitions() throws {
        let url = LoopDetectionParityTests.fixture("groove.wav")
        let best = try XCTUnwrap(try LoopAnalyzer().analyze({ try WavSource(url: url) }).candidates.first)
        let r = try LoopRenderer(factory: { try WavSource(url: url) })
        let xf = best.crossfadeMs * 22050 / 1000
        let region = LoopRegion(startFrame: best.startFrame, endFrame: best.endFrame, crossfadeFrames: xf, correlation: best.seamCorrelation)
        r.setLoop(region, enabled: true)
        let loopLen = Int(region.lengthFrames)
        let post = min(xf / 2, Int(r.totalFrames - best.endFrame))
        let pre = min(xf - post, Int(best.startFrame))
        let firstSeam = Int(best.endFrame) - pre
        let reps = 200
        let total = firstSeam + loopLen * reps
        var maxSeamStep: Float = 0, maxBodyStep: Float = 0
        var prev: Float = 0
        var buf = [Float](repeating: 0, count: 4096 * 2)
        var produced = 0
        try buf.withUnsafeMutableBufferPointer { b in
            while produced < total {
                let n = try r.render(into: b.baseAddress!, frames: min(4096, total - produced))
                XCTAssertGreaterThan(n, 0, "underrun at frame \(produced)")
                if n == 0 { return }
                for i in 0..<n {
                    let f = produced + i
                    let v = b[i * 2]
                    let step = abs(v - prev)
                    let inSeam = f >= firstSeam && (f - firstSeam) % loopLen < xf + 64
                    if inSeam { maxSeamStep = max(maxSeamStep, step) } else if f > 0 { maxBodyStep = max(maxBodyStep, step) }
                    prev = v
                }
                produced += n
            }
        }
        XCTAssertEqual(produced, total, "no gaps")
        XCTAssertEqual(r.transitionsCompleted, reps)
        XCTAssertLessThanOrEqual(maxSeamStep, maxBodyStep * 1.05, "a seam step (\(maxSeamStep)) is larger than any step in the music (\(maxBodyStep))")
        XCTAssertEqual(r.sourcePosition, Int64(firstSeam), "no timing drift after \(reps) loops")
        print("METRIC renderer-loop: repetitions=\(reps) seamMaxStep=\(maxSeamStep) musicMaxStep=\(maxBodyStep) crossfadeFrames=\(xf) driftFrames=\(r.sourcePosition - Int64(firstSeam))")
    }
}
