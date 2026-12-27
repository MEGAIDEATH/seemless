import Foundation

// Port of loopengine AutoMix.kt, AutoMixRender.kt and Wsola.kt: per-track analysis (beat grid,
// downbeats, key, bar energy), transition planning (beat-matched mix, crossfade or none, with the
// reason) and the transition renderer (equal-power curves, WSOLA tempo match of the outgoing song,
// bass exchange). Transitions are sample-accurate parts of the rendered stream, never timer-driven.
//
// Version 2 (iOS only) adds phrase boundaries, vocal activity and local beat drift to the analysis
// (TransitionPlanner.swift) and gradual tempo changes of both songs to the renderer. The values and the
// plan shared with Kotlin are unchanged.

public let mixAnalysisVersion = 2

public struct MixAnalysis: Codable, Equatable, Sendable {
    public var version: Int = mixAnalysisVersion
    public var durationSec: Double
    public var soundStartSec: Double
    public var soundEndSec: Double
    public var bpm: Double
    public var tempoStability: Double
    public var firstBeatSec: Double
    public var downbeatPhase: Int
    public var downbeatConfidence: Double
    public var keyRoot: Int
    public var keyMinor: Bool
    public var keyConfidence: Double
    public var barEnergyDb: [Double]
    public var barBassShare: [Double]
    public var barMidBusy: [Double]
    public var introEndSec: Double
    public var outroStartSec: Double

    // MARK: version 2
    /// How busy the voice range is in each bar, 0…1 within this song (an estimate, not a detector).
    public var barVocal: [Double]?
    /// Which bars (counted from `firstDownbeatSec`, modulo 8) start a phrase, and how clear that is (0…1).
    public var phrasePhase: Int?
    public var phraseConfidence: Double?
    /// The beats near the start and the end compared with the grid of the whole song: mean shift and
    /// scatter in seconds. A song played by people drifts; the grid is then moved, or not trusted.
    public var introDrift: BeatDrift?
    public var outroDrift: BeatDrift?

    public struct BeatDrift: Codable, Equatable, Sendable {
        public var shiftSec: Double
        public var scatterSec: Double
        public init(shiftSec: Double, scatterSec: Double) { self.shiftSec = shiftSec; self.scatterSec = scatterSec }
    }

    public var beatSec: Double { bpm > 0 ? 60 / bpm : 0 }
    public var barSec: Double { beatSec * 4 }
    public var hasSteadyBeat: Bool { bpm > 0 && tempoStability >= 0.6 }
    public var firstDownbeatSec: Double { firstBeatSec + Double(downbeatPhase) * beatSec }
    public func downbeatSec(_ bar: Int) -> Double { firstDownbeatSec + Double(bar) * barSec }

    /// Distance on the circle of fifths (0 = same or relative key, 1 = neighbours).
    public func keyDistance(_ o: MixAnalysis) -> Int {
        func camelot(_ root: Int, _ minor: Bool) -> Int { (minor ? root * 7 + 9 : root * 7) % 12 }
        let d = abs(camelot(keyRoot, keyMinor) - camelot(o.keyRoot, o.keyMinor)) % 12
        return min(d, 12 - d)
    }
}

enum UsableLength {
    static func silenceDb(_ f: AudioFeatures) -> Float {
        let sorted = f.rmsDb.sorted()
        let loud = sorted[min(kTrunc(Double(sorted.count) * 0.95), sorted.count - 1)]
        return max(-65, loud - 45)
    }
    static func lastAudibleHop(_ f: AudioFeatures) -> Int {
        if f.frames == 0 { return -1 }
        let th = silenceDb(f)
        var i = f.frames - 1
        while i >= 0 { if f.rmsDb[i] > th { return i }; i -= 1 }
        return -1
    }
}

public enum MixAnalyzer {
    private static let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    public static func analyze(_ factory: PcmSourceFactory, cancel: CancellationFlag? = nil) throws -> MixAnalysis {
        let src = try factory()
        defer { src.close() }
        let sr = src.sampleRate, ch = src.channels
        let decim = max(1, sr / 22050), ar = sr / decim
        let ex = FeatureExtractor(sampleRate: ar, frameSize: 2048, hop: 256)
        let dm = Decimator(factor: decim)
        var buf = [Float](repeating: 0, count: 8192 * ch), mono = [Float](repeating: 0, count: 8192), dec = [Float](repeating: 0, count: 8192)
        var read: Int64 = 0
        let fine = FineOnsets(ar)
        let voice = VoiceRange(sampleRate: sr)
        while true {
            if cancel?.isCancelled == true { throw AnalysisCancelledError() }
            let n = try buf.withUnsafeMutableBufferPointer { try src.read(into: $0.baseAddress!, maxFrames: 8192) }
            if n <= 0 { break }
            for i in 0..<n { var s: Float = 0; for c in 0..<ch { s += buf[i * ch + c] }; mono[i] = s / Float(ch) }
            let d = mono.withUnsafeBufferPointer { m in dec.withUnsafeMutableBufferPointer { dm.process(m.baseAddress!, count: n, out: $0.baseAddress!) } }
            dec.withUnsafeBufferPointer { ex.push($0.baseAddress!, count: d) }
            fine.push(dec, d)
            buf.withUnsafeBufferPointer { voice.push($0.baseAddress!, frames: n, channels: ch) }
            read += Int64(n)
        }
        let f = ex.finish()
        let dur = Double(read) / Double(sr)
        let hop = f.hopSeconds
        let centre = 1024.0 / Double(ar)
        func timeOf(_ frame: Double) -> Double { frame * hop + centre }
        let silence = UsableLength.silenceDb(f)
        let first = (0..<f.frames).first { f.rmsDb[$0] > silence } ?? 0
        let last = max(UsableLength.lastAudibleHop(f), first)
        let grid = BeatTracker.track(f)

        var bpm = 0.0, stability = 0.0, b0 = 0.0
        var introDrift: MixAnalysis.BeatDrift?, outroDrift: MixAnalysis.BeatDrift?
        if grid.beats.count >= 16 && grid.periodHops > 0 {
            let ts = grid.beats.map { timeOf(Double($0)) }
            let k0 = ts.indices.map(Double.init)
            let n = Double(ts.count)
            let mk = k0.reduce(0, +) / n, mt = ts.reduce(0, +) / n
            var num = 0.0, den = 0.0
            for i in ts.indices { num += (k0[i] - mk) * (ts[i] - mt); den += (k0[i] - mk) * (k0[i] - mk) }
            let period = num / den
            b0 = mt - period * mk
            let resid = ts.indices.map { abs(ts[$0] - (b0 + period * k0[$0])) }.sorted()
            let median = resid[resid.count / 2]
            bpm = 60 / period
            stability = min(max(Double(ts.indices.filter { resid[$0] < 0.02 + 0.05 * period }.count) / n, 0), 1) * exp(-median / 0.03)
            if stability < 0.3 { bpm = 0 }
            if bpm > 0 {
                let shift = ts.indices.map { ts[$0] - (b0 + period * k0[$0]) }
                introDrift = PhraseFinder.drift(Array(shift.prefix(48)))
                outroDrift = PhraseFinder.drift(Array(shift.suffix(48)))
            }
            if bpm > 0 { b0 = fine.alignPhase(b0, period, timeOf(Double(first)), timeOf(Double(last))) }
        }
        let beatSec = bpm > 0 ? 60 / bpm : 0

        var phase = 0, phaseConf = 0.0
        if bpm > 0 {
            var lowOnset = [Double](repeating: 0, count: 4), chordChange = [Double](repeating: 0, count: 4)
            var k = 0
            while true {
                let t = b0 + Double(k) * beatSec
                if t > timeOf(Double(last)) { break }
                if t >= timeOf(Double(first)) {
                    let after = min(max(kRound((t + centre * 1.05 - centre) / hop), 1), f.frames - 1)
                    let before = min(max(kRound((t - centre * 1.05 - centre) / hop), 0), f.frames - 1)
                    var low = 0.0
                    for b in 0..<4 { low += max(0, Double(f.bandsDb[after * f.bandCount + b] - f.bandsDb[before * f.bandCount + b])) }
                    var dot = 0.0
                    for c in 0..<12 { dot += Double(f.chroma[after * 12 + c] * f.chroma[before * 12 + c]) }
                    let p = ((k % 4) + 4) % 4
                    lowOnset[p] += low; chordChange[p] += 1 - dot
                }
                k += 1
            }
            let ls = lowOnset.reduce(0, +), cs = chordChange.reduce(0, +)
            let score = (0..<4).map { lowOnset[$0] / (ls + 1e-9) + chordChange[$0] / (cs + 1e-9) }
            var best = 0
            for i in 1..<4 where score[i] > score[best] { best = i }
            phase = best
            let sorted = score.sorted(by: >)
            phaseConf = min(max((sorted[0] - sorted[1]) / (sorted[0] + 1e-9) * 4, 0), 1)
        }

        var prof = [Double](repeating: 0, count: 12)
        if first <= last { for i in first...last where f.rmsDb[i] > silence { for c in 0..<12 { prof[c] += Double(f.chroma[i * 12 + c]) } } }
        var bestKey = 0, bestMinor = false, bestR = -2.0, second = -2.0
        for isMinor in [false, true] {
            for r in 0..<12 {
                let ref = isMinor ? minor : major
                let c = corr(prof) { ref[($0 - r + 12) % 12] }
                if c > bestR { second = bestR; bestR = c; bestKey = r; bestMinor = isMinor } else if c > second { second = c }
            }
        }
        let keyConf = min(max((bestR - second) * 5, 0), 1)

        let barSec = beatSec * 4
        let firstDown = bpm > 0 ? b0 + Double(phase) * beatSec : timeOf(Double(first))
        let step = bpm > 0 ? barSec : 2.0
        var energies: [Double] = [], bass: [Double] = [], mids: [Double] = []
        var t = firstDown
        while t + step <= timeOf(Double(f.frames) - 1) {
            let a = min(max(kTrunc((t - centre) / hop), 0), f.frames - 1)
            let b = min(max(kTrunc((t + step - centre) / hop), a + 1), f.frames)
            var p = 0.0, low = 0.0, all = 0.0, mid = 0.0
            for i in a..<b {
                p += pow(10, Double(f.rmsDb[i]) / 10)
                for band in 0..<f.bandCount {
                    let v = Double(f.bandsDb[i * f.bandCount + band])
                    let e = pow(10, v / 10)
                    all += e
                    if band < 6 { low += e }
                    if (12...22).contains(band) {
                        mid += e * (i > a ? Double(abs(f.bandsDb[i * f.bandCount + band] - f.bandsDb[(i - 1) * f.bandCount + band])) / 6 : 0)
                    }
                }
            }
            energies.append(10 * log10(p / Double(b - a) + 1e-12))
            bass.append(all > 0 ? low / all : 0)
            mids.append(all > 0 ? min(max(mid / all, 0), 1) : 0)
            t += step
        }
        let sortedE = energies.sorted()
        let typical = sortedE.isEmpty ? -60 : sortedE[min(kTrunc(Double(sortedE.count) * 0.6), sortedE.count - 1)]
        let introBars = max(energies.firstIndex { $0 >= typical - 4 } ?? -1, 0)
        let outroBars = energies.lastIndex { $0 >= typical - 4 }.map { $0 + 1 } ?? energies.count
        let vocal = voice.perBar(start: firstDown, step: step, bars: energies.count, beatSec: beatSec)
        var m = MixAnalysis(durationSec: dur, soundStartSec: timeOf(Double(first)) - centre, soundEndSec: min(timeOf(Double(last)) + centre, dur),
                           bpm: bpm, tempoStability: stability, firstBeatSec: b0, downbeatPhase: phase, downbeatConfidence: phaseConf,
                           keyRoot: bestKey, keyMinor: bestMinor, keyConfidence: keyConf, barEnergyDb: energies, barBassShare: bass, barMidBusy: mids,
                           introEndSec: firstDown + Double(introBars) * step, outroStartSec: firstDown + Double(outroBars) * step)
        m.barVocal = vocal
        if bpm > 0 {
            let p = PhraseFinder.phase(energyDb: energies, bassShare: bass, vocal: vocal)
            m.phrasePhase = p.phase; m.phraseConfidence = p.confidence
        }
        m.introDrift = introDrift; m.outroDrift = outroDrift
        return m
    }

    /// Energy in ≈3 ms blocks (full band and below ≈150 Hz) for placing the grid on the attacks.
    private final class FineOnsets {
        let sr: Int, block: Int
        private var all: [Float] = [], low: [Float] = []
        private var accA = 0.0, accL = 0.0, k = 0, lp = 0.0
        private let a: Double
        init(_ sr: Int) { self.sr = sr; block = max(16, sr / 344); a = 1 - exp(-2 * Double.pi * 150 / Double(sr)); all.reserveCapacity(1 << 14); low.reserveCapacity(1 << 14) }
        func push(_ x: [Float], _ count: Int) {
            for i in 0..<count {
                let v = Double(x[i])
                lp += a * (v - lp)
                accA += v * v; accL += lp * lp
                k += 1
                if k == block {
                    all.append(Float(accA / Double(block))); low.append(Float(accL / Double(block)))
                    accA = 0; accL = 0; k = 0
                }
            }
        }
        private func strength(_ e: [Float], _ i: Int) -> Double {
            let n = e.count
            if i < 4 || i >= n { return 0 }
            let before = Double(e[i - 4] + e[i - 3] + e[i - 2]) / 3
            let now = max(Double(e[i]), Double(e[min(i + 1, n - 1)]))
            return max(0, log((now + 1e-10) / (before + 1e-10)))
        }
        func alignPhase(_ b0: Double, _ period: Double, _ from: Double, _ to: Double) -> Double {
            let bs = Double(block) / Double(sr)
            var best = 0.0, bestScore = -1.0
            var d = -0.06
            while d <= 0.06 + 1e-9 {
                var score = 0.0
                var t = b0 + d
                while t < from { t += period }
                while t <= to {
                    let i = kRound(t / bs)
                    score += strength(low, i) + 0.5 * strength(all, i)
                    t += period
                }
                if score > bestScore { bestScore = score; best = d }
                d += bs
            }
            return b0 + best
        }
    }

    private static func corr(_ x: [Double], _ y: (Int) -> Double) -> Double {
        let mx = x.reduce(0, +) / 12
        var my = 0.0; for i in 0..<12 { my += y(i) }; my /= 12
        var n = 0.0, dx = 0.0, dy = 0.0
        for i in 0..<12 { let a = x[i] - mx, b = y(i) - my; n += a * b; dx += a * a; dy += b * b }
        return n / (dx * dy + 1e-12).squareRoot()
    }
}

public enum MixStyle: String, Codable, CaseIterable, Sendable {
    case beatMatched, crossfade, none
    public var label: String {
        switch self { case .beatMatched: return "Beat-matched mix"; case .crossfade: return "Crossfade"; case .none: return "No transition" }
    }
}

public enum MixBypass: String, Sendable {
    case sameAlbum, disabled, noTransitionPreference, crossfadePreference, noSteadyBeat, tempoTooFar, tooShort, unsteadyEnd, unsteadyStart
    public var label: String {
        switch self {
        case .sameAlbum: return "Next track of the same album: played gaplessly as the album intends"
        case .disabled: return "AutoMix is off"
        case .noTransitionPreference: return "You chose no transition"
        case .crossfadePreference: return "You chose a simple crossfade"
        case .noSteadyBeat: return "One of the songs has no steady beat"
        case .tempoTooFar: return "The tempos are too far apart to match without an audible change"
        case .tooShort: return "One of the songs is too short for a mix"
        case .unsteadyEnd: return "The beat of the ending song is not steady at its end"
        case .unsteadyStart: return "The beat of the next song is not steady at its start"
        }
    }
}

public struct MixPlan: Equatable, Sendable {
    public let style: MixStyle
    public let bypass: MixBypass?
    public let outStartSec: Double
    public let inStartSec: Double
    public let overlapSec: Double
    /// Speed of the outgoing song during the overlap (pitch unchanged).
    public let stretch: Double
    public let bassSwap: Bool
    public let compatibility: Double
    public let explanation: String
    /// Speed of the incoming song during the overlap; afterwards it returns to its own tempo.
    public var stretchIn: Double = 1
    /// Seconds of the outgoing song before the overlap in which its tempo moves to `stretch`.
    public var leadSec: Double = 0
    /// Seconds after the overlap in which the incoming song returns to its own tempo.
    public var returnSec: Double = 0
    public var outEndSec: Double { outStartSec + overlapSec * stretch }
    /// Where in the outgoing song anything starts to change.
    public var mixStartSec: Double { outStartSec - leadSec }
    public init(style: MixStyle, bypass: MixBypass?, outStartSec: Double, inStartSec: Double, overlapSec: Double, stretch: Double, bassSwap: Bool, compatibility: Double, explanation: String) {
        self.style = style; self.bypass = bypass; self.outStartSec = outStartSec; self.inStartSec = inStartSec; self.overlapSec = overlapSec
        self.stretch = stretch; self.bassSwap = bassSwap; self.compatibility = compatibility; self.explanation = explanation
    }
}

public struct MixPreferences: Codable, Equatable, Sendable {
    public var enabled = true
    public var style: MixStyle = .beatMatched
    public var crossfadeSec = 6.0
    public var maxStretch = 0.06
    public init() {}
}

public enum MixPlanner {
    public static func plan(_ a: MixAnalysis, _ b: MixAnalysis, sameAlbumInOrder: Bool, prefs: MixPreferences = MixPreferences()) -> MixPlan {
        func none(_ r: MixBypass) -> MixPlan { MixPlan(style: .none, bypass: r, outStartSec: a.durationSec, inStartSec: 0, overlapSec: 0, stretch: 1, bassSwap: false, compatibility: 0, explanation: r.label) }
        if !prefs.enabled { return none(.disabled) }
        if sameAlbumInOrder { return none(.sameAlbum) }
        if prefs.style == .none { return none(.noTransitionPreference) }
        if a.soundEndSec - a.soundStartSec < 30 || b.soundEndSec - b.soundStartSec < 30 { return none(.tooShort) }

        func crossfade(_ r: MixBypass?) -> MixPlan {
            let len = min(max(prefs.crossfadeSec, 1), 12)
            let out = max(a.soundEndSec - len, a.soundStartSec + 10)
            let why = "Crossfade of \(String(format: "%.0f", len)) s" + (r.map { ": " + $0.label.prefix(1).lowercased() + $0.label.dropFirst() } ?? "")
            return MixPlan(style: .crossfade, bypass: r, outStartSec: out, inStartSec: b.soundStartSec, overlapSec: len, stretch: 1, bassSwap: false,
                           compatibility: 0.5 * keyFit(a, b), explanation: why)
        }
        if prefs.style == .crossfade { return crossfade(.crossfadePreference) }
        if !a.hasSteadyBeat || !b.hasSteadyBeat { return crossfade(.noSteadyBeat) }
        let ratios = [1.0, 2.0, 0.5].map { k in ((b.bpm * k) / a.bpm, k) }
        var pick = ratios[0]
        for r in ratios.dropFirst() where abs(log(r.0)) < abs(log(pick.0)) { pick = r }
        let (stretch, octave) = pick
        if abs(stretch - 1) > prefs.maxStretch { return crossfade(.tempoTooFar) }

        let barA = a.barSec
        let overlapBars = a.soundEndSec - a.outroStartSec >= 12 * barA ? 16 : 8
        let overlap = Double(overlapBars) * barA
        let latestStart = a.soundEndSec - overlap
        var bar = kTrunc((latestStart - a.firstDownbeatSec) / barA)
        bar -= ((bar % 8) + 8) % 8
        var out = a.downbeatSec(bar)
        if out < a.outroStartSec - 2 * barA {
            var ob = kRound((a.outroStartSec - a.firstDownbeatSec) / barA)
            ob += (8 - ((ob % 8) + 8) % 8) % 8
            if a.downbeatSec(ob) <= latestStart { out = a.downbeatSec(ob) }
        }
        if out < a.soundStartSec + 20 { return crossfade(.tooShort) }
        var inBar = 0
        while b.downbeatSec(inBar) < b.soundStartSec - 0.05 { inBar += 1 }
        let inStart = max(b.downbeatSec(inBar), 0)

        let tempoFit = 1 - abs(stretch - 1) / prefs.maxStretch
        let keys = keyFit(a, b)
        let structure = min(0.5 + 0.25 * a.downbeatConfidence + 0.25 * b.downbeatConfidence, 1)
        let compat = min(max(0.45 * tempoFit + 0.3 * keys + 0.25 * structure, 0), 1)
        func avg(_ x: ArraySlice<Double>) -> Double { x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count) }
        let bassA = avg(a.barBassShare.dropFirst(max(0, bar)).prefix(overlapBars))
        let bassB = avg(b.barBassShare.prefix(overlapBars))
        let swap = bassA > 0.25 && bassB > 0.25
        var why = "\(overlapBars)-bar beat-matched mix at \(String(format: "%.0f", a.bpm)) BPM"
        if abs(stretch - 1) > 0.002 { why += ", the ending song \(stretch > 1 ? "+" : "−")\(String(format: "%.1f", abs(stretch - 1) * 100)) % tempo while it fades (pitch unchanged)" }
        if octave != 1 { why += ", \(octave > 1 ? "double" : "half")-time match" }
        if swap { why += ", basslines exchanged" }
        why += ". Keys \(keys >= 0.8 ? "compatible" : keys >= 0.5 ? "related" : "distant")."
        return MixPlan(style: .beatMatched, bypass: nil, outStartSec: out, inStartSec: inStart, overlapSec: overlap / stretch, stretch: stretch,
                       bassSwap: swap, compatibility: compat, explanation: why)
    }

    public static func keyFit(_ a: MixAnalysis, _ b: MixAnalysis) -> Double {
        if a.keyConfidence < 0.1 || b.keyConfidence < 0.1 { return 0.6 }
        switch a.keyDistance(b) { case 0, 1: return 1; case 2: return 0.7; case 3: return 0.5; default: return 0.3 }
    }
}

/// Second-order RBJ filter, one channel.
struct Biquad {
    private let b0, b1, b2, a1, a2: Double
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    init(_ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) { self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2 }
    mutating func process(_ x: Float) -> Float {
        let xd = Double(x)
        let y = b0 * xd + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = xd; y2 = y1; y1 = y
        return Float(y)
    }
    static func highPass(_ sr: Int, _ hz: Double, q: Double = 1 / 2.0.squareRoot()) -> Biquad {
        let w = 2 * Double.pi * hz / Double(sr), alpha = sin(w) / (2 * q), cs = cos(w)
        let a0 = 1 + alpha
        return Biquad((1 + cs) / 2 / a0, -(1 + cs) / a0, (1 + cs) / 2 / a0, -2 * cs / a0, (1 - alpha) / a0)
    }
}

public typealias FrameReader = (UnsafeMutablePointer<Float>, Int) throws -> Int

/// Pitch-preserving time stretch (WSOLA): 40 ms Hann frames, ±10 ms similarity search, 50 % overlap-add.
public final class Wsola {
    private let channels: Int
    private let source: FrameReader
    private let n: Int, hs: Int, tol: Int
    private let window: [Float]
    private var inBuf: [Float]
    private var inStart: Int64 = 0
    private var inLen = 0
    private var eof = false
    private var ia = 0.0
    private var prev: Int64 = -1
    private var ola: [Float], out: [Float]
    private var outPos: Int
    private var finished = false
    private var readTmp: [Float]

    public init(channels: Int, sampleRate: Int, source: @escaping FrameReader) {
        self.channels = channels; self.source = source
        n = (kTrunc(Double(sampleRate) * 0.04) / 2) * 2
        hs = n / 2
        tol = max(1, sampleRate / 100)
        let nn = n
        window = (0..<nn).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(nn))) }
        inBuf = [Float](repeating: 0, count: (n * 4 + 2 * tol) * channels)
        ola = [Float](repeating: 0, count: hs * channels); out = ola
        outPos = hs
        readTmp = [Float](repeating: 0, count: 4096 * channels)
    }

    public var inputPosition: Int64 { kRound64(ia) }
    var exactPosition: Double { ia }

    /// Input frames already read from the source but not yet heard.
    public var unheardInput: Int {
        let heard = passing ?? (prev < 0 ? inStart : prev + Int64(outPos))
        return Int(max(0, inStart + Int64(inLen) - heard))
    }
    private var passing: Int64?

    /// Goes on exactly as recorded: the rest of the frame already mixed, then what was read ahead, then
    /// nothing (0), after which the caller can read the source itself without a seam. (The second half of
    /// a window plus the first half of the next one at the same place is the recording itself.)
    public func drain(into dst: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        if passing == nil, outPos < hs {
            let k = min(frames, hs - outPos)
            for i in 0..<(k * channels) { dst[i] = out[outPos * channels + i] }
            outPos += k
            return k
        }
        let p = passing ?? (prev < 0 ? inStart : prev + Int64(hs))
        let n = Int(min(Int64(frames), max(0, inStart + Int64(inLen) - p)))
        for k in 0..<n { for c in 0..<channels { dst[k * channels + c] = sample(p + Int64(k), c) } }
        passing = p + Int64(n)
        return n
    }

    public func render(into dst: UnsafeMutablePointer<Float>, frames: Int, speed: Double) throws -> Int {
        var produced = 0
        while produced < frames {
            if outPos >= hs { if finished { break }; if try !step(speed) { break } }
            let k = min(frames - produced, hs - outPos)
            for i in 0..<(k * channels) { dst[produced * channels + i] = out[outPos * channels + i] }
            outPos += k; produced += k
        }
        return produced
    }

    @inline(__always) private func sample(_ frame: Int64, _ c: Int) -> Float {
        let i = frame - inStart
        return i < 0 || i >= Int64(inLen) ? 0 : inBuf[Int(i) * channels + c]
    }
    private func mono(_ frame: Int64) -> Float { var s: Float = 0; for c in 0..<channels { s += sample(frame, c) }; return s }

    private func ensureInput(_ until: Int64) throws {
        while !eof && inStart + Int64(inLen) < until {
            if (inLen + 4096) * channels > inBuf.count { inBuf += [Float](repeating: 0, count: max(inBuf.count, (inLen + 4096) * channels - inBuf.count)) }
            let got = try readTmp.withUnsafeMutableBufferPointer { try source($0.baseAddress!, 4096) }
            if got <= 0 { eof = true; break }
            for i in 0..<(got * channels) { inBuf[inLen * channels + i] = readTmp[i] }
            inLen += got
            if got < 4096 { eof = true }
        }
    }

    private func step(_ speed: Double) throws -> Bool {
        let p = kRound64(ia)
        try ensureInput(p + Int64(tol + n + hs + 1))
        let inEnd = inStart + Int64(inLen)
        if eof && p >= inEnd {
            if prev < 0 || ola.allSatisfy({ $0 == 0 }) { finished = true; return false }
            out = ola; ola = [Float](repeating: 0, count: ola.count); outPos = 0
            finished = true
            return true
        }
        if prev < 0 {
            for k in 0..<hs { for c in 0..<channels { ola[k * channels + c] = window[k + hs] * sample(p + Int64(k), c) } }
            prev = p - Int64(hs)
        }
        let target = prev + Int64(hs)
        func corr(_ d: Int, _ stride: Int) -> Double {
            var acc = 0.0, k = 0
            while k < hs { acc += Double(mono(p + Int64(d + k)) * mono(target + Int64(k))); k += stride }
            return acc
        }
        var bestD = 0
        if target != p {
            var coarse = 0, coarseC = corr(0, 4)
            var d = -tol
            while d <= tol { let c = corr(d, 4); if c > coarseC { coarseC = c; coarse = d }; d += 4 }
            bestD = coarse
            var bestC = corr(coarse, 1)
            for d2 in max(-tol, coarse - 3)...min(tol, coarse + 3) { let c = corr(d2, 1); if c > bestC { bestC = c; bestD = d2 } }
        }
        let best = p + Int64(bestD)
        for k in 0..<hs {
            for c in 0..<channels {
                out[k * channels + c] = ola[k * channels + c] + window[k] * sample(best + Int64(k), c)
                ola[k * channels + c] = window[k + hs] * sample(best + Int64(hs + k), c)
            }
        }
        outPos = 0
        prev = best
        ia += Double(hs) * speed
        let keepFrom = min(prev, Int64(ia)) - Int64(tol) - 1
        let drop = Int(min(max(keepFrom - inStart, 0), Int64(inLen)))
        if drop > 4096 {
            for i in 0..<((inLen - drop) * channels) { inBuf[i] = inBuf[drop * channels + i] }
            inLen -= drop; inStart += Int64(drop)
        }
        return true
    }
}

/// Renders one transition: A (from the mix-out point, stretched onto B's tempo when beat-matching)
/// and B (from its mix-in point) for the overlap, equal-power, with the optional bass exchange.
public final class MixTransition {
    public let plan: MixPlan
    /// Lead, overlap and return together (what was read ahead of the incoming song follows after it).
    public let totalFrames: Int64
    public private(set) var done: Int64 = 0
    public private(set) var finished = false
    /// The incoming song is the louder one from here on.
    public var pastMiddle: Bool { done >= lead + overlap / 2 }
    /// Frames of B consumed.
    public private(set) var bFrames: Int64 = 0

    private let readA: FrameReader, readB: FrameReader
    private let channels: Int
    private let gainA: Float, gainB: Float
    private let stretcher: Wsola?
    private let swapAt: Int64, swapLen: Int64
    private let lead: Int64, overlap: Int64, back: Int64
    private let stretcherB: Wsola?
    private let rate: Double
    private var lowA: [Biquad], lowB: [Biquad]
    private var bufA: [Float] = [], bufB: [Float] = []

    public init(readA: @escaping FrameReader, readB: @escaping FrameReader, channels: Int, sampleRate: Int, plan: MixPlan,
                gainA: Float = 1, gainB: Float = 1, beatSec: Double = 0.5) {
        self.readA = readA; self.readB = readB; self.channels = channels; self.plan = plan; self.gainA = gainA; self.gainB = gainB
        rate = Double(sampleRate)
        overlap = Int64(plan.overlapSec * rate)
        // the lead is given in the outgoing song's time; it is played at the mean of both speeds
        lead = plan.style == .beatMatched ? Int64(plan.leadSec / ((1 + plan.stretch) / 2) * rate) : 0
        stretcherB = plan.style == .beatMatched && abs(plan.stretchIn - 1) > 1e-4 ? Wsola(channels: channels, sampleRate: sampleRate, source: readB) : nil
        back = stretcherB != nil ? Int64(plan.returnSec * rate) : 0
        totalFrames = lead + overlap + back
        stretcher = plan.style == .beatMatched && abs(plan.stretch - 1) > 1e-4 ? Wsola(channels: channels, sampleRate: sampleRate, source: readA) : nil
        swapAt = overlap / 2
        swapLen = max(1, Int64(beatSec * Double(sampleRate)))
        lowA = Array(repeating: Biquad.highPass(sampleRate, 140), count: channels)
        lowB = lowA
    }

    /// Frames of the incoming song read from its source but not heard yet.
    public var unheardB: Int { stretcherB?.unheardInput ?? 0 }
    public var unheardA: Int { stretcher?.unheardInput ?? 0 }

    /// Speed is changed in steps of 10 ms at most, so a gradual change stays gradual.
    private var speedStep: Int64 { Int64(rate / 100) }

    /// Speeds rise and fall in a straight line; where a song has to be at a time follows exactly from
    /// that, and the stretcher is steered to it, so rounding never adds up to a drift.
    private func steer(_ w: Wsola, from: Double, to: Double, at t: Int64, of length: Int64, start: Double, frames n: Int) -> Double {
        let l = Double(max(1, length))
        let x = min(Double(t + Int64(n)), l)
        let target = start + from * x + (to - from) * x * x / (2 * l)
        let now = from + (to - from) * min(1, Double(t) / l)
        return min(max((target - w.exactPosition) / Double(n), now * 0.98), now * 1.02)
    }

    public func render(into dst: UnsafeMutablePointer<Float>, frames: Int) throws -> Int {
        var made = 0
        while made < frames && !finished {
            let p = dst + made * channels, want = frames - made
            let n: Int
            if done < lead { n = try renderLead(p, want) }
            else if done < lead + overlap { n = try renderOverlap(p, want) }
            else if done < totalFrames { n = try renderReturn(p, want) }
            else { n = stretcherB.map { $0.drain(into: p, frames: want) } ?? 0; apply(p, n, gainB); if n == 0 { finished = true } }
            if n <= 0 { finished = true; break }
            done += Int64(n); made += n
            if done >= totalFrames && stretcherB == nil { finished = true }
        }
        return made
    }

    private func apply(_ p: UnsafeMutablePointer<Float>, _ n: Int, _ g: Float) {
        if g != 1 { for i in 0..<(n * channels) { p[i] *= g } }
    }

    private func renderLead(_ dst: UnsafeMutablePointer<Float>, _ want: Int) throws -> Int {
        guard let w = stretcher else { return 0 }
        let n = Int(min(Int64(want), lead - done, speedStep))
        let speed = steer(w, from: 1, to: plan.stretch, at: done, of: lead, start: 0, frames: n)
        let got = try w.render(into: dst, frames: n, speed: speed)
        for i in (got * channels)..<(n * channels) { dst[i] = 0 }
        apply(dst, n, gainA)
        return n
    }

    private func renderReturn(_ dst: UnsafeMutablePointer<Float>, _ want: Int) throws -> Int {
        guard let w = stretcherB else { return 0 }
        let t = done - lead - overlap
        let n = Int(min(Int64(want), back - t, speedStep))
        let speed = steer(w, from: plan.stretchIn, to: 1, at: t, of: back, start: Double(overlap) * plan.stretchIn, frames: n)
        let got = try w.render(into: dst, frames: n, speed: speed)
        bFrames = Int64(w.exactPosition)
        apply(dst, got, gainB)
        return got
    }

    private func renderOverlap(_ dst: UnsafeMutablePointer<Float>, _ want: Int) throws -> Int {
        let begin = done - lead
        let n = Int(min(Int64(want), overlap - begin))
        if n <= 0 { return 0 }
        if bufA.count < n * channels { bufA = [Float](repeating: 0, count: n * channels); bufB = bufA }
        let ga = try bufA.withUnsafeMutableBufferPointer { p in try stretcher?.render(into: p.baseAddress!, frames: n, speed: plan.stretch) ?? readA(p.baseAddress!, n) }
        for i in (ga * channels)..<(n * channels) { bufA[i] = 0 }
        let gb = try bufB.withUnsafeMutableBufferPointer { p in try stretcherB?.render(into: p.baseAddress!, frames: n, speed: plan.stretchIn) ?? readB(p.baseAddress!, n) }
        for i in (gb * channels)..<(n * channels) { bufB[i] = 0 }
        bFrames = stretcherB.map { Int64($0.exactPosition) } ?? bFrames + Int64(gb)
        for f in 0..<n {
            let t = begin + Int64(f)
            let x = Double(t) / Double(overlap)
            let wa = Float(cos(x * Double.pi / 2)) * gainA
            let wb = Float(sin(x * Double.pi / 2)) * gainB
            let ramp = min(max(Float(t - swapAt) / Float(swapLen), 0), 1)
            let lowAKeep: Float = plan.bassSwap ? 1 - ramp : 1
            let lowBKeep: Float = plan.bassSwap ? ramp : 1
            for c in 0..<channels {
                let i = f * channels + c
                var a = bufA[i], b = bufB[i]
                if plan.bassSwap {
                    let ha = lowA[c].process(a), hb = lowB[c].process(b)
                    a = ha + (a - ha) * lowAKeep
                    b = hb + (b - hb) * lowBKeep
                }
                dst[i] = a * wa + b * wb
            }
        }
        return n
    }
}
