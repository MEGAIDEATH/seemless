import XCTest
@testable import SeemlessCore

/// AutoMix version 2 on generated songs, where the right answer is known.
final class TransitionPlannerTests: XCTestCase {
    static let rate = 22_050

    final class Memory: PcmSource {
        let sampleRate: Int, channels: Int, x: [Float]
        private(set) var position: Int64 = 0
        let decodedFormat = "test"
        init(_ x: [Float], channels: Int = 1, rate: Int = TransitionPlannerTests.rate) { self.x = x; self.channels = channels; sampleRate = rate }
        var totalFrames: Int64 { Int64(x.count / channels) }
        func seek(to f: Int64) throws { position = f }
        func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
            let n = Int(max(0, min(Int64(maxFrames), totalFrames - position)))
            for i in 0..<(n * channels) { dst[i] = x[Int(position) * channels + i] }
            position += Int64(n)
            return n
        }
        func close() {}
    }

    /// Kick on every beat, hi-hat on eighths, a bass note per bar, a pad at the sides, and a "voice" in
    /// the middle (buzzing tone with syllables off the beat) in the bars given.
    static func song(bpm: Double, bars: Int, voice: Set<Int>, quiet: Set<Int> = [], start: Double = 0.2, lean: Double = 0) -> [Float] {
        let r = Double(rate), beat = 60 / bpm
        let total = Int((start + Double(bars * 4) * beat + 0.3) * r)
        var out = [Float](repeating: 0, count: total * 2)
        var noise: UInt32 = 1
        func rnd() -> Double { noise = noise &* 1_664_525 &+ 1_013_904_223; return Double(noise >> 8) / Double(1 << 24) * 2 - 1 }
        for i in 0..<total {
            let t = Double(i) / r - start
            if t < 0 { continue }
            let b = t / beat, bar = Int(b) / 4
            if bar >= bars { break }
            let inBeat = (b - b.rounded(.down)) * beat, inEighth = (b * 2 - (b * 2).rounded(.down)) * beat / 2
            let full = quiet.contains(bar) ? 0.25 : 1.0
            var m = 0.55 * full * exp(-inBeat * 18) * sin(2 * .pi * 55 * inBeat)
            m += 0.06 * full * exp(-inEighth * 60) * rnd()
            m += 0.16 * full * sin(2 * .pi * [55.0, 65.4, 49, 58.3][bar % 4] * t)
            if voice.contains(bar) {
                let syllable = max(0, sin(2 * .pi * 3.3 * t + 0.7))
                var v = 0.0
                for h in 2...12 { v += sin(2 * .pi * 196 * Double(h) * t + Double(h)) / Double(h).squareRoot() }
                m += 0.11 * syllable * v
            }
            let pad = 0.03 * sin(2 * .pi * 330 * t) + 0.03 * sin(2 * .pi * 494 * t)
            out[i * 2] = Float(m + pad); out[i * 2 + 1] = Float(m - pad)
        }
        return out
    }
    private func analyse(_ x: [Float]) throws -> MixAnalysis { try MixAnalyzer.analyze({ Memory(x, channels: 2) }) }

    func testFindsPhrasesAndWhereSomebodySings() throws {
        // four bars of count-in: the phrases start at bars 4, 12, 20 …
        let sung = Set(12..<20).union(28..<36)
        let m = try analyse(Self.song(bpm: 120, bars: 44, voice: sung, quiet: Set(0..<4)))
        XCTAssertEqual(m.bpm, 120, accuracy: 0.5)
        let v = try XCTUnwrap(m.barVocal)
        // the found downbeat may be another beat of the bar: compare the middles of the sections
        let inside = [14, 15, 16, 17, 30, 31, 32, 33].map { v[$0] }, outside = [6, 7, 8, 9, 22, 23, 24, 25, 39, 40].map { v[$0] }
        XCTAssertGreaterThan(inside.min()!, 0.7); XCTAssertLessThan(outside.max()!, 0.3)
        XCTAssertEqual(m.phrasePhase, 4); XCTAssertGreaterThan(m.phraseConfidence ?? 0, 0.3)
        XCTAssertLessThan(m.outroDrift!.scatterSec, 0.02)
    }

    func testASongThatNeverChangesHasNoPhraseClaim() {
        let p = PhraseFinder.phase(energyDb: Array(repeating: -12, count: 60), bassShare: Array(repeating: 0.3, count: 60), vocal: Array(repeating: 0, count: 60))
        XCTAssertEqual(p.confidence, 0)
    }

    // MARK: planning

    private func made(_ bpm: Double, bars: Int = 100, intro: Int = 8, outro: Int = 88, vocal: Set<Int> = [], phase: Int = 0, drift: Double = 0.004) -> MixAnalysis {
        let bar = 240 / bpm
        var m = MixAnalysis(durationSec: 0.1 + Double(bars) * bar + 0.2, soundStartSec: 0.1, soundEndSec: 0.1 + Double(bars) * bar, bpm: bpm, tempoStability: 0.95, firstBeatSec: 0.1,
                            downbeatPhase: 0, downbeatConfidence: 0.8, keyRoot: 0, keyMinor: false, keyConfidence: 0.5,
                            barEnergyDb: (0..<bars).map { $0 < intro || $0 >= outro ? -24 : -12 }, barBassShare: Array(repeating: 0.4, count: bars),
                            barMidBusy: Array(repeating: 0.1, count: bars), introEndSec: 0.1 + Double(intro) * bar, outroStartSec: 0.1 + Double(outro) * bar)
        m.barVocal = (0..<bars).map { vocal.contains($0) ? 1 : 0 }
        m.phrasePhase = phase; m.phraseConfidence = 0.6
        m.introDrift = .init(shiftSec: 0, scatterSec: drift); m.outroDrift = m.introDrift
        return m
    }

    func testTheNextSongsFirstSectionArrivesAsThisOneLeaves() throws {
        let a = made(120), b = made(120, intro: 8)
        let c = try XCTUnwrap(TransitionPlanner.choose(a, b))
        XCTAssertEqual(c.outBar % 8, 0); XCTAssertEqual(c.inBar + c.bars, 8)
        let p = TransitionPlanner.plan(a, b, sameAlbumInOrder: false)
        XCTAssertEqual(p.style, .beatMatched); XCTAssertEqual(p.stretch, 1); XCTAssertEqual(p.leadSec, 0); XCTAssertEqual(p.returnSec, 0)
    }

    func testVocalsDoNotOverlapWhenThereIsAnotherWay() throws {
        // singing until four bars before the end, and in the next song from its fifth bar
        let a = made(120, outro: 96, vocal: Set(16..<92)), b = made(120, intro: 4, vocal: Set(4..<60))
        let c = try XCTUnwrap(TransitionPlanner.choose(a, b))
        XCTAssertLessThan(c.clash, 0.15, "\(c)")
        // and without anywhere clear, the least singing over singing is chosen and said
        let busy = made(120, outro: 96, vocal: Set(0..<100)), both = made(120, intro: 4, vocal: Set(0..<100))
        XCTAssertGreaterThan(TransitionPlanner.choose(busy, both)!.clash, 0.5)
        XCTAssertFalse(TransitionPlanner.plan(busy, both, sameAlbumInOrder: false).explanation.contains("clear of overlapping vocals"))
    }

    func testLargerTempoGapsAreShared() {
        let small = TransitionPlanner.plan(made(120), made(122), sameAlbumInOrder: false)
        XCTAssertEqual(small.stretch, 122.0 / 120, accuracy: 1e-9); XCTAssertEqual(small.stretchIn, 1); XCTAssertGreaterThan(small.leadSec, 3)
        let a = made(120), b = made(130)
        let p = TransitionPlanner.plan(a, b, sameAlbumInOrder: false)
        XCTAssertEqual(p.style, .beatMatched, "the older planner gives up at 6 %")
        XCTAssertEqual(a.bpm * p.stretch, b.bpm * p.stretchIn, accuracy: 1e-9, "one tempo while both are heard")
        XCTAssertLessThan(p.stretch, 1.05); XCTAssertGreaterThan(p.stretchIn, 0.95); XCTAssertGreaterThan(p.returnSec, 5)
        XCTAssertEqual(TransitionPlanner.plan(made(120), made(140), sameAlbumInOrder: false).bypass, .tempoTooFar)
    }

    func testAWanderingBeatIsNotMatched() {
        let p = TransitionPlanner.plan(made(120, drift: 0.09), made(120), sameAlbumInOrder: false)
        XCTAssertEqual(p.style, .crossfade); XCTAssertEqual(p.bypass, .unsteadyEnd)
        XCTAssertEqual(TransitionPlanner.plan(made(120), made(120, drift: 0.09), sameAlbumInOrder: false).bypass, .unsteadyStart)
        // a steady grid that has moved is followed
        var moved = made(120); moved.outroDrift = .init(shiftSec: 0.03, scatterSec: 0.004)
        XCTAssertEqual(TransitionPlanner.plan(moved, made(120), sameAlbumInOrder: false).outStartSec,
                       TransitionPlanner.plan(made(120), made(120), sameAlbumInOrder: false).outStartSec + 0.03, accuracy: 1e-9)
    }

    func testTheUsersChoicesStillDecide() {
        XCTAssertEqual(TransitionPlanner.plan(made(120), made(120), sameAlbumInOrder: true).bypass, .sameAlbum)
        var p = MixPreferences(); p.style = .crossfade
        XCTAssertEqual(TransitionPlanner.plan(made(120), made(120), sameAlbumInOrder: false, prefs: p).bypass, .crossfadePreference)
        // an analysis from before version 2 still gives a plan
        var old = made(120); old.barVocal = nil; old.phrasePhase = nil; old.introDrift = nil; old.outroDrift = nil
        XCTAssertEqual(TransitionPlanner.plan(old, old, sameAlbumInOrder: false).style, .beatMatched)
    }

    func testMostOfASongIsAlwaysHeard() {
        for bars in [40, 60, 100, 160] { for outro in [bars - 30, bars - 8, bars] {
            let a = made(120, bars: bars, outro: max(outro, 20)), p = TransitionPlanner.plan(a, made(124), sameAlbumInOrder: false)
            XCTAssertGreaterThanOrEqual(p.outStartSec, a.soundEndSec / 2 - 1)
            XCTAssertLessThanOrEqual(p.outEndSec, a.soundEndSec + 0.6)
        } }
    }

    // MARK: rendering

    private func clicks(bpm: Double, seconds: Double) -> [Float] {
        var x: [Float] = [Float](repeating: 0, count: Int(seconds * Double(Self.rate)))
        var t = 0.0
        while true {
            let i = Int((t * Double(Self.rate)).rounded()); if i + 200 >= x.count { break }
            for k in 0..<200 { let e = exp(-Double(k) / 40), w = sin(Double(k) * 0.5); x[i + k] += Float(0.5 * e * w) }
            t += 60 / bpm
        }
        return x
    }
    private func onsets(_ x: ArraySlice<Float>) -> [Double] {
        var out: [Double] = [], i = x.startIndex
        while i < x.endIndex { if abs(x[i]) > 0.12 { out.append(Double(i) / Double(Self.rate)); i += Self.rate / 5 } else { i += 1 } }
        return out
    }
    private func plan(_ sA: Double, _ sB: Double, lead: Double, overlap: Double, back: Double) -> MixPlan {
        var p = MixPlan(style: .beatMatched, bypass: nil, outStartSec: 10, inStartSec: 0, overlapSec: overlap, stretch: sA, bassSwap: false, compatibility: 1, explanation: "")
        p.stretchIn = sB; p.leadSec = lead; p.returnSec = back
        return p
    }
    private func render(_ t: MixTransition, chunk: Int = 777) throws -> [Float] {
        var out: [Float] = [], buf = [Float](repeating: 0, count: chunk)
        while !t.finished {
            let n = try buf.withUnsafeMutableBufferPointer { try t.render(into: $0.baseAddress!, frames: chunk) }
            if n == 0 { break }
            out += buf[0..<n]
        }
        return out
    }

    func testBothSongsMeetAtOneTempoAndTheNextOneReturnsToItsOwn() throws {
        let r = Double(Self.rate), sA = (126.0 / 120).squareRoot(), sB = 1 / sA
        let a = Memory(clicks(bpm: 120, seconds: 40)), b = Memory(clicks(bpm: 126, seconds: 60))
        try a.seek(to: Int64(10 * r))   // on a beat (0.5 s apart); the lead is 4 s = 8 beats
        let common = 120 * sA, overlap = 16 * 60 / common
        let t = MixTransition(readA: { try a.read(into: $0, maxFrames: $1) }, readB: { try b.read(into: $0, maxFrames: $1) }, channels: 1, sampleRate: Self.rate,
                              plan: plan(sA, sB, lead: 4, overlap: overlap, back: 6.5))
        let out = try render(t), leadOut = 4 / ((1 + sA) / 2)
        let mid = onsets(out[Int((leadOut - 0.05) * r)..<Int((leadOut + overlap - 0.3) * r)])
        for (i, x) in mid.enumerated() { XCTAssertEqual(x, leadOut + Double(i) * 60 / common, accuracy: 0.014, "beat \(i): both songs on one beat") }
        XCTAssertGreaterThanOrEqual(mid.count, 15)
        // the gaps grow back to 126 bpm step by step
        let after = onsets(out[Int((leadOut + overlap - 0.05) * r)..<out.count])
        let gaps = zip(after.dropFirst(), after).map { $0 - $1 }
        XCTAssertEqual(gaps.last!, 60 / 126.0, accuracy: 0.012)
        for g in gaps { XCTAssertTrue((60 / 126.0 - 0.021)...(60 / common + 0.021) ~= g, "\(gaps)") }
    }

    func testAfterTheMixTheNextSongGoesOnWithoutASeam() throws {
        let r = Double(Self.rate)
        let tone = (0..<Int(40 * r)).map { (i: Int) -> Float in let w = 2 * Double.pi * Double(i) / r; return Float(0.4 * sin(220 * w) + 0.2 * sin(331.7 * w)) }
        let a = Memory([Float](repeating: 0, count: Int(40 * r))), b = Memory(tone)
        let t = MixTransition(readA: { try a.read(into: $0, maxFrames: $1) }, readB: { try b.read(into: $0, maxFrames: $1) }, channels: 1, sampleRate: Self.rate,
                              plan: plan(1.03, 0.97, lead: 2, overlap: 4, back: 3), gainB: 0.5)
        let out = try render(t)
        XCTAssertGreaterThan(out.count, Int(t.totalFrames), "what was read ahead is played too")
        // the last samples are the recording itself, and the source goes on from exactly there
        let end = Int(b.position)
        for i in 0..<500 { XCTAssertEqual(out[out.count - 500 + i], tone[end - 500 + i] * 0.5, accuracy: 1e-6) }
        XCTAssertEqual(t.unheardB, 0)
        // no click anywhere: this tone never moves more than 0.035 from sample to sample at half level
        var jump: Float = 0
        for i in 1..<out.count { jump = max(jump, abs(out[i] - out[i - 1])) }
        XCTAssertLessThan(jump, 0.045)
        // it used up what the straight-line tempo change says
        XCTAssertEqual(Double(end) / r, 4 * 0.97 + 3 * 0.985, accuracy: 0.25)
    }

    func testTheChainKnowsWhereItIsDuringAndAfterAStretchedMix() throws {
        let r = Double(Self.rate)
        func ramp(_ s: Double) -> [Float] { (0..<Int(s * r)).map { Float(sin(2 * .pi * 200 * Double($0) / r) * 0.3) } }
        let chain = PlaybackChain(sampleRate: Self.rate, channels: 1)
        func renderer(_ x: [Float]) throws -> LoopRenderer { try LoopRenderer(factory: { Memory(x) }) }
        chain.setCurrent(token: 1, renderer: try renderer(ramp(30)), gain: 1, at: 0)
        let p = plan(1.04, 0.96, lead: 2, overlap: 4, back: 3)
        XCTAssertTrue(chain.setNext(token: 2, renderer: try renderer(ramp(20)), gain: 1, plan: p, beatSec: 0.5))
        var buf = [Float](repeating: 0, count: 512), all: [Float] = [], anchors: [PlaybackChain.Anchor] = [], events: [PlaybackChain.Event] = []
        while !chain.hasEnded {
            let n = try buf.withUnsafeMutableBufferPointer { try chain.render(into: $0.baseAddress!, frames: 512) }
            all += buf[0..<n]; anchors += chain.drainAnchors(); events += chain.drainEvents()
        }
        XCTAssertTrue(events.contains(.mixStarted(token: 2, outputFrame: Int64(8 * r))), "\(events)")
        guard case .mixEnded(let end)? = events.first(where: { if case .mixEnded = $0 { return true }; return false }) else { return XCTFail("\(events)") }
        // right after the mix: the output is the source at the anchored position, sample for sample
        let last = try XCTUnwrap(anchors.last { $0.outputFrame == end })
        let src = ramp(20)
        for i in 0..<2000 { XCTAssertEqual(all[Int(end) + i], src[Int(last.sourceFrame) + i], accuracy: 1e-5) }
        XCTAssertEqual(Int64(all.count) - end, Int64(src.count) - last.sourceFrame, "the whole rest of the song follows")
        // while the ending song speeds up, its shown position keeps up with it
        let before = try XCTUnwrap(anchors.last { $0.outputFrame <= Int64(10.5 * r) })
        XCTAssertEqual(Double(before.sourceFrame) / r, 10 + (Double(before.outputFrame) / r - (8 + 2 / 1.02)) * 1.04, accuracy: 0.06)
    }
}
