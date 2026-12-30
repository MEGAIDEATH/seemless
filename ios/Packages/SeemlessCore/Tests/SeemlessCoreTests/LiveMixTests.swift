import XCTest
@testable import SeemlessCore

/// The new AutoMix engine with songs made for the purpose: known tempo, drums, bass, chords and a "voice".
final class LiveMixTests: XCTestCase {
    static let rate = 22_050

    /// See `TransitionPlannerTests.song`: drums, bass by the bar, a pad at the sides and a voice in the middle.
    static func song(bpm: Double, bars: Int, start: Double = 0.3, voice: Set<Int> = [], quiet: Set<Int> = []) -> ArrayPcmSource {
        ArrayPcmSource(data: TransitionPlannerTests.song(bpm: bpm, bars: bars, voice: voice, quiet: quiet, start: start), channels: 2, sampleRate: rate)
    }

    /// Independent readers of the same music.
    static func factory(_ s: ArrayPcmSource) -> PcmSourceFactory {
        let data = try! s.readRegion(from: 0, frames: Int(s.totalFrames))
        return { ArrayPcmSource(data: data, channels: 2, sampleRate: s.sampleRate) }
    }

    func testRolesAddUpToTheRecording() throws {
        let s = Self.song(bpm: 120, bars: 2, voice: [0, 1]), x = try s.readRegion(from: 0, frames: 60_000)
        let r = try SoundRoles(x, rate: Self.rate)
        let whole = try r.render { _ in .open }.mix
        for i in stride(from: 0, to: x.count, by: 11) { XCTAssertEqual(whole[i], x[i], accuracy: 1e-4) }
        func power(_ g: SoundRoles.Gains, _ from: Double, _ to: Double) throws -> Double {
            // energy around a frequency, by a plain correlation
            let y = try r.render { _ in g }.mix
            var re = 0.0, im = 0.0; let f = (from + to) / 2
            for i in 10_000..<50_000 { let v = Double(y[2 * i] + y[2 * i + 1]), w = 2 * Double.pi * f * Double(i) / Double(Self.rate); re += v * cos(w); im += v * sin(w) }
            return re * re + im * im
        }
        var bass = SoundRoles.Gains.shut; bass.bass = 1
        var rest = SoundRoles.Gains.open; rest.bass = 0
        XCTAssertGreaterThan(try power(bass, 54, 56), 20 * (try power(rest, 54, 56)), "the bass is in its own role")
    }

    func testBeatsMeetAndTheSeamsAreExact() throws {
        let a = Self.factory(Self.song(bpm: 120, bars: 32, voice: Set(12..<24), quiet: Set(28..<32))), b = Self.factory(Self.song(bpm: 124, bars: 28, start: 0.41, voice: Set(10..<16), quiet: Set(0..<8)))
        func grid(_ bpm: Double, _ start: Double, _ bars: Int, voice: Set<Int>, quiet: Set<Int>) -> MixAnalysis {
            let bar = 240 / bpm, end = start + Double(bars) * bar
            var m = MixAnalysis(durationSec: end + 0.3, soundStartSec: start, soundEndSec: end, bpm: bpm, tempoStability: 0.95, firstBeatSec: start, downbeatPhase: 0, downbeatConfidence: 0.8, keyRoot: 0, keyMinor: false,
                                keyConfidence: 0.5, barEnergyDb: (0..<bars).map { quiet.contains($0) ? -24 : -12 }, barBassShare: Array(repeating: 0.4, count: bars), barMidBusy: [],
                                introEndSec: start + Double(quiet.contains(0) ? quiet.count : 0) * bar, outroStartSec: end - Double(quiet.contains(0) ? 0 : quiet.count) * bar)
            m.barVocal = (0..<bars).map { voice.contains($0) ? 1 : 0 }; m.phrasePhase = 0; m.phraseConfidence = 0.6
            return m
        }
        let ma = grid(120, 0.3, 32, voice: Set(12..<24), quiet: Set(28..<32)), mb = grid(124, 0.41, 28, voice: Set(10..<16), quiet: Set(0..<8))
        var plan = LiveMixPlanner.plan(ma, mb)
        XCTAssertEqual(plan.kind, .matched, plan.notes.joined())
        XCTAssertEqual(60 / plan.beatSec, 122, accuracy: 0.5, "both bend halfway")
        XCTAssertGreaterThanOrEqual(plan.outSec, ma.durationSec / 2 - 0.5)
        // the grid deliberately 25 ms off: it is found by ear
        plan.inSec += 0.025
        let m = try LiveMix.render(plan, a: a, b: b)
        if ProcessInfo.processInfo.environment["DUMP"] == "1" { print("DUMP", plan, m.checks, m.aUntilSec, m.bFromSec) }
        XCTAssertLessThan(abs(try XCTUnwrap(m.checks.beatOffsetMs)), 6)
        XCTAssertLessThanOrEqual(m.checks.peakDb, 0); XCTAssertGreaterThan(m.checks.dipDb, -7); XCTAssertLessThan(m.checks.riseDb, 4)
        XCTAssertEqual(m.checks.leadsTogetherSec, 0, accuracy: 0.01, "the voices do not sing over each other")
        XCTAssertEqual(m.seconds, plan.overlapSec + plan.returnSec + plan.leadSec, accuracy: 1)
        // nothing jumps where the mix begins and ends
        let e = try LiveMix.excerpt(m, a: a, b: b, before: 2, after: 2)
        for at in [e.mixAt, e.mixEnd] {
            let i = Int((at * Double(Self.rate)).rounded())
            var jump: Float = 0, usual: Float = 0
            for k in (i - 2)..<(i + 2) { jump = max(jump, abs(e.samples[2 * k] - e.samples[2 * k - 2])) }
            for k in (i - 3000)..<(i + 3000) where abs(k - i) > 4 { usual = max(usual, abs(e.samples[2 * k] - e.samples[2 * k - 2])) }
            XCTAssertLessThan(jump, usual * 1.1 + 0.01, "seam at \(at)")
        }
        // the position a player shows meets both songs at the seams
        XCTAssertEqual(m.positionB(at: m.seconds), m.bFromSec, accuracy: 0.3); XCTAssertGreaterThan(m.swapSec, m.leadSec); XCTAssertLessThan(m.swapSec, m.leadSec + m.overlapSec)
        let old = TransitionPlanner.plan(ma, mb, sameAlbumInOrder: false), today = try LiveMix.classic(old, a: a, b: b, beatSec: ma.beatSec)
        XCTAssertEqual(today.seconds, old.overlapSec + old.returnSec + old.leadSec, accuracy: 1); XCTAssertGreaterThan(today.bFromSec, old.inStartSec)
        XCTAssertFalse(plan.notes[0].contains("half"))
        XCTAssertEqual(m.lanes.map(\.name), ["Voice", "Music", "Drums", "Bass"])
        let bass = m.lanes[3]
        XCTAssertFalse(zip(bass.ending, bass.next).contains { $0 > 0.8 && $1 > 0.8 }, "never two basslines at once")
    }

    /// Repeat one: the end of a song is mixed into its own beginning.
    func testASongMixesIntoItself() throws {
        let open = Self.factory(Self.song(bpm: 118, bars: 40, voice: Set(12..<28)))
        let whole = try MixAnalyzer.analyze(open)
        let plan = LiveMixPlanner.plan(try LiveMix.analyse(open, ending: true, known: whole), try LiveMix.analyse(open, ending: false, known: whole), .init(genreA: "Pop", genreB: "Pop"))
        XCTAssertEqual(plan.kind, .matched, plan.notes.joined()); XCTAssertEqual(plan.speedA, 1, accuracy: 0.001)
        let m = try LiveMix.render(plan, a: open, b: open)
        XCTAssertLessThan(abs(try XCTUnwrap(m.checks.beatOffsetMs)), 6)
        XCTAssertGreaterThan(m.aUntilSec, m.bFromSec, "it can repeat again and again")
    }

    /// A repeated song with a long quiet opening and ending: both are left out, half the song is always heard, and the change falls on a phrase.
    func testARepeatedSongIsCutWhereItSoundsBest() throws {
        let bars = 96, quiet = Set(0..<8).union(80..<96), loud = Set(8..<80)
        let m = MixAnalysis(durationSec: 192, soundStartSec: 0, soundEndSec: 192, bpm: 120, tempoStability: 0.95, firstBeatSec: 0, downbeatPhase: 0, downbeatConfidence: 1, keyRoot: 0, keyMinor: false,
                            keyConfidence: 0.6, barEnergyDb: (0..<bars).map { quiet.contains($0) ? -34 : -12 }, barBassShare: (0..<bars).map { loud.contains($0) ? 0.4 : 0.05 }, barMidBusy: [],
                            introEndSec: 16, outroStartSec: 160)
        let p = LiveMixPlanner.plan(m, m, .init(repeating: true))
        XCTAssertEqual(p.kind, .matched); XCTAssertEqual(p.speedA, 1)
        let swapOut = p.outSec + p.overlapSec / 2, swapIn = p.inSec + p.overlapSec / 2
        XCTAssertGreaterThanOrEqual(swapOut - swapIn, 96 - 0.01, "half the song is heard every time")
        XCTAssertLessThanOrEqual(swapOut, 160.01, "the quiet ending is left out"); XCTAssertGreaterThanOrEqual(swapIn, 15.99, "and so is the quiet opening")
        XCTAssertEqual((swapOut / 16).rounded() * 16, swapOut, accuracy: 0.01)
        XCTAssertGreaterThan(p.outSec, p.inSec + p.overlapSec, "it can repeat again and again")
    }

    func testASongThatSpeedsUpIsMeasuredWhereItMatters() throws {
        // a minute at 112, then a minute and a half at 120
        let x = TransitionPlannerTests.song(bpm: 112, bars: 28, voice: []) + TransitionPlannerTests.song(bpm: 120, bars: 45, voice: [])
        let m = try LiveMix.analyse(Self.factory(ArrayPcmSource(data: x, channels: 2, sampleRate: Self.rate)), ending: true)
        XCTAssertEqual(m.bpm, 120, accuracy: 0.5); XCTAssertEqual(m.durationSec, 151, accuracy: 1); XCTAssertGreaterThan(m.firstBeatSec, 60)
    }

    func testWhatDoesNotGoTogetherIsLeftAlone() throws {
        func song(_ bpm: Double, steady: Double = 0.95) -> MixAnalysis {
            var m = MixAnalysis(durationSec: 200, soundStartSec: 0.2, soundEndSec: 198, bpm: bpm, tempoStability: steady, firstBeatSec: 0.3, downbeatPhase: 0, downbeatConfidence: 0.8,
                                keyRoot: 0, keyMinor: false, keyConfidence: 0.6, barEnergyDb: Array(repeating: -12, count: 80), barBassShare: Array(repeating: 0.3, count: 80), barMidBusy: [],
                                introEndSec: 8, outroStartSec: 180)
            m.phrasePhase = 0; m.phraseConfidence = 0.6
            return m
        }
        XCTAssertEqual(LiveMixPlanner.plan(song(120), song(121), .init(sameAlbumInOrder: true)).kind, .gapless)
        XCTAssertEqual(LiveMixPlanner.plan(song(120), song(121)).kind, .matched)
        XCTAssertEqual(LiveMixPlanner.plan(song(140), song(71)).kind, .matched, "half time")
        XCTAssertEqual(LiveMixPlanner.plan(song(100), song(128)).kind, .echoOut)
        XCTAssertEqual(LiveMixPlanner.plan(song(100), song(128), .init(genreA: "Ambient", genreB: "Metal")).kind, .gapless)
        XCTAssertEqual(LiveMixPlanner.plan(song(100, steady: 0.2), song(128)).kind, .blend)
        let p = LiveMixPlanner.plan(song(120), song(121))
        let swap = (p.outSec + p.overlapSec * p.speedA / 2 - 0.3) / (60.0 / 120 * 4)
        XCTAssertEqual(swap.truncatingRemainder(dividingBy: 8), 0, accuracy: 0.01, "the change is on a phrase")
    }

    func testTheOtherWaysToJoin() throws {
        let a = Self.factory(Self.song(bpm: 100, bars: 16, voice: Set(0..<16))), b = Self.factory(Self.song(bpm: 100, bars: 16, start: 0.2))
        for kind in [LiveMixPlan.Kind.blend, .echoOut] {
            var p = LiveMixPlan(kind: kind, outSec: 0.3 + 12 * 2.4, inSec: 0.2, overlapSec: 4.8)
            if kind == .echoOut { p.beatSec = 0.6; p.bars = 2 }
            let m = try LiveMix.render(p, a: a, b: b)
            XCTAssertEqual(m.seconds, 4.8, accuracy: 0.01); XCTAssertEqual(m.aUntilSec, p.outSec, accuracy: 0.001); XCTAssertEqual(m.bFromSec, 5.0, accuracy: 0.001)
            XCTAssertLessThanOrEqual(m.checks.peakDb, 0); XCTAssertGreaterThan(m.checks.dipDb, -9, "\(kind)")
        }
        XCTAssertTrue(try LiveMix.render(LiveMixPlan(kind: .gapless, outSec: 30, inSec: 0, overlapSec: 0), a: a, b: b).samples.isEmpty)
    }

    func testOtherSampleRates() throws {
        let n = 48_000, tone = (0..<n).flatMap { i -> [Float] in let v = Float(sin(2 * Double.pi * 1000 * Double(i) / 48_000) * 0.5); return [v, v] }
        let y = try Stereo.read(ArrayPcmSource(data: tone, channels: 2, sampleRate: 48_000), from: 0.1, seconds: 0.5, rate: 44_100)
        XCTAssertEqual(y.count / 2, 22_050, accuracy: 1)
        for i in stride(from: 100, to: 22_000, by: 37) { XCTAssertEqual(Double(y[2 * i]), sin(2 * Double.pi * 1000 * (0.1 + Double(i) / 44_100)) * 0.5, accuracy: 0.003) }
    }
}
