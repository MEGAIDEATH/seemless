import XCTest
@testable import SeemlessCore

/// Gapless hand-over, AutoMix start/hand-over, gain glide, equalizer and loop-pass events of the
/// producer chain that feeds the iOS audio engine.
final class PlaybackChainTests: XCTestCase {
    private func renderer(_ data: [Float], channels: Int = 1, rate: Int = 1000) throws -> LoopRenderer {
        try LoopRenderer(factory: { ArrayPcmSource(data: data, channels: channels, sampleRate: rate) })
    }
    private func drain(_ chain: PlaybackChain, block: Int = 64, max: Int = 1_000_000) throws -> [Float] {
        var out: [Float] = [], buf = [Float](repeating: 0, count: block * chain.channels)
        while out.count < max {
            let n = try buf.withUnsafeMutableBufferPointer { try chain.render(into: $0.baseAddress!, frames: block) }
            out += buf.prefix(n * chain.channels)
            if n < block { break }
        }
        return out
    }

    func testGaplessHandOverIsSampleExact() throws {
        let a = (0..<1000).map { Float($0) / 2000 }, b = (0..<700).map { -Float($0) / 2000 }
        let chain = PlaybackChain(sampleRate: 1000, channels: 1)
        chain.setCurrent(token: 1, renderer: try renderer(a), gain: 1, at: 500)
        XCTAssertTrue(chain.setNext(token: 2, renderer: try renderer(b), gain: 1, plan: nil, beatSec: 0.5))
        let out = try drain(chain, block: 37)
        XCTAssertEqual(out, a + b)
        let ev = chain.drainEvents()
        XCTAssertTrue(ev.contains(.advanced(from: 1, to: 2, outputFrame: 1500)))
        XCTAssertEqual(ev.last, .ended(outputFrame: 2200))
        XCTAssertTrue(chain.drainAnchors().contains(PlaybackChain.Anchor(outputFrame: 1500, sourceFrame: 0)))
        XCTAssertEqual(chain.currentToken, 2)
    }

    func testDifferentFormatIsRefusedForGapless() throws {
        let chain = PlaybackChain(sampleRate: 1000, channels: 1)
        chain.setCurrent(token: 1, renderer: try renderer([0, 0]), gain: 1, at: 0)
        XCTAssertFalse(chain.setNext(token: 2, renderer: try renderer([0, 0], rate: 2000), gain: 1, plan: nil, beatSec: 0.5))
    }

    func testAutoMixStartsAtMixOutSampleAndHandsOverAtTheMiddle() throws {
        let rate = 1000
        let a = [Float](repeating: 0.5, count: 40 * rate), b = [Float](repeating: -0.25, count: 40 * rate)
        let plan = MixPlan(style: .crossfade, bypass: nil, outStartSec: 30, inStartSec: 1, overlapSec: 4, stretch: 1, bassSwap: false, compatibility: 0.5, explanation: "")
        let chain = PlaybackChain(sampleRate: rate, channels: 1)
        chain.setCurrent(token: 1, renderer: try renderer(a), gain: 1, at: 0)
        chain.setNext(token: 2, renderer: try renderer(b), gain: 1, plan: plan, beatSec: 0.5)
        let out = try drain(chain, block: 333)
        XCTAssertEqual(out.count, 30 * rate + 4 * rate + (40 - 1 - 4) * rate, "A up to 30 s, 4 s overlap, then the rest of B from 5 s")
        XCTAssertEqual(out[30 * rate - 1], 0.5)
        XCTAssertEqual(out[30 * rate], 0.5, accuracy: 1e-6, "equal-power curves start at A's full level")
        XCTAssertEqual(out[32 * rate], 0.5 * Float(cos(Double.pi / 4)) - 0.25 * Float(sin(Double.pi / 4)), accuracy: 1e-3)
        XCTAssertEqual(out[34 * rate + 10], -0.25)
        let ev = chain.drainEvents()
        XCTAssertTrue(ev.contains(.mixStarted(token: 2, outputFrame: Int64(30 * rate))))
        let handOver = ev.compactMap { e -> Int64? in if case .advanced(1, 2, let f) = e { return f }; return nil }
        XCTAssertEqual(handOver.count, 1)
        XCTAssertTrue((Int64(32 * rate)...Int64(32 * rate + 333)).contains(handOver[0]), "hand-over at the middle of the overlap")
        XCTAssertTrue(ev.contains(.mixEnded(outputFrame: Int64(34 * rate))))
        // B's position after the hand-over: source frames continue from its mix-in point
        let anchors = chain.drainAnchors()
        XCTAssertTrue(anchors.contains { $0.sourceFrame > Int64(rate) && $0.sourceFrame < Int64(4 * rate) })
    }

    /// A transition rendered ahead of time: 1 s in which A speeds up, 4 s overlap, 1 s in which B returns.
    private func rendered(rate: Int = 1000, a: Double = 30, b: Double = 5.75) -> RenderedMix {
        var m = RenderedMix(samples: (0..<(6 * rate)).flatMap { [Float($0) / Float(6 * rate), Float($0) / Float(6 * rate)] }, rate: rate, aUntilSec: a, bFromSec: b)
        m.leadSec = 1; m.overlapSec = 4; m.returnSec = 1; m.speedA = 1.1; m.speedB = 0.9; m.inSec = b - 4 * 0.9 - 0.95; m.swapSec = 3
        return m
    }

    func testARenderedMixIsPlayedBetweenExactFrames() throws {
        let rate = 1000, a = (0..<(40 * rate)).map { Float($0) }, m = rendered()
        let chain = PlaybackChain(sampleRate: rate, channels: 1)
        chain.setCurrent(token: 1, renderer: try renderer(a), gain: 1, at: 0)
        // the same song again: repeating one song is mixed too
        XCTAssertTrue(chain.setNext(token: 2, renderer: try renderer(a), gain: 1, plan: nil, beatSec: 0.5, live: m))
        let out = try drain(chain, block: 333)
        XCTAssertEqual(out, Array(a.prefix(30 * rate)) + stride(from: 0, to: m.samples.count, by: 2).map { m.samples[$0] } + Array(a.suffix(from: 5750)))
        let ev = chain.drainEvents()
        XCTAssertTrue(ev.contains(.mixStarted(token: 2, outputFrame: 30_000)))
        XCTAssertTrue(ev.contains(.advanced(from: 1, to: 2, outputFrame: 33_000)))
        XCTAssertTrue(ev.contains(.mixEnded(outputFrame: 36_000)))
        XCTAssertFalse(chain.isMixing)
        // the position shown runs on in A, jumps once, and meets B's own frames at the end
        let anchors = chain.drainAnchors().filter { $0.outputFrame >= 30_000 && $0.outputFrame <= 36_000 }
        XCTAssertEqual(anchors.first?.sourceFrame, 30_000); XCTAssertEqual(anchors.last?.sourceFrame, 5750)
        for (x, y) in zip(anchors, anchors.dropFirst()) where y.outputFrame != 33_000 { XCTAssertEqual(Double(y.sourceFrame - x.sourceFrame), Double(y.outputFrame - x.outputFrame), accuracy: 0.11 * Double(y.outputFrame - x.outputFrame) + 2) }
        XCTAssertEqual(m.positionB(at: 6), m.bFromSec, accuracy: 1e-9)
    }

    func testSeekingEndsARenderedMix() throws {
        let rate = 1000, a = (0..<(40 * rate)).map { Float($0) }, b = a.map { -$0 }
        for (heard, first) in [(31_000, Float(10_000)), (34_000, -10_000)] {
            let chain = PlaybackChain(sampleRate: rate, channels: 1)
            chain.setCurrent(token: 1, renderer: try renderer(a), gain: 1, at: 0)
            chain.setNext(token: 2, renderer: try renderer(b), gain: 1, plan: nil, beatSec: 0.5, live: rendered())
            var buf = [Float](repeating: 0, count: heard)
            XCTAssertEqual(try buf.withUnsafeMutableBufferPointer { try chain.render(into: $0.baseAddress!, frames: heard) }, heard)
            XCTAssertTrue(chain.isMixing)
            chain.resetOutput(to: Int64(heard))
            try XCTUnwrap(chain.currentRenderer).seek(to: 10_000)
            XCTAssertFalse(chain.isMixing)
            let rest = try drain(chain)
            XCTAssertEqual(rest.first, first); XCTAssertEqual(rest.count, 30_000)
        }
    }

    func testARenderedMixThatComesTooLateIsLeftOut() throws {
        let a = [Float](repeating: 0.5, count: 40_000), r = try renderer(a)
        try r.seek(to: 35_000)
        let chain = PlaybackChain(sampleRate: 1000, channels: 1)
        chain.setCurrent(token: 1, renderer: r, gain: 1, at: 0)
        chain.setNext(token: 2, renderer: try renderer(a), gain: 1, plan: nil, beatSec: 0.5, live: rendered())
        XCTAssertEqual(try drain(chain).count, 45_000)
    }

    func testMixOutAlreadyPassedFallsBackToGapless() throws {
        let rate = 1000
        let a = [Float](repeating: 0.5, count: 10 * rate), b = [Float](repeating: -0.25, count: 2 * rate)
        let r = try renderer(a)
        try r.seek(to: Int64(8 * rate))
        let chain = PlaybackChain(sampleRate: rate, channels: 1)
        chain.setCurrent(token: 1, renderer: r, gain: 1, at: 0)
        chain.setNext(token: 2, renderer: try renderer(b), gain: 1, plan: MixPlan(style: .crossfade, bypass: nil, outStartSec: 5, inStartSec: 0, overlapSec: 1, stretch: 1, bassSwap: false, compatibility: 0, explanation: ""), beatSec: 0.5)
        XCTAssertEqual(try drain(chain), Array(a.suffix(2 * rate)) + b)
    }

    func testGainGlidesAndEqualizerApplies() throws {
        let rate = 1000
        let chain = PlaybackChain(sampleRate: rate, channels: 1)
        chain.setCurrent(token: 1, renderer: try renderer([Float](repeating: 0.5, count: 3 * rate)), gain: 1, at: 0)
        chain.setGain(token: 1, 0.5)
        chain.setGain(token: 99, 0.1) // other track: ignored
        let out = try drain(chain, block: 100)
        XCTAssertEqual(out[0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(out[375], 0.5 * 0.75, accuracy: 0.002, "half way through the 0.75 s glide")
        for i in 1..<out.count { XCTAssertLessThanOrEqual(out[i], out[i - 1] + 1e-7) }
        XCTAssertEqual(out[2000], 0.25, accuracy: 1e-6)
        let chain2 = PlaybackChain(sampleRate: 44100, channels: 1)
        let tone = (0..<44100).map { Float(sin(2 * Double.pi * 62 * Double($0) / 44100) * 0.25) }
        chain2.setCurrent(token: 1, renderer: try LoopRenderer(factory: { ArrayPcmSource(data: tone, channels: 1, sampleRate: 44100) }), gain: 1, at: 0)
        var p = EqProfile.flat; p.gainsDb[1] = 6; p.clippingProtection = false
        chain2.setEqualizer(p)
        let eqd = try drain(chain2, block: 512)
        let peak = eqd.suffix(10000).map(abs).max()!
        XCTAssertEqual(Double(peak), 0.25 * pow(10, 6.0 / 20), accuracy: 0.02, "62 Hz band boosted by 6 dB")
    }

    func testLoopPassEventsAndNoHandOverWhileLooping() throws {
        let rate = 1000
        let a = (0..<20 * rate).map { Float(sin(Double($0) * 0.05) * 0.3) }
        let r = try renderer(a)
        r.setLoop(LoopRegion(startFrame: Int64(2 * rate), endFrame: Int64(10 * rate), crossfadeFrames: 0, correlation: 1), enabled: true)
        let chain = PlaybackChain(sampleRate: rate, channels: 1)
        chain.setCurrent(token: 7, renderer: r, gain: 1, at: 0)
        chain.setNext(token: 8, renderer: try renderer([1, 1, 1]), gain: 1, plan: nil, beatSec: 0.5)
        _ = try drain(chain, block: 256, max: 40 * rate)
        let passes = chain.drainEvents().filter { if case .loopPass(7, _) = $0 { return true }; return false }
        XCTAssertGreaterThanOrEqual(passes.count, 3)
        XCTAssertEqual(chain.currentToken, 7, "a looping song never hands over")
    }
}
