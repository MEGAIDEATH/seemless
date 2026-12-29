import Foundation

/// A transition as sound: what is heard between the ending song and the next one.
public struct RenderedMix: Sendable {
    /// Interleaved stereo.
    public var samples: [Float]
    public var rate: Int
    /// The ending song is played up to here, then `samples`, then the next song from `bFromSec`. Both seams are exact.
    public var aUntilSec: Double
    public var bFromSec: Double
    /// How loud each role of both songs is, for a picture of the mix: 0…1 at equal steps over `samples`.
    public var lanes: [Lane] = []
    public var checks = Checks()
    public var seconds: Double { Double(samples.count / 2) / Double(rate) }

    /// The course of the mix, so a player can show the right position while tempos are bent: the ending song comes to
    /// `speedA` within `leadSec`, both overlap for `overlapSec`, the next one (from `inSec`) returns within `returnSec`.
    public var leadSec = 0.0, overlapSec = 0.0, returnSec = 0.0, speedA = 1.0, speedB = 1.0, inSec = 0.0
    /// Seconds into `samples` at which the next song takes over.
    public var swapSec = 0.0

    /// Where in the ending song the sound at `t` seconds of the mix comes from.
    public func positionA(at t: Double) -> Double {
        if leadSec > 0, t < leadSec { return aUntilSec + t + (speedA - 1) * t * t / (2 * leadSec) }
        return aUntilSec + leadSec * (1 + speedA) / 2 + (t - leadSec) * speedA
    }
    /// Where in the next song it comes from.
    public func positionB(at t: Double) -> Double {
        let o = t - leadSec
        if o <= 0 { return inSec }
        if o <= overlapSec || returnSec <= 0 { return min(inSec + o * speedB, returnSec <= 0 ? bFromSec : .infinity) }
        let r = min(o - overlapSec, returnSec)
        return inSec + overlapSec * speedB + r * speedB + (1 - speedB) * r * r / (2 * returnSec)
    }

    public struct Lane: Equatable, Sendable, Identifiable {
        public let name: String
        public var ending: [Float], next: [Float]
        public var id: String { name }
    }
    /// Measured in the finished mix.
    public struct Checks: Equatable, Sendable {
        /// How far the beats of both songs are apart, after they were aligned; nil: no common beat.
        public var beatOffsetMs: Double?
        /// The largest change of loudness from one beat to the next.
        public var loudestStepDb = 0.0
        /// The deepest dip and highest rise against a straight line from one song's level to the other's.
        public var dipDb = 0.0, riseDb = 0.0
        public var peakDb = 0.0
        /// Seconds in which both leads are heard.
        public var leadsTogetherSec = 0.0
        public init() {}
    }
}

public enum LiveMix {
    /// The analysis for the end of the ending song, or the start of the next one. Songs played by people speed up
    /// and slow down, so no one grid fits the whole; then only the part that matters is measured.
    public static func analyse(_ open: @escaping PcmSourceFactory, ending: Bool, known: MixAnalysis? = nil, cancel: CancellationFlag? = nil) throws -> MixAnalysis {
        let whole = try known ?? MixAnalyzer.analyze(open, cancel: cancel)
        let drift = ending ? whole.outroDrift : whole.introDrift
        if whole.hasSteadyBeat, drift.map({ $0.scatterSec <= whole.beatSec * 0.1 }) ?? true { return whole }
        let length = 80.0, from = ending ? max(0, whole.soundEndSec - length) : 0
        guard whole.durationSec > length * 1.25 else { return whole }
        var part = try MixAnalyzer.analyze({ try Excerpt(open(), from: from, seconds: length + 1) }, cancel: cancel)
        guard part.hasSteadyBeat else { return whole }
        part.durationSec = whole.durationSec
        part.soundStartSec += from; part.soundEndSec = ending ? whole.soundEndSec : part.soundEndSec + from
        part.firstBeatSec += from; part.introEndSec += from; part.outroStartSec += from
        return part
    }

    /// Renders a transition. Takes a few seconds; meant to run ahead of time, away from the audio thread.
    public static func render(_ plan: LiveMixPlan, a openA: PcmSourceFactory, b openB: PcmSourceFactory, cancel: CancellationFlag? = nil) throws -> RenderedMix {
        let sa = try openA(), sb = try openB()
        defer { sa.close(); sb.close() }
        let rate = sa.sampleRate
        guard plan.kind != .gapless else {
            return RenderedMix(samples: [], rate: rate, aUntilSec: plan.outSec, bFromSec: plan.inSec)
        }
        func check() throws { if cancel?.isCancelled == true { throw AnalysisCancelledError() } }
        let r = Double(rate), overlap = Int(plan.overlapSec * r)

        // ---- the ending song, bent onto the beat of the mix over the lead
        let lead = plan.leadSec > 0 ? Int(plan.leadSec / ((1 + plan.speedA) / 2) * r) : 0
        let startA = Int(((plan.outSec - plan.leadSec) * r).rounded())
        let rawA = try Stereo.read(sa, from: Double(startA) / r, seconds: Double(lead + overlap) / r * max(1, plan.speedA) + 1, rate: rate)
        let songA = plan.speedA == 1 ? Stereo.fit(rawA, lead + overlap)
            : try Bent.render(rawA, rate: rate, parts: [.init(frames: lead, from: 1, to: plan.speedA), .init(frames: overlap, from: plan.speedA, to: plan.speedA)], drain: false).samples
        try check()
        let partA = Array(songA[(lead * 2)...])

        // ---- the next song, moved until its beats fall on those of the other
        var inSec = plan.inSec, speedB = plan.speedB
        let back = plan.returnSec > 0 ? Int(plan.returnSec * r) : 0
        func next() throws -> (samples: [Float], used: Double) {
            let length = Double(overlap + back) / r * max(1, speedB) + 1.5
            let raw = try Stereo.read(sb, from: inSec, seconds: length, rate: rate)
            if speedB == 1 && back == 0 { return (Stereo.fit(raw, overlap), Double(overlap) / r) }
            let b = try Bent.render(raw, rate: rate, parts: [.init(frames: overlap, from: speedB, to: speedB), .init(frames: back, from: speedB, to: 1)], drain: true)
            return (b.samples, Double(b.used) / r)
        }
        var songB = try next(), offset: Double?
        if plan.kind == .matched {
            let most = min(0.07, plan.beatSec * 0.2)
            for turn in 0..<3 {
                try check()
                let whole = Attacks.lag(partA, songB.samples, frames: overlap, rate: rate, most: most, beat: plan.beatSec)
                guard let whole else { break }
                offset = whole
                // after the last correction it is only measured
                if turn == 2 || abs(whole) < 0.003 { break }
                if turn == 0, back > 0 || speedB == 1,
                   let early = Attacks.lag(partA, songB.samples, frames: overlap / 2, rate: rate, most: most, beat: plan.beatSec),
                   let late = Attacks.lag(Array(partA[(overlap / 2 * 2)...]), Array(songB.samples[(overlap / 2 * 2)...]), frames: overlap / 2, rate: rate, most: most, beat: plan.beatSec) {
                    // the beats drift apart over the overlap: the measured tempos were a trace off
                    let drift = (late - early) / (Double(overlap) / 2 / r)
                    if back > 0, abs(drift) > 0.0002, abs(drift) < 0.004 { speedB *= 1 + drift }
                }
                // `whole` > 0: the next song's beats come late, so it starts further in
                let moved = inSec + whole * speedB
                if moved < 0 { break }
                inSec = moved
                songB = try next()
            }
        }
        let partB = Array(songB.samples[0..<min(songB.samples.count, overlap * 2)])
        let after = Array(songB.samples.dropFirst(overlap * 2))
        try check()

        // ---- roles, and who has each of them when
        let rolesA = try SoundRoles(partA, rate: rate, cancel: cancel), rolesB = try SoundRoles(partB, rate: rate, cancel: cancel)
        let script = Script(plan, rate: rate, frames: overlap, a: rolesA, b: rolesB)
        let a = try rolesA.render(cancel: cancel, leadToo: true) { script.ending($0) }
        let b = try rolesB.render(cancel: cancel) { script.next($0) }.mix
        var mix = [Float](repeating: 0, count: overlap * 2)
        for i in 0..<mix.count { mix[i] = a.mix[i] + b[i] }
        script.echo(into: &mix, tones: a.lead, whole: partA, rate: rate)

        // ---- one level from song to song, and no peak above full scale
        let refA = Level.meanSquare(try Stereo.read(sa, from: max(0, plan.outSec - 8), seconds: min(8, plan.outSec), rate: rate), rate: rate)
        let refB = Level.meanSquare(try Stereo.read(sb, from: inSec + Double(overlap) / r, seconds: 8, rate: rate), rate: rate)
        Level.smooth(&mix, rate: rate, beat: plan.beatSec, from: refA, to: refB)
        var out = Array(songA[0..<(lead * 2)]) + mix + after
        Level.limit(&out, rate: rate)

        var result = RenderedMix(samples: out, rate: rate, aUntilSec: Double(startA) / r, bFromSec: inSec + songB.used)
        result.leadSec = Double(lead) / r; result.overlapSec = Double(overlap) / r; result.returnSec = Double(back) / r
        result.speedA = plan.speedA; result.speedB = speedB; result.inSec = inSec
        result.swapSec = result.leadSec + min(max(script.swap * plan.beatSec, 0), result.overlapSec)
        result.lanes = script.lanes(lead: lead, after: after.count / 2)
        result.checks = Level.check(out, rate: rate, beat: plan.beatSec, from: lead, frames: overlap, a: refA, b: refB)
        result.checks.beatOffsetMs = offset.map { $0 * 1000 }
        result.checks.leadsTogetherSec = script.leadsTogether
        return result
    }

    /// The transition with some of both songs around it, to listen to.
    public static func excerpt(_ m: RenderedMix, a openA: PcmSourceFactory, b openB: PcmSourceFactory, before: Double = 10, after: Double = 14) throws -> (samples: [Float], mixAt: Double, mixEnd: Double) {
        let sa = try openA(), sb = try openB()
        defer { sa.close(); sb.close() }
        let from = max(0, m.aUntilSec - before)
        // counted in whole frames, so the seam is where the mix was cut
        let end = Int((m.aUntilSec * Double(m.rate)).rounded()), begin = Int((from * Double(m.rate)).rounded())
        let head = Stereo.fit(try Stereo.read(sa, from: Double(begin) / Double(m.rate), seconds: Double(end - begin) / Double(m.rate) + 0.1, rate: m.rate), max(0, end - begin))
        let tail = try Stereo.read(sb, from: m.bFromSec, seconds: after, rate: m.rate)
        let at = Double(head.count / 2) / Double(m.rate)
        return (head + m.samples + tail, at, at + m.seconds)
    }

    /// The transition of the engine Seemless uses today, in the same form, to compare.
    public static func classic(_ plan: MixPlan, a openA: PcmSourceFactory, b openB: PcmSourceFactory, beatSec: Double) throws -> RenderedMix {
        let sa = try openA(), sb = try openB()
        defer { sa.close(); sb.close() }
        let rate = sa.sampleRate, r = Double(rate)
        guard plan.style != .none else { return RenderedMix(samples: [], rate: rate, aUntilSec: plan.outStartSec, bFromSec: plan.inStartSec) }
        let start = Int((plan.mixStartSec * r).rounded())
        let a = ArrayPcmSource(data: try Stereo.read(sa, from: Double(start) / r, seconds: plan.leadSec + plan.overlapSec * max(1, plan.stretch) + 2, rate: rate), channels: 2, sampleRate: rate)
        let b = ArrayPcmSource(data: try Stereo.read(sb, from: plan.inStartSec, seconds: (plan.overlapSec + plan.returnSec) * max(1, plan.stretchIn) + 2, rate: rate), channels: 2, sampleRate: rate)
        let t = MixTransition(readA: { a.read(into: $0, maxFrames: $1) }, readB: { b.read(into: $0, maxFrames: $1) }, channels: 2, sampleRate: rate, plan: plan, beatSec: beatSec)
        var out: [Float] = [], block = [Float](repeating: 0, count: 8192)
        while true {
            let n = try block.withUnsafeMutableBufferPointer { try t.render(into: $0.baseAddress!, frames: 4096) }
            if n <= 0 { break }
            out += block[0..<(n * 2)]
        }
        var m = RenderedMix(samples: out, rate: rate, aUntilSec: Double(start) / r, bFromSec: plan.inStartSec + Double(b.position) / r)
        let refA = Level.meanSquare(try Stereo.read(sa, from: max(0, plan.outStartSec - 8), seconds: min(8, plan.outStartSec), rate: rate), rate: rate)
        let refB = Level.meanSquare(try Stereo.read(sb, from: plan.inStartSec + plan.overlapSec * plan.stretchIn, seconds: 8, rate: rate), rate: rate)
        m.checks = Level.check(out, rate: rate, beat: beatSec > 0 ? beatSec : 0.25, from: Int((plan.outStartSec - plan.mixStartSec) * r), frames: Int(plan.overlapSec * r), a: refA, b: refB)
        return m
    }
}

// MARK: - reading and bending

/// A part of a song as a source of its own.
private final class Excerpt: PcmSource {
    private let s: PcmSource, first: Int64
    let totalFrames: Int64
    init(_ s: PcmSource, from: Double, seconds: Double) throws {
        self.s = s; first = Int64(from * Double(s.sampleRate))
        let want = Int64(seconds * Double(s.sampleRate))
        totalFrames = s.totalFrames < 0 ? want : max(0, min(want, s.totalFrames - first))
        try s.seek(to: first)
    }
    var sampleRate: Int { s.sampleRate }
    var channels: Int { s.channels }
    var position: Int64 { s.position - first }
    var decodedFormat: String { s.decodedFormat }
    func seek(to frame: Int64) throws { try s.seek(to: first + frame) }
    func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
        let n = Int(min(Int64(maxFrames), totalFrames - position))
        return n > 0 ? try s.read(into: dst, maxFrames: n) : 0
    }
    func close() { s.close() }
}

enum Stereo {
    /// Two channels at `rate`, whatever the file has.
    static func read(_ s: PcmSource, from sec: Double, seconds: Double, rate: Int) throws -> [Float] {
        let own = Double(s.sampleRate), first = Int64((sec * own).rounded()), margin = s.sampleRate == rate ? 0 : 32
        let begin = max(0, first - Int64(margin)), frames = Int((seconds * own).rounded(.up)) + 2 * margin
        let raw = try s.readRegion(from: begin, frames: frames), ch = s.channels, n = raw.count / max(ch, 1)
        var x = [Float](repeating: 0, count: n * 2)
        for i in 0..<n { x[2 * i] = raw[i * ch]; x[2 * i + 1] = raw[i * ch + (ch > 1 ? 1 : 0)] }
        return s.sampleRate == rate ? x : resample(x, from: s.sampleRate, to: rate, skip: Double(first - begin), seconds: seconds)
    }

    /// Exactly `frames`, with silence at the end where the music is over.
    static func fit(_ x: [Float], _ frames: Int) -> [Float] {
        x.count >= frames * 2 ? Array(x[0..<(frames * 2)]) : x + [Float](repeating: 0, count: frames * 2 - x.count)
    }

    /// Windowed-sinc interpolation, 32 samples wide.
    static func resample(_ x: [Float], from: Int, to: Int, skip: Double, seconds: Double) -> [Float] {
        let step = Double(from) / Double(to), cut = min(1, 1 / step) * 0.97, n = x.count / 2, wing = 16
        let frames = min(Int((seconds * Double(to)).rounded()), max(0, Int((Double(n) - skip) / step)))
        var out = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let p = skip + Double(i) * step, c = Int(p.rounded(.down))
            var l = 0.0, r = 0.0
            for k in (c - wing + 1)...(c + wing) where k >= 0 && k < n {
                let d = p - Double(k), w = 0.5 + 0.5 * cos(.pi * d / Double(wing + 1)), y = .pi * d * cut
                let h = (abs(y) < 1e-9 ? 1 : sin(y) / y) * cut * w
                l += Double(x[2 * k]) * h; r += Double(x[2 * k + 1]) * h
            }
            out[2 * i] = Float(l); out[2 * i + 1] = Float(r)
        }
        return out
    }
}

/// Changes the tempo of a stretch of music, pitch unchanged (`Wsola`), with speeds that move in a straight line.
enum Bent {
    struct Part { let frames: Int, from: Double, to: Double }

    /// `used`: frames of the music that were needed; the recording goes on there without a seam when `drain` is set.
    static func render(_ x: [Float], rate: Int, parts: [Part], drain: Bool) throws -> (samples: [Float], used: Int) {
        let src = ArrayPcmSource(data: x, channels: 2, sampleRate: rate)
        let w = Wsola(channels: 2, sampleRate: rate) { src.read(into: $0, maxFrames: $1) }
        let total = parts.reduce(0) { $0 + $1.frames }, step = rate / 100
        var out = [Float](repeating: 0, count: total * 2), at = 0, start = 0.0
        for p in parts where p.frames > 0 {
            var t = 0
            let l = Double(p.frames)
            while t < p.frames {
                let n = min(step, p.frames - t), e = Double(t + n)
                let target = start + p.from * e + (p.to - p.from) * e * e / (2 * l), now = p.from + (p.to - p.from) * Double(t) / l
                let speed = min(max((target - w.exactPosition) / Double(n), now * 0.98), now * 1.02)
                _ = try out.withUnsafeMutableBufferPointer { try w.render(into: $0.baseAddress! + at * 2, frames: n, speed: speed) }
                t += n; at += n
            }
            start += (p.from + p.to) / 2 * l
        }
        guard drain else { return (out, Int(src.position)) }
        var block = [Float](repeating: 0, count: 8192)
        while true {
            let n = block.withUnsafeMutableBufferPointer { w.drain(into: $0.baseAddress!, frames: 4096) }
            if n <= 0 { break }
            out += block[0..<(n * 2)]
        }
        return (out, Int(src.position))
    }
}

/// Compares the attacks (drum hits, plucked notes) of two stretches of music.
enum Attacks {
    private static let block = 0.002

    /// Rises of the level in blocks of 2 ms, the low end counted as much as the whole.
    static func envelope(_ x: [Float], frames: Int, rate: Int) -> [Float] {
        let size = Int(block * Double(rate)), n = min(frames, x.count / 2) / size
        var all = [Double](repeating: 0, count: n), low = all, lp = 0.0
        let a = 1 - exp(-2 * Double.pi * 150 / Double(rate))
        for i in 0..<n {
            var e = 0.0, l = 0.0
            for k in (i * size)..<((i + 1) * size) { let v = Double(x[2 * k] + x[2 * k + 1]) / 2; lp += a * (v - lp); e += v * v; l += lp * lp }
            all[i] = e / Double(size); low[i] = l / Double(size)
        }
        // a bass note swings through zero many times in a beat; held for a moment, only real beginnings rise
        let fall = exp(-block / 0.02)
        for i in 1..<max(n, 1) { all[i] = max(all[i], all[i - 1] * fall); low[i] = max(low[i], low[i - 1] * fall) }
        func rise(_ e: [Double], _ i: Int) -> Double {
            guard i >= 5 else { return 0 }
            return min(4, max(0, log((e[i] + 1e-7) / ((e[i - 5] + e[i - 4] + e[i - 3]) / 3 + 1e-7))))
        }
        return (0..<n).map { Float(rise(all, $0) + rise(low, $0)) }
    }

    /// Seconds by which the attacks of `b` come after those of `a`, at most `most` either way; nil when the music
    /// does not say. Only attacks near the common beat count.
    static func lag(_ a: [Float], _ b: [Float], frames: Int, rate: Int, most: Double, beat: Double) -> Double? {
        let ea = envelope(a, frames: frames, rate: rate), eb = envelope(b, frames: frames, rate: rate), n = min(ea.count, eb.count)
        let size = Double(Int(block * Double(rate))) / Double(rate), m = Int(most / size), wide = 3 * m
        guard n > 2 * wide + 50 else { return nil }
        var c = [Double](repeating: 0, count: 2 * m + 1)
        for d in -m...m { var s = 0.0; for i in wide..<(n - wide) where ea[i] > 0 { s += Double(ea[i] * eb[i + d]) }; c[d + m] = s }
        // smoothed over 3 blocks, as no two drums start alike
        let s = c.indices.map { (c[max($0 - 1, 0)] + 2 * c[$0] + c[min($0 + 1, c.count - 1)]) / 4 }
        guard let top = s.indices.max(by: { s[$0] < s[$1] }), top > 0, top < s.count - 1 else { return nil }
        guard s[top] > 1.35 * s.reduce(0, +) / Double(s.count) else { return nil }
        let y0 = s[top - 1], y1 = s[top], y2 = s[top + 1], bend = y0 - 2 * y1 + y2
        return (Double(top - m) + (bend < 0 ? 0.5 * (y0 - y2) / bend : 0)) * size
    }
}

// MARK: - who plays what, when

/// The course of a mix: at every moment a level for each role of both songs.
final class Script {
    let plan: LiveMixPlan
    private let frames: Int, rate: Double
    /// In beats from the start of the overlap.
    private(set) var swap: Double, leadEnds: Double, leadStarts: Double
    private(set) var echoes = false
    private(set) var leadsTogether = 0.0
    private let total: Double

    init(_ plan: LiveMixPlan, rate: Int, frames: Int, a: SoundRoles, b: SoundRoles) {
        self.plan = plan; self.frames = frames; self.rate = Double(rate)
        total = plan.overlapSec / plan.beatSec
        swap = plan.kind == .blend ? total * 0.45 : total / 2
        leadEnds = swap; leadStarts = swap
        guard plan.kind != .echoOut else { swap = 0; leadEnds = 0; leadStarts = 0; echoes = true; return }
        let count = Int(total), la = Self.perBeat(a, plan.beatSec, count), lb = Self.perBeat(b, plan.beatSec, count)
        let qa = Self.quiet(la), qb = Self.quiet(lb)
        // the singer ends the line: the first pause after about a third, or else the thinnest place just after the change
        let first = Int((total * 0.34).rounded(.up)), latest = max(first + 1, Int(total * 0.72))
        if let q = qa {
            if let pause = (first..<latest).first(where: { $0 + 1 < count && q[$0] && q[$0 + 1] }) { leadEnds = Double(pause) }
            else {
                let late = Int(swap)..<max(Int(swap) + 1, latest)
                leadEnds = Double(late.min { la[$0] < la[$1] } ?? Int(swap)) + 0.5
                echoes = true
            }
        }
        // the next singer starts with a line, not in the middle of one
        leadStarts = leadEnds
        if let q = qb, Int(leadEnds) < count, !q[min(Int(leadEnds), count - 1)] {
            let from = Int(leadEnds.rounded(.up)), to = min(count - 1, Int(total * 0.85))
            leadStarts = from <= to ? (from...to).first { q[$0] }.map(Double.init) ?? (Double(from) / 4).rounded(.up) * 4 : leadEnds
        }
        leadStarts = min(leadStarts, total - 1.5)
        let both = (0..<count).filter { i in
            let x = Double(i) + 0.5
            return !(qa?[i] ?? true) && !(qb?[i] ?? true) && x < leadEnds && x > leadStarts
        }
        leadsTogether = Double(both.count) * plan.beatSec
    }

    private static func perBeat(_ r: SoundRoles, _ beat: Double, _ n: Int) -> [Double] {
        var sum = [Double](repeating: 0, count: max(n, 1)), count = sum
        for (c, v) in r.leadLevel.enumerated() {
            let i = Int(Double(SoundRoles.centre(c)) / Double(r.rate) / beat)
            if i >= 0 && i < sum.count && SoundRoles.centre(c) >= 0 { sum[i] += v; count[i] += 1 }
        }
        return zip(sum, count).map { 10 * log10($0 / max($1, 1) + 1e-12) }
    }
    /// Which beats are without lead: well below the usual level of the louder half. Nil when it never really stops or starts.
    private static func quiet(_ l: [Double]) -> [Bool]? {
        let s = l.sorted()
        guard s.count >= 8, let top = Optional(s[s.count * 3 / 4]), top > -60 else { return nil }
        let q = l.map { $0 < top - 7 }
        return q.contains(true) || top > -45 ? q : nil
    }

    private func beat(_ frame: Int) -> Double { Double(frame) / rate / plan.beatSec }
    /// 0 before `from`, 1 after `to`, smooth in between.
    private func rise(_ x: Double, _ from: Double, _ to: Double) -> Double {
        let t = min(max((x - from) / max(to - from, 1e-6), 0), 1)
        return t * t * (3 - 2 * t)
    }
    /// The same as a level: what falls and what rises keep the same energy together.
    private func up(_ x: Double, _ from: Double, _ to: Double) -> Double { sin(rise(x, from, to) * .pi / 2) }
    private func down(_ x: Double, _ from: Double, _ to: Double) -> Double { cos(rise(x, from, to) * .pi / 2) }

    func ending(_ frame: Int) -> SoundRoles.Gains {
        let x = beat(frame), t = total, bars = t / 4
        switch plan.kind {
        case .echoOut:
            let g = down(x, -0.02, 0.12); return .init(drums: g, bass: g, lead: g, bed: g, kick: g)
        case .blend:
            let low = down(x, 0.1 * t, 0.5 * t)
            return .init(drums: down(x, 0.15 * t, 0.6 * t), bass: low, lead: down(x, 0.3 * t, 0.75 * t), bed: down(x, 0.3 * t, 0.95 * t), kick: low)
        default:
            let low = down(x, swap - 0.25, swap + 0.25)
            // after the change the ending song sinks behind the next one: quieter and duller
            let gone = swap + (t - swap) * 0.9
            let far = rise(x, swap, gone)
            return .init(drums: down(x, swap - 0.5, swap + min(2, bars / 2)), bass: low, lead: down(x, leadEnds - 0.2, leadEnds + 0.6),
                         bed: down(x, swap - 0.12 * t, gone), kick: low, dull: far > 0 ? 9000 * pow(0.12, far) : nil)
        }
    }

    func next(_ frame: Int) -> SoundRoles.Gains {
        let x = beat(frame), t = total
        switch plan.kind {
        case .echoOut:
            let g = rise(x, -0.02, 0.03); return .init(drums: g, bass: g, lead: g, bed: g, kick: g)
        case .blend:
            let low = up(x, 0.4 * t, 0.75 * t)
            return .init(drums: up(x, 0.35 * t, 0.8 * t), bass: low, lead: up(x, 0.4 * t, 0.85 * t), bed: up(x, 0, 0.6 * t), kick: low, warmth: rise(x, 0.3 * t, 0.7 * t))
        default:
            let low = up(x, swap - 0.25, swap + 0.25)
            // the drums come in quietly without their weight, then take over
            let hats = 0.5 * rise(x, swap * 0.4, swap * 0.85)
            return .init(drums: max(hats, up(x, swap - 0.5, swap + 0.25)), bass: low, lead: up(x, leadStarts - 0.6, leadStarts + 0.1),
                         bed: up(x, 0, swap), kick: low, warmth: rise(x, swap - 0.5, swap + 0.5))
        }
    }

    /// The last beat of the ending song's lead (or, when it stops, of all of it but the low end) comes back a few
    /// times, quieter and thinner each time.
    func echo(into mix: inout [Float], tones: [Float], whole: [Float], rate: Int) {
        guard echoes else { return }
        let step = Int(plan.beatSec * self.rate), at = Int(leadEnds * plan.beatSec * self.rate)
        let source: [Float], end: Int
        if plan.kind == .echoOut { source = whole; end = step } else { source = tones; end = at + Int(0.6 * Double(step)) }
        let begin = plan.kind == .echoOut ? 0 : max(0, at - step), length = end - begin
        guard length > 0 else { return }
        var hp = [Biquad.highPass(rate, 350), Biquad.highPass(rate, 350)], lp = [Biquad.lowPass(rate, 5000), Biquad.lowPass(rate, 5000)]
        var grain = [Float](repeating: 0, count: length * 2)
        let edge = Double(step) / 8
        for i in 0..<length where 2 * (begin + i) + 1 < source.count {
            let fade = Float(min(1, Double(i) / edge, Double(length - i) / edge))
            for c in 0..<2 { grain[2 * i + c] = lp[c].process(hp[c].process(source[2 * (begin + i) + c])) * fade }
        }
        let levels: [Float] = plan.kind == .echoOut ? [0.55, 0.36, 0.23, 0.14, 0.08, 0.04] : [0.30, 0.16, 0.08]
        for (k, g) in levels.enumerated() {
            let first = begin + (k + (plan.kind == .echoOut ? 0 : 1)) * step
            // each time a little further to one side
            let side: Float = k % 2 == 0 ? 0.75 : 1
            for i in 0..<length where 2 * (first + i) + 1 < mix.count { mix[2 * (first + i)] += grain[2 * i] * g * side; mix[2 * (first + i) + 1] += grain[2 * i + 1] * g * (1.75 - side) }
        }
    }

    func lanes(lead: Int, after: Int, points: Int = 240) -> [RenderedMix.Lane] {
        let all = lead + frames + after
        func lane(_ name: String, _ v: (SoundRoles.Gains) -> Double) -> RenderedMix.Lane {
            var e: [Float] = [], n: [Float] = []
            for p in 0..<points {
                let f = Int(Double(p) / Double(points - 1) * Double(all)) - lead
                e.append(f < 0 ? 1 : f >= frames ? 0 : Float(v(ending(f)))); n.append(f < 0 ? 0 : f >= frames ? 1 : Float(v(next(f))))
            }
            return .init(name: name, ending: e, next: n)
        }
        return [lane("Voice", \.lead), lane("Music", \.bed), lane("Drums", \.drums), lane("Bass", \.bass)]
    }
}

// MARK: - level

enum Level {
    /// Mean square without the lowest rumble, over both channels.
    static func meanSquare(_ x: [Float], rate: Int) -> Double { let b = blocks(x, rate: rate, size: max(1, x.count / 2)); return b.first ?? 0 }

    private static func blocks(_ x: [Float], rate: Int, size: Int) -> [Double] {
        var hp = [Biquad.highPass(rate, 60), Biquad.highPass(rate, 60)], out: [Double] = [], acc = 0.0, k = 0
        for i in 0..<(x.count / 2) {
            let l = Double(hp[0].process(x[2 * i])), r = Double(hp[1].process(x[2 * i + 1]))
            acc += (l * l + r * r) / 2; k += 1
            if k == size { out.append(acc / Double(size)); acc = 0; k = 0 }
        }
        if k > size / 2 { out.append(acc / Double(k)) }
        return out
    }
    private static func db(_ p: Double) -> Double { 10 * log10(p + 1e-10) }

    /// Moves the level toward a straight line from one song's to the other's, by −3 to +4 dB, over about two beats.
    static func smooth(_ x: inout [Float], rate: Int, beat: Double, from a: Double, to b: Double) {
        let size = max(1, Int(beat * Double(rate))), l = blocks(x, rate: rate, size: size)
        guard l.count > 3, a > 1e-7, b > 1e-7 else { return }
        var want = l.indices.map { i -> Double in
            let t = (Double(i) + 0.5) / Double(l.count), line = db(a) + (db(b) - db(a)) * t
            // a song that ends quietly may end quietly: only half of the difference is made up
            return min(max(0.6 * (line - db(l[i])), -3), 4)
        }
        want[0] = 0; want[want.count - 1] = 0
        let soft = want.indices.map { i in (want[max(i - 1, 0)] + 2 * want[i] + want[min(i + 1, want.count - 1)]) / 4 }
        let n = x.count / 2
        for i in 0..<n {
            let p = min(max(Double(i) / Double(size) - 0.5, 0), Double(soft.count - 1)), k = Int(p), f = p - Double(k)
            var g = soft[k] + (soft[min(k + 1, soft.count - 1)] - soft[k]) * f
            // nothing at the seams
            g *= min(1, Double(i) / Double(size), Double(n - 1 - i) / Double(size))
            let v = Float(pow(10, g / 20))
            x[2 * i] *= v; x[2 * i + 1] *= v
        }
    }

    /// Keeps peaks below −0.2 dB by turning the level down a moment before them.
    static func limit(_ x: inout [Float], rate: Int) {
        let top: Float = 0.977, n = x.count / 2, ahead = rate / 200
        guard x.contains(where: { abs($0) > top }) else { return }
        var need = [Float](repeating: 1, count: n)
        for i in 0..<n { let p = max(abs(x[2 * i]), abs(x[2 * i + 1])); if p > top { need[i] = top / p } }
        // backwards: down over 5 ms before a peak; forwards: up again over about 100 ms
        let attack = Float(1) / Float(ahead), release = Float(1) / Float(rate / 10)
        var g: Float = 1
        for i in stride(from: n - 1, through: 0, by: -1) { g = min(need[i], g + attack); need[i] = g }
        g = need.first ?? 1
        for i in 0..<n { g = min(need[i], g + release); x[2 * i] *= g; x[2 * i + 1] *= g }
    }

    static func check(_ x: [Float], rate: Int, beat: Double, from: Int, frames: Int, a: Double, b: Double) -> RenderedMix.Checks {
        var c = RenderedMix.Checks()
        let part = Array(x[(from * 2)..<min(x.count, (from + frames) * 2)])
        // a whole bar, or a quiet beat of the music itself would count as a hole
        let l = blocks(part, rate: rate, size: max(1, Int(beat * Double(rate)))).map(db)
        let bars = stride(from: 0, to: l.count - 3, by: 1).map { i in db((0..<4).reduce(0.0) { $0 + pow(10, l[i + $1] / 10) } / 4) }
        for i in bars.indices.dropFirst() { c.loudestStepDb = max(c.loudestStepDb, abs(bars[i] - bars[i - 1])) }
        for (i, v) in bars.enumerated() {
            let line = db(a) + (db(b) - db(a)) * (Double(i) + 2) / Double(max(l.count, 1))
            c.dipDb = min(c.dipDb, v - line); c.riseDb = max(c.riseDb, v - line)
        }
        c.peakDb = Double(20 * log10(max(x.reduce(0) { max($0, abs($1)) }, 1e-6)))
        return c
    }
}
