import Foundation

// AutoMix 3 ("Live Mix"), tried out in the AutoMix Lab app beside the engine Seemless uses. What it does like a
// DJ, and like Apple Music's AutoMix as far as Apple describes it: it joins songs on a phrase, bends their tempos
// onto one beat, hands over drums, bass and lead one after the other, waits for the singer to finish, and leaves
// alone what does not go together (an album in order, unrelated songs).
//
// The ideas of handing roles over in stages and of checking the result come from the project
// VertexSelection/automix-engine (LGPL-2.1). No code, model, number or data of it is used. See AUTOMIX.md.

public struct LiveMixPlan: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case matched, blend, echoOut, gapless
        public var label: String {
            switch self {
            case .matched: return "Beat-matched"
            case .blend: return "Soft blend"
            case .echoOut: return "Echo out"
            case .gapless: return "No mix"
            }
        }
    }
    public var kind: Kind
    /// Where in the ending song the overlap starts, and where in the next song (seconds of each song).
    public var outSec: Double
    public var inSec: Double
    /// Length of the overlap as it is heard.
    public var overlapSec: Double
    public var bars = 0
    /// The beat of the mix, as it is heard. Without a common beat a quarter of a second.
    public var beatSec = 0.25
    /// Speeds during the overlap (pitch unchanged).
    public var speedA = 1.0, speedB = 1.0
    /// Seconds of the ending song before the overlap in which it is brought to its speed.
    public var leadSec = 0.0
    /// Seconds after the overlap in which the next song returns to its own speed.
    public var returnSec = 0.0
    /// What was decided, for the user.
    public var notes: [String] = []
    /// Whether the ending song has somebody singing (or playing lead) over the overlap.
    public var hasLeadA = false, hasLeadB = false
    public init(kind: Kind, outSec: Double, inSec: Double, overlapSec: Double) { self.kind = kind; self.outSec = outSec; self.inSec = inSec; self.overlapSec = overlapSec }
}

public enum LiveMixPlanner {
    /// Both songs together are bent by this much at most (each by about half).
    static let maxGap = 0.10
    static let returnBars = 8.0

    public struct Context: Sendable {
        public var sameAlbumInOrder = false
        public var genreA: String?, genreB: String?
        /// The song follows itself (repeat): the cut may fall wherever it sounds best, as long as half the song is heard each time.
        public var repeating = false
        public init(sameAlbumInOrder: Bool = false, genreA: String? = nil, genreB: String? = nil, repeating: Bool = false) {
            self.repeating = repeating; self.sameAlbumInOrder = sameAlbumInOrder; self.genreA = genreA; self.genreB = genreB }
    }

    public static func plan(_ a: MixAnalysis, _ b: MixAnalysis, _ context: Context = Context()) -> LiveMixPlan {
        func gapless(_ why: String) -> LiveMixPlan {
            var p = LiveMixPlan(kind: .gapless, outSec: a.durationSec, inSec: 0, overlapSec: 0); p.notes = [why]; return p
        }
        if context.sameAlbumInOrder { return gapless("The songs follow each other on the same album, so they play as the album intends.") }
        if a.soundEndSec - a.soundStartSec < 30 || b.soundEndSec - b.soundStartSec < 30 { return gapless("One of the songs is too short for a mix.") }
        let ga = GenreProfile(own: [context.genreA].compactMap { $0 }), gb = GenreProfile(own: [context.genreB].compactMap { $0 })
        let strangers = ga.flatMap { x in gb.map { x.primary.broad || $0.primary.broad ? false : x.fit($0.primary).relation == .unrelated } } ?? false

        guard a.hasSteadyBeat, b.hasSteadyBeat, steady(a.outroDrift, a), steady(b.introDrift, b) else {
            if strangers { return gapless("The songs share neither a beat nor a genre, so the next one simply follows.") }
            return blend(a, b, "One of the songs has no steady beat to match, so they melt into each other: drums and bass leave first.")
        }
        // the tempo of one may be twice or half that of the other
        let octave = [1.0, 2.0, 0.5].min { abs(log($0 * b.bpm / a.bpm)) < abs(log($1 * b.bpm / a.bpm)) }!, gap = octave * b.bpm / a.bpm
        if abs(gap - 1) > maxGap {
            if strangers { return gapless("\(Int(a.bpm.rounded())) and \(Int(b.bpm.rounded())) BPM in unrelated genres do not go together, so the next song simply follows.") }
            return echoOut(a, b)
        }
        guard let c = choose(a, b, octave: octave, repeating: context.repeating) else { return blend(a, b, "The songs leave too little room for a beat-matched mix.") }

        var p = LiveMixPlan(kind: .matched, outSec: a.downbeatSec(c.outBar) + shift(a.outroDrift, a), inSec: max(0, b.downbeatSec(0) + Double(c.inBar) * b.barSec / octave + shift(b.introDrift, b)), overlapSec: 0)
        // a small difference is taken by the song that leaves; a larger one is shared
        let shared = abs(gap - 1) > 0.02
        p.speedA = shared ? gap.squareRoot() : gap
        p.speedB = shared ? 1 / gap.squareRoot() : 1
        p.beatSec = a.beatSec / p.speedA
        p.bars = c.bars; p.overlapSec = Double(c.bars) * 4 * p.beatSec
        if abs(p.speedA - 1) > 0.001 { p.leadSec = min(4 * a.barSec, max(0, p.outSec - a.soundStartSec - 5)) }
        if abs(p.speedB - 1) > 0.001 { p.returnSec = returnBars * 4 * p.beatSec }
        p.hasLeadA = c.voiceA > 0.35; p.hasLeadB = c.voiceB > 0.35

        p.notes.append("\(c.bars) bars on one beat at \(Int((60 / p.beatSec).rounded())) BPM\(octave != 1 ? ", counted in \(octave > 1 ? "double" : "half") time" : "").")
        if shared { p.notes.append("Both tempos bend a little (\(percent(p.speedA)) and \(percent(p.speedB))), and the next song returns to its own within \(Int(returnBars)) bars. The pitch stays.") }
        else if abs(gap - 1) > 0.001 { p.notes.append("The ending song bends its tempo by \(percent(p.speedA)). The pitch stays.") }
        if c.onPhrase { p.notes.append("The songs change places at the start of a phrase.") }
        if c.arrival > 0.4 { p.notes.append("The next song’s full sound arrives exactly then.") }
        p.notes.append(MixPlanner.keyFit(a, b) >= 0.7 ? "The keys go together." : "The keys differ, so the melodies overlap only briefly.")
        return p
    }

    static func percent(_ s: Double) -> String { "\(s > 1 ? "+" : "−")\(String(format: "%.1f", abs(s - 1) * 100)) %" }
    private static func steady(_ d: MixAnalysis.BeatDrift?, _ m: MixAnalysis) -> Bool { d.map { $0.scatterSec <= m.beatSec * 0.1 } ?? true }
    private static func shift(_ d: MixAnalysis.BeatDrift?, _ m: MixAnalysis) -> Double { d.flatMap { abs($0.shiftSec) < m.beatSec * 0.25 ? $0.shiftSec : nil } ?? 0 }

    struct Choice { var outBar = 0, inBar = 0, bars = 8, score = -Double.infinity, voiceA = 0.0, voiceB = 0.0, arrival = 0.0, onPhrase = false }

    /// Every sensible pair of places over 16, 8 and 4 bars. The middle of the overlap is where the songs change
    /// places, so that is what has to fall on a phrase in both, and where the next song should open up.
    /// `octave`: how many bars of the mix one bar of the next song lasts (2: it is counted twice as fast).
    static func choose(_ a: MixAnalysis, _ b: MixAnalysis, octave: Double = 1, repeating: Bool = false) -> Choice? {
        let barA = a.barSec, barB = b.barSec / octave
        guard barA > 0, barB > 0 else { return nil }
        let last = Int(((a.soundEndSec - a.firstDownbeatSec) / barA + 0.25).rounded(.down))
        let earliest = max(Int((20 / barA).rounded(.up)), last / 2)
        var first = 0
        while b.firstDownbeatSec + Double(first) * barB < b.soundStartSec - 0.05 { first += 1 }
        let keys = MixPlanner.keyFit(a, b)
        let phraseA = a.phrasePhase ?? 0, trustA = 0.5 + (a.phraseConfidence ?? 0) / 2
        let phraseB = b.phrasePhase ?? 0, trustB = 0.5 + (b.phraseConfidence ?? 0) / 2
        func onPhrase(_ bar: Int, _ phase: Int) -> Double { let r = (((bar - phase) % 8) + 8) % 8; return r == 0 ? 1 : r == 4 ? 0.45 : 0 }
        // the next song's own bars, whatever it is counted in
        func own(_ bar: Int) -> Int { Int((Double(bar) / octave).rounded(.down)) }
        func at(_ x: [Double]?, _ i: Int, _ none: Double) -> Double { x.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? none }
        func mean(_ r: Range<Int>, _ f: (Int) -> Double) -> Double { r.isEmpty ? 0 : r.reduce(0) { $0 + f($1) } / Double(r.count) }
        /// How well the song goes on from bar `x` to bar `y` of itself: loudness, bass and voice before and after the change, 0…1.
        func alike(_ x: Int, _ y: Int) -> Double {
            var d = 0.0
            for k in -2..<4 {
                d += min(abs(at(a.barEnergyDb, x + k, -60) - at(b.barEnergyDb, y + k, -60)) / 10, 1) + min(abs(at(a.barBassShare, x + k, 0) - at(b.barBassShare, y + k, 0)) * 2, 1)
                    + min(abs(at(a.barVocal, x + k, 0) - at(b.barVocal, y + k, 0)), 1)
            }
            return 1 - d / 18
        }
        let loudA = a.barEnergyDb.sorted().dropFirst(a.barEnergyDb.count * 6 / 10).first ?? -20

        var best: Choice?
        for bars in [16, 8, 4] {
            let half = bars / 2
            guard last - bars >= earliest else { continue }
            for o in earliest...(last - bars) {
                let pa = onPhrase(o + half, phraseA)
                guard pa > 0 else { continue }
                // loud bars of the ending song nobody will hear
                let lost = ((o + bars)..<max(o + bars, last)).reduce(0.0) { $0 + min(max((at(a.barEnergyDb, $1, -60) - (loudA - 10)) / 8, 0), 1) }
                if !repeating && lost > 16 { continue }
                let voiceA = mean(o..<(o + half)) { at(a.barVocal, $0, 0) }, cutA = mean((o + half)..<(o + bars)) { at(a.barVocal, $0, 0) }
                let thinA = mean(o..<(o + half)) { min(max((loudA - 8 - at(a.barEnergyDb, $0, -60)) / 12, 0), 1) }
                // a repeated song may come in anywhere that leaves half of it to be heard
                let latest = repeating ? min(o + half - Int((Double(last) / 2).rounded(.up)), last - bars) : first + 16
                guard latest >= first else { continue }
                for i in first...latest {
                    let pb = onPhrase(own(i + half), octave == 1 ? phraseB : 0)
                    guard pb > 0 || i == first else { continue }
                    let before = mean(i..<(i + half)) { at(b.barEnergyDb, own($0), -60) }, after = mean((i + half)..<(i + half + 4)) { at(b.barEnergyDb, own($0), -60) }
                    let arrival = min(max((after - before) / 8, 0), 1)
                    let heldB = mean(i..<(i + half)) { at(b.barVocal, own($0), 0) }
                    var s = 0.35 * pa * trustA + 0.35 * pb * trustB + 0.4 * arrival
                    s -= 0.05 * lost + 0.5 * cutA + 0.55 * heldB + 0.3 * thinA + 0.02 * Double(i - first)
                    if repeating {
                        // a skipped bar costs little; what counts is that the song goes on as if nothing had happened
                        s += 0.045 * lost + 0.017 * Double(i - first) - 0.4 * arrival
                        s += 0.9 * alike(o + half, i + half) - 0.25 * max(0, thinA)
                    }
                    s += bars == 8 ? 0.1 : bars == 16 ? (keys >= 0.8 ? 0.1 : -0.25) : (keys < 0.5 ? 0.12 : -0.08)
                    if s > (best?.score ?? -.infinity) + 1e-9 {
                        best = Choice(outBar: o, inBar: i, bars: bars, score: s, voiceA: max(voiceA, cutA), voiceB: heldB, arrival: arrival, onPhrase: pa == 1 && pb == 1)
                    }
                }
            }
        }
        return best
    }

    /// Without a common beat: 4 to 8 seconds, longer where the ending song fades by itself.
    static func blend(_ a: MixAnalysis, _ b: MixAnalysis, _ why: String) -> LiveMixPlan {
        let fading = max(0, a.soundEndSec - a.outroStartSec), length = min(max(fading, 4), 8)
        var p = LiveMixPlan(kind: .blend, outSec: max(a.soundEndSec - length, a.soundStartSec + 10), inSec: b.soundStartSec, overlapSec: length)
        p.notes = [why]
        return p
    }

    /// Tempos too far apart: the ending song stops on a phrase, its last beat echoes away, and the next one starts on that beat.
    static func echoOut(_ a: MixAnalysis, _ b: MixAnalysis) -> LiveMixPlan {
        let last = Int(((a.soundEndSec - a.firstDownbeatSec) / a.barSec + 0.1).rounded(.down)), phase = a.phrasePhase ?? 0
        let from = max(Int((20 / a.barSec).rounded(.up)), last - 24)
        let loud = a.barEnergyDb.max() ?? -20
        var best = last, top = -Double.infinity
        for e in from...max(from, last) {
            let r = (((e - phase) % 8) + 8) % 8, before = a.barEnergyDb.indices.contains(e - 1) ? a.barEnergyDb[e - 1] : -60
            let sings = a.barVocal.flatMap { $0.indices.contains(e) ? $0[e] : nil } ?? 0
            let s = (r == 0 ? 1 : r == 4 ? 0.5 : 0) - 0.04 * Double(last - e) - min(max((loud - 10 - before) / 10, 0), 1.5) - 0.5 * sings
            if s > top { top = s; best = e }
        }
        var first = 0
        while b.downbeatSec(first) < b.soundStartSec - 0.05 { first += 1 }
        var p = LiveMixPlan(kind: .echoOut, outSec: a.downbeatSec(best) + shift(a.outroDrift, a), inSec: max(0, b.downbeatSec(first) + shift(b.introDrift, b)), overlapSec: 2 * a.barSec)
        p.beatSec = a.beatSec; p.bars = 2
        p.notes = ["\(Int(a.bpm.rounded())) and \(Int(b.bpm.rounded())) BPM are too far apart to share a beat. The ending song stops on a phrase and echoes away while the next one starts."]
        return p
    }
}
