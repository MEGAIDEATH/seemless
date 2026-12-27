import Foundation

// AutoMix version 2: what a DJ listens for before joining two songs. Where phrases begin, where somebody
// sings, whether the beat drifts, and how far each song can be bent to meet the other.
//
// The goals (phrase alignment, waiting for a gap in the vocals, handing over the bass, returning to the
// song's tempo gradually, rejecting a drifting grid) are those described by the project
// VertexSelection/automix-engine (LGPL-2.1, Python). No code, model or data of it is used: everything
// here is written for Seemless from ordinary signal processing. It separates no stems; "vocal activity"
// is an estimate from the voice's frequency range. See AUTOMIX.md.

/// Energy in the voice's range (300 Hz–3.4 kHz) in 10 ms blocks, in the middle and at the sides of the
/// stereo picture. Lead vocals sit in the middle and move at the speed of syllables.
final class VoiceRange {
    private let block: Int
    private var hp: [Biquad], lp: [Biquad]
    private var acc = (0.0, 0.0), k = 0
    private(set) var mid: [Float] = [], side: [Float] = []

    init(sampleRate: Int) {
        block = max(1, sampleRate / 100)
        hp = [Biquad.highPass(sampleRate, 300), Biquad.highPass(sampleRate, 300)]
        lp = [Biquad.lowPass(sampleRate, 3400), Biquad.lowPass(sampleRate, 3400)]
    }

    func push(_ x: UnsafePointer<Float>, frames: Int, channels: Int) {
        for i in 0..<frames {
            let l = x[i * channels], r = channels > 1 ? x[i * channels + 1] : l
            let m = Double(lp[0].process(hp[0].process((l + r) * 0.5)))
            acc.0 += m * m
            if channels > 1 { let s = Double(lp[1].process(hp[1].process((l - r) * 0.5))); acc.1 += s * s }
            k += 1
            if k == block {
                mid.append(Float(acc.0 / Double(block))); side.append(Float(acc.1 / Double(block)))
                acc = (0, 0); k = 0
            }
        }
    }

    /// 0…1 for each bar, relative to the song's own quietest and busiest bars. All 0 when the bars hardly
    /// differ (nothing to choose between).
    func perBar(start: Double, step: Double, bars: Int, beatSec: Double) -> [Double] {
        guard bars > 0 else { return [] }
        let bs = 0.01
        var raw: [Double] = []
        for bar in 0..<bars {
            let a = max(0, Int((start + Double(bar) * step) / bs)), b = min(mid.count, Int((start + Double(bar + 1) * step) / bs))
            guard b - a > 10 else { raw.append(0); continue }
            var m = 0.0, s = 0.0, move = 0.0, n = 0.0
            for i in a..<b {
                m += Double(mid[i]); s += Double(side[i])
                guard i >= a + 5 else { continue }
                // drum hits move the level too: leave out what happens on the beat grid
                if beatSec > 0 {
                    let half = beatSec / 2
                    let off = ((Double(i) * bs - start) / half).rounded(.toNearestOrAwayFromZero) * half - (Double(i) * bs - start)
                    if abs(off) < 0.045 { continue }
                }
                move += min(12, abs(10 * log10((Double(mid[i]) + 1e-9) / (Double(mid[i - 5]) + 1e-9)))); n += 1
            }
            let level = 10 * log10(m / Double(b - a) + 1e-9)
            let centre = m / (m + s + 1e-12)
            // the level counts most, movement and position tell a voice from a held chord
            raw.append(level + 6 * centre + (n > 0 ? 1.5 * min(4, move / n) : 0))
        }
        let sorted = raw.sorted()
        let low = sorted[Int(Double(sorted.count - 1) * 0.1)], high = sorted[Int((Double(sorted.count - 1) * 0.9).rounded())]
        guard high - low > 3 else { return [Double](repeating: 0, count: bars) }
        return raw.map { min(max(($0 - low) / (high - low), 0), 1) }
    }
}

extension Biquad {
    static func lowPass(_ sr: Int, _ hz: Double, q: Double = 1 / 2.0.squareRoot()) -> Biquad {
        let w = 2 * Double.pi * min(hz, Double(sr) * 0.45) / Double(sr), alpha = sin(w) / (2 * q), cs = cos(w)
        let a0 = 1 + alpha
        return Biquad((1 - cs) / 2 / a0, (1 - cs) / a0, (1 - cs) / 2 / a0, -2 * cs / a0, (1 - alpha) / a0)
    }
}

enum PhraseFinder {
    /// Songs change at the start of an 8-bar phrase: a new instrument, a verse, a break. The phase whose
    /// bars bring the most change wins.
    static func phase(energyDb e: [Double], bassShare b: [Double], vocal v: [Double]) -> (phase: Int, confidence: Double) {
        let n = min(e.count, b.count, v.count)
        guard n >= 24 else { return (0, 0) }
        func mean(_ x: [Double], _ r: Range<Int>) -> Double { var s = 0.0; for i in r { s += x[i] }; return s / Double(r.count) }
        var sum = [Double](repeating: 0, count: 8), count = [Double](repeating: 0, count: 8)
        for i in 4..<(n - 3) {
            let after = i..<min(i + 4, n), before = (i - 4)..<i
            // compared with the bars around it only at the boundary itself, so a slow rise counts little
            let jump = min(abs(e[i] - e[i - 1]), 12) / 6 + abs(b[i] - b[i - 1]) * 3 + abs(v[i] - v[i - 1])
            let lasting = min(abs(mean(e, after) - mean(e, before)), 12) / 6 + abs(mean(b, after) - mean(b, before)) * 3 + abs(mean(v, after) - mean(v, before))
            sum[i % 8] += jump * lasting; count[i % 8] += 1
        }
        let s = (0..<8).map { count[$0] > 0 ? sum[$0] / count[$0] : 0 }
        var best = 0
        for i in 1..<8 where s[i] > s[best] { best = i }
        let others = (0..<8).filter { $0 != best }.map { s[$0] }
        let second = others.max() ?? 0
        guard s[best] > 0.05 else { return (0, 0) }
        return (best, min(max((s[best] - second) / s[best], 0), 1))
    }

    static func drift(_ shift: [Double]) -> MixAnalysis.BeatDrift? {
        guard shift.count >= 8 else { return nil }
        let m = shift.sorted()[shift.count / 2]
        let scatter = shift.map { abs($0 - m) }.sorted()[shift.count / 2]
        return MixAnalysis.BeatDrift(shiftSec: m, scatterSec: scatter)
    }
}

public enum TransitionPlanner {
    /// The longest a transition's tempo change may take, and how far one song is bent at most.
    static let returnSec = 6.5
    static let maxGap = 0.10

    struct Choice { var outBar: Int; var inBar: Int; var bars: Int; var score: Double; var clash: Double }

    /// A transition for the app: the shared planner decides whether and how the songs can be joined;
    /// for a beat-matched mix the places are then chosen by ear, as it were.
    public static func plan(_ a: MixAnalysis, _ b: MixAnalysis, sameAlbumInOrder: Bool, prefs: MixPreferences = MixPreferences()) -> MixPlan {
        var wide = prefs
        wide.maxStretch = max(prefs.maxStretch, maxGap)
        let base = MixPlanner.plan(a, b, sameAlbumInOrder: sameAlbumInOrder, prefs: wide)
        guard base.style == .beatMatched else { return base }
        func fallback(_ why: MixBypass) -> MixPlan {
            var p = prefs; p.style = .crossfade
            let c = MixPlanner.plan(a, b, sameAlbumInOrder: false, prefs: p)
            let text = "Crossfade of \(String(format: "%.0f", c.overlapSec)) s: " + why.label.prefix(1).lowercased() + why.label.dropFirst()
            return MixPlan(style: c.style, bypass: why, outStartSec: c.outStartSec, inStartSec: c.inStartSec, overlapSec: c.overlapSec, stretch: 1, bassSwap: false,
                           compatibility: c.compatibility, explanation: text)
        }
        // a beat that wanders by more than a tenth cannot be laid over another one
        if let d = a.outroDrift, d.scatterSec > a.beatSec * 0.1 { return fallback(.unsteadyEnd) }
        if let d = b.introDrift, d.scatterSec > b.beatSec * 0.1 { return fallback(.unsteadyStart) }
        guard let c = choose(a, b) else { return fallback(.tooShort) }

        // Small differences: the ending song adapts, which is hidden by its fading out. Larger ones are
        // shared, so neither song is bent far.
        let gap = base.stretch
        let share = abs(gap - 1) <= 0.025
        let sA = share ? gap : gap.squareRoot(), sB = share ? 1 : 1 / gap.squareRoot()
        let shiftA = usable(a.outroDrift, a), shiftB = usable(b.introDrift, b)
        let out = a.downbeatSec(c.outBar) + shiftA
        let into = max(b.downbeatSec(c.inBar) + shiftB, 0)
        let overlap = Double(c.bars) * a.barSec / sA
        let lead = abs(sA - 1) > 0.002 ? min(2 * a.barSec, max(0, out - a.soundStartSec)) : 0

        func avg(_ x: [Double], _ from: Int) -> Double { let s = x.dropFirst(max(0, from)).prefix(c.bars); return s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count) }
        let swap = avg(a.barBassShare, c.outBar) > 0.25 && avg(b.barBassShare, c.inBar) > 0.25

        var why = "\(c.bars)-bar beat-matched mix at \(String(format: "%.0f", a.bpm * sA)) BPM"
        func percent(_ s: Double) -> String { "\(s > 1 ? "+" : "−")\(String(format: "%.1f", abs(s - 1) * 100)) %" }
        if abs(sA - 1) > 0.002 { why += share ? ", the ending song's tempo \(percent(sA))" : ", tempos meeting in the middle (\(percent(sA)) and \(percent(sB)))" }
        if (a.phraseConfidence ?? 0) > 0.15 { why += ", from the start of a phrase" }
        if swap { why += ", basslines exchanged" }
        why += c.clash < 0.15 ? ", clear of overlapping vocals" : ""
        let keys = MixPlanner.keyFit(a, b)
        why += ". Keys \(keys >= 0.8 ? "compatible" : keys >= 0.5 ? "related" : "distant")."
        var p = MixPlan(style: .beatMatched, bypass: nil, outStartSec: out, inStartSec: into, overlapSec: overlap, stretch: sA, bassSwap: swap,
                        compatibility: min(max(base.compatibility - 0.2 * c.clash, 0), 1), explanation: why)
        p.stretchIn = sB; p.leadSec = lead; p.returnSec = abs(sB - 1) > 1e-4 ? returnSec : 0
        return p
    }

    private static func usable(_ d: MixAnalysis.BeatDrift?, _ m: MixAnalysis) -> Double {
        guard let d, abs(d.shiftSec) < m.beatSec * 0.25 else { return 0 }
        return d.shiftSec
    }

    /// Compares the sensible places: where the ending song may start to leave (near its end, on a
    /// phrase), where the next one may come in (its first phrases), over 4, 8 or 16 bars.
    static func choose(_ a: MixAnalysis, _ b: MixAnalysis) -> Choice? {
        let barA = a.barSec, barB = b.barSec
        guard barA > 0, barB > 0 else { return nil }
        let lastBar = Int(((a.soundEndSec - a.firstDownbeatSec) / barA + 0.25).rounded(.down))
        let outroBar = Int(((a.outroStartSec - a.firstDownbeatSec) / barA).rounded())
        // half of the song at least is always heard, and never less than what the shared planner asks for
        let earliest = max(Int((20 / barA).rounded(.up)), lastBar / 2)
        var first = 0
        while b.downbeatSec(first) < b.soundStartSec - 0.05 { first += 1 }
        let introBar = max(first, Int(((b.introEndSec - b.firstDownbeatSec) / barB).rounded()))
        let latestIn = max(first, min(introBar, first + 16))

        let va = a.barVocal ?? [], vb = b.barVocal ?? []
        func at(_ x: [Double], _ i: Int, _ none: Double) -> Double { x.indices.contains(i) ? x[i] : none }
        let quiet = a.barEnergyDb.min() ?? -60
        let phraseA = a.phrasePhase ?? 0, confA = a.phraseConfidence ?? 0
        let phraseB = b.phrasePhase ?? 0, confB = b.phraseConfidence ?? 0
        func off(_ bar: Int, _ phase: Int) -> Int { (((bar - phase) % 8) + 8) % 8 }

        var best: Choice?
        for bars in [16, 8, 4] {
            guard lastBar - bars >= earliest else { continue }
            for outBar in earliest...(lastBar - bars) where off(outBar, phraseA) % 4 == 0 {
                // what is given up of the ending song: loud bars after the overlap
                var lost = 0.0
                for i in (outBar + bars)..<max(outBar + bars, lastBar) { lost += min(max((at(a.barEnergyDb, i, quiet) - (quiet + 6)) / 12, 0), 1) }
                if lost > 12 { continue }
                for inBar in first...latestIn where off(inBar, phraseB) % 4 == 0 || inBar == first {
                    var clash = 0.0, weight = 0.0
                    for i in 0..<bars {
                        let x = (Double(i) + 0.5) / Double(bars)
                        // both are heard about equally only in the middle
                        let w = sin(x * .pi)
                        clash += w * at(va, outBar + i, 0) * at(vb, inBar + i, 0); weight += w
                    }
                    clash /= max(weight, 1e-9)
                    var score = 1.0
                    score -= 1.2 * clash
                    score -= 0.06 * lost
                    score -= 0.02 * Double(inBar - first)
                    // leaving on a phrase, and the next song's first full section arriving as this one is gone
                    if off(outBar, phraseA) != 0 { score -= 0.1 + 0.2 * confA }
                    if off(inBar, phraseB) != 0 { score -= 0.03 + 0.12 * confB }
                    if inBar + bars == introBar { score += 0.2 } else if inBar + bars < introBar { score -= 0.02 * Double(introBar - inBar - bars) }
                    if outBar <= outroBar && outBar + bars >= outroBar { score += 0.05 }
                    score += bars == 8 ? 0.08 : (bars == 16 ? (lastBar - outroBar >= 12 || introBar - first >= 12 ? 0.12 : 0) : -0.1)
                    if best == nil || score > best!.score + 1e-9 { best = Choice(outBar: outBar, inBar: inBar, bars: bars, score: score, clash: clash) }
                }
            }
        }
        return best
    }
}
