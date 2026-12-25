import Foundation

/// Analysis settings (port of `LoopAnalysisConfig`, loopengine/LoopAnalyzer.kt).
public struct LoopAnalysisConfig: Sendable {
    /// Shortest loop worth offering.
    public var minLoopSeconds: Double = SeemlessCore.minLoopSeconds
    /// Half-width of the region compared around A and B.
    public var contextSeconds: Double = 3.0
    /// Resolution of the exhaustive coarse search (grows automatically for very long tracks).
    public var coarseSeconds: Double = 0.25
    /// Files longer than this are analysed up to this point only.
    public var maxAnalysisSeconds: Double = 40 * 60.0
    /// Candidates scoring below this are not recommended.
    public var minAcceptableScore: Double = 0.55
    public var maxCandidates: Int = 3
    /// Thorough search: a finer coarse grid (0.1 s instead of 0.25 s). Slower, same scoring.
    public var exhaustive: Bool = false

    public init(exhaustive: Bool = false) { self.exhaustive = exhaustive }
}

/// Smart Loop: the Seemless 1.0 section-loop detector, ported line by line from Kotlin.
///
/// Pipeline (streaming, constant memory with respect to audio length):
///  1. Decode → mono → anti-aliased decimation to ~22–24 kHz.
///  2. Per-hop (~23 ms) features: RMS, peak, ZCR, 32 log-spaced band energies, chroma, spectral flux.
///  3. Tempo and beat grid from the onset envelope.
///  4. Exhaustive coarse search over every (A, loop length) pair of a time-lag similarity matrix,
///     comparing the context around A with the context around B.
///  5. Hop-level refinement, beat/bar snapping, penalties (silence, fade-outs, level jumps).
///  6. Sample-level seam alignment by waveform cross-correlation on re-decoded audio around A and B.
///  7. Diversity-aware selection of the top three.
public final class LoopAnalyzer {
    public static let noLoopMessage = "No suitable loop found."
    private let config: LoopAnalysisConfig

    public init(config: LoopAnalysisConfig = LoopAnalysisConfig()) {
        var c = config
        if c.exhaustive { c.coarseSeconds = min(c.coarseSeconds, 0.1) }
        self.config = c
    }

    public func analyze(_ factory: PcmSourceFactory, cancel: CancellationFlag = .none,
                        progress: (Float) -> Void = { _ in }) throws -> LoopAnalysisResult {
        let t0 = Date()
        let source = try factory()
        defer { source.close() }
        let sr = source.sampleRate
        let ch = source.channels
        guard sr > 0 && ch > 0 else { throw PcmError.unsupported("Invalid audio format") }
        let decim = max(1, sr / 22050)
        let ar = sr / decim
        let frameSize = ar >= 16000 ? 2048 : 1024
        let maxFrames = kRound64(config.maxAnalysisSeconds * Double(sr))
        let total = source.totalFrames
        let analysedFrames = total > 0 ? min(total, maxFrames) : maxFrames
        let hop = total > 0 ? max(frameSize / 4, Int((Double(analysedFrames) / Double(decim) / 24000.0).rounded(.up))) : frameSize / 4

        // plain chroma, exactly as in 1.0
        let extractor = FeatureExtractor(sampleRate: ar, frameSize: frameSize, hop: hop, weightChroma: false)
        let decimator = Decimator(factor: decim)
        let chunk = 8192
        var buf = [Float](repeating: 0, count: chunk * ch)
        var mono = [Float](repeating: 0, count: chunk)
        var dec = [Float](repeating: 0, count: chunk)
        var read: Int64 = 0
        var truncated = false
        try source.seek(to: 0)
        while true {
            if cancel.isCancelled { throw AnalysisCancelledError() }
            let n = try buf.withUnsafeMutableBufferPointer { try source.read(into: $0.baseAddress!, maxFrames: chunk) }
            if n <= 0 { break }
            for f in 0..<n {
                var s: Float = 0
                let base = f * ch
                for c in 0..<ch { s += buf[base + c] }
                mono[f] = s / Float(ch)
            }
            let m = mono.withUnsafeBufferPointer { mp in dec.withUnsafeMutableBufferPointer { dp in decimator.process(mp.baseAddress!, count: n, out: dp.baseAddress!) } }
            dec.withUnsafeBufferPointer { extractor.push($0.baseAddress!, count: m) }
            read += Int64(n)
            if total > 0 { progress(min(Float(0.8 * Double(read) / Double(analysedFrames)), 0.8)) }
            if read >= maxFrames { truncated = total < 0 || total > maxFrames; break }
        }
        let features = extractor.finish()
        let totalFrames = total > 0 ? total : read
        let waveform = buildWaveform(features)
        func millis() -> Int64 { Int64(Date().timeIntervalSince(t0) * 1000) }
        if features.frames < 16 {
            return LoopAnalysisResult(outcome: .noSuitableLoop, candidates: [], sampleRate: sr, channels: ch, totalFrames: totalFrames,
                                      tempoBpm: nil, tempoConfidence: 0, waveform: waveform, waveformHopSeconds: features.hopSeconds,
                                      analysisMillis: millis(), message: "The track is too short to contain a loop.",
                                      truncated: truncated, exhaustive: config.exhaustive)
        }
        if cancel.isCancelled { throw AnalysisCancelledError() }
        let grid = BeatTracker.track(features)
        progress(0.84)
        let toSourceFrame = { (hopIndex: Double) -> Int64 in kRound64((hopIndex * Double(hop) + Double(frameSize) / 2.0) * Double(decim)) }
        let search = CandidateSearch(features, grid, config, cancel)
        let coarse = try search.findCoarse()
        progress(0.9)
        let refined = coarse.map { search.refine($0) }
        let prelim = Array(refined.stableSorted { $0.preScore > $1.preScore }.prefix(12))
        let refiner = SeamRefiner(source: source, maxShiftFrames: hop * decim)
        var finals: [LoopCandidate] = []
        for (i, r) in prelim.enumerated() {
            if cancel.isCancelled { throw AnalysisCancelledError() }
            let a = toSourceFrame(Double(r.a))
            let b = a + kRound64(r.length * Double(hop) * Double(decim))
            if b > totalFrames - 1 || a < 0 { continue }
            let seam = try refiner.align(a, b)
            let start = max(a + seam.shift, 0)
            let seamScore = 0.7 * max(seam.correlation, 0.0) + 0.3 * exp(-abs(seam.levelDiffDb) / 2.0)
            var bd = r.breakdown
            bd.seam = seamScore
            let score = (0.30 * bd.timbre + 0.20 * bd.harmony + 0.10 * bd.energy + 0.20 * bd.seam +
                         0.10 * bd.beat + 0.10 * bd.length) * bd.penalty
            let loopMs = (b - start) * 1000 / Int64(sr)
            let xf = Crossfade.recommendedMs(rho: seam.correlation, loopMs: loopMs)
            finals.append(LoopCandidate(
                startFrame: start, endFrame: b, sampleRate: sr, score: min(max(score, 0), 1), breakdown: bd,
                seamCorrelation: seam.correlation, crossfadeMs: xf, beats: r.beats,
                explanation: explain(bd, r, grid, seam, xf),
                coverage: totalFrames > 0 ? Double(b - start) / Double(totalFrames) : 0))
            progress(0.9 + 0.1 * Float(i + 1) / Float(prelim.count))
        }
        let chosen = selectDiverse(finals.stableSorted { $0.score > $1.score })
        let accepted = chosen.filter { $0.score >= config.minAcceptableScore }
        let message: String?
        if !accepted.isEmpty {
            message = nil
        } else if chosen.isEmpty {
            message = "No section repeats closely enough to loop without an audible change."
        } else {
            message = "The closest match scored \(kRound(chosen[0].score * 100))%, below the " +
                "\(kRound(config.minAcceptableScore * 100))% needed for a seamless loop. You can still set a loop manually."
        }
        return LoopAnalysisResult(
            outcome: accepted.isEmpty ? .noSuitableLoop : .found, candidates: accepted, sampleRate: sr, channels: ch,
            totalFrames: totalFrames, tempoBpm: grid.isReliable ? grid.bpm : nil, tempoConfidence: grid.confidence,
            waveform: waveform, waveformHopSeconds: features.hopSeconds * Double(waveformPool(features.frames)),
            analysisMillis: millis(), message: message, truncated: truncated, exhaustive: config.exhaustive)
    }

    private func waveformPool(_ frames: Int) -> Int { max(1, Int((Double(frames) / 30000.0).rounded(.up))) }

    private func buildWaveform(_ f: AudioFeatures) -> [UInt8] {
        let pool = waveformPool(f.frames)
        let n = (f.frames + pool - 1) / pool
        return (0..<n).map { i in
            var pk: Float = 0
            for j in (i * pool)..<min(f.frames, (i + 1) * pool) { pk = max(pk, f.peak[j]) }
            return UInt8(truncatingIfNeeded: kRound(Double(min(max(pk, 0), 1).squareRoot() * 255)))
        }
    }

    private func selectDiverse(_ sorted: [LoopCandidate]) -> [LoopCandidate] {
        var out: [LoopCandidate] = []
        for c in sorted {
            let distinct = out.allSatisfy { o in
                let dl = Double(abs(c.durationMs - o.durationMs)) / 1000.0
                let da = Double(abs(c.startMs - o.startMs)) / 1000.0
                return dl > 2.0 || da > max(4.0, 0.25 * Double(o.durationMs) / 1000.0)
            }
            if distinct { out.append(c) }
            if out.count == config.maxCandidates { break }
        }
        return out
    }

    private func explain(_ bd: ScoreBreakdown, _ r: RefinedCandidate, _ grid: BeatGrid, _ seam: SeamAlignment, _ xfMs: Int) -> String {
        var parts: [String] = []
        if let beats = r.beats, grid.isReliable {
            let bpm = kRound(grid.bpm)
            parts.append(beats % 4 == 0 ? "Spans \(beats / 4) bars (\(beats) beats) at about \(bpm) BPM"
                                        : "Spans \(beats) beats at about \(bpm) BPM")
        } else {
            parts.append("No steady beat detected, so the loop is matched on sound texture")
        }
        parts.append("Sound and timbre match \(pct(bd.timbre)), harmony match \(pct(bd.harmony))")
        parts.append(seam.correlation >= 0.8
            ? "Waveforms line up at the seam (correlation \(String(format: "%.2f", seam.correlation)))"
            : "Seam blended with a \(xfMs) ms crossfade tuned to the material")
        parts.append("Loudness changes by \(String(format: "%.1f", r.seamLevelDiffDb)) dB across the jump")
        if bd.penalty < 0.99 { parts.append("Score reduced: \(r.penaltyReason)") }
        return parts.joined(separator: ". ") + "."
    }

    private func pct(_ v: Double) -> String { "\(kRound(v * 100))%" }
}

struct CoarseCandidate { let a: Int; let length: Int; let d: Double }

struct RefinedCandidate {
    let a: Int
    /// Loop length in hops (may be fractional after beat snapping).
    let length: Double
    let breakdown: ScoreBreakdown
    let preScore: Double
    let beats: Int?
    let seamLevelDiffDb: Double
    let penaltyReason: String
}

final class CandidateSearch {
    private let f: AudioFeatures
    private let grid: BeatGrid
    private let config: LoopAnalysisConfig
    private let cancel: CancellationFlag
    private let nb: Int
    private let bandFloor: Float
    private let silenceDb: Float
    private let loudRef: Float
    private let fine: Level
    private let wFine: Int

    init(_ f: AudioFeatures, _ grid: BeatGrid, _ config: LoopAnalysisConfig, _ cancel: CancellationFlag) {
        self.f = f; self.grid = grid; self.config = config; self.cancel = cancel
        nb = f.bandCount
        var mx: Float = -200
        for v in f.bandsDb where v > mx { mx = v }
        bandFloor = mx - 80
        let sorted = f.rmsDb.sorted()
        loudRef = sorted[min(kTrunc(Double(sorted.count) * 0.95), sorted.count - 1)]
        silenceDb = max(-60, loudRef - 45)
        fine = Level(n: f.frames, bands: f.bandsDb, chroma: f.chroma, rms: f.rmsDb)
        wFine = max(2, kRound(config.contextSeconds / f.hopSeconds))
    }

    struct Level { let n: Int; let bands: [Float]; let chroma: [Float]; let rms: [Float] }

    /// Coarse level: one frame every `c` hops, each averaging `span` hops centred on it.
    private func aggregate(_ c: Int, _ span: Int) -> Level {
        if c == 1 && span == 1 { return fine }
        let n = f.frames / c
        var bands = [Float](repeating: 0, count: n * nb)
        var chroma = [Float](repeating: 0, count: n * 12)
        var rms = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let centre = i * c + c / 2
            let from = max(0, centre - span / 2)
            let to = min(f.frames, from + span)
            let cnt = to - from
            var p = 0.0
            for j in from..<to {
                p += pow(10.0, Double(f.rmsDb[j]) / 10.0)
                for b in 0..<nb { bands[i * nb + b] += max(f.bandsDb[j * nb + b], bandFloor) / Float(cnt) }
                for k in 0..<12 { chroma[i * 12 + k] += f.chroma[j * 12 + k] }
            }
            rms[i] = Float(10 * log10(p / Double(cnt) + 1e-12))
            var norm = 0.0
            for k in 0..<12 { norm += Double(chroma[i * 12 + k] * chroma[i * 12 + k]) }
            norm = norm.squareRoot()
            if norm > 1e-9 { for k in 0..<12 { chroma[i * 12 + k] = Float(Double(chroma[i * 12 + k]) / norm) } }
        }
        return Level(n: n, bands: bands, chroma: chroma, rms: rms)
    }

    private func timbreSim(_ l: Level, _ i: Int, _ j: Int) -> Double {
        var d = 0.0
        let bi = i * nb, bj = j * nb
        for b in 0..<nb { d += Double(abs(max(l.bands[bi + b], bandFloor) - max(l.bands[bj + b], bandFloor))) }
        return exp(-(d / Double(nb)) / 6.0)
    }

    private func chromaSim(_ l: Level, _ i: Int, _ j: Int) -> Double {
        let si = l.rms[i] < silenceDb, sj = l.rms[j] < silenceDb
        if si && sj { return 1.0 }
        if si || sj { return 0.0 }
        var dot = 0.0
        for k in 0..<12 { dot += Double(l.chroma[i * 12 + k] * l.chroma[j * 12 + k]) }
        return min(max(dot, 0.0), 1.0)
    }

    private func energySim(_ l: Level, _ i: Int, _ j: Int) -> Double { exp(-Double(abs(l.rms[i] - l.rms[j])) / 3.0) }

    private func sim(_ l: Level, _ i: Int, _ j: Int) -> Double {
        0.5 * timbreSim(l, i, j) + 0.3 * chromaSim(l, i, j) + 0.2 * energySim(l, i, j)
    }

    // MARK: coarse exhaustive search

    func findCoarse() throws -> [CoarseCandidate] {
        let duration = Double(f.frames) * f.hopSeconds
        let coarseSec = max(config.coarseSeconds, duration / 2400.0)
        let c = max(1, kRound(coarseSec / f.hopSeconds))
        let lv = aggregate(c, max(c, kRound(1.0 / f.hopSeconds)))
        let n = lv.n
        let cs = Double(c) * f.hopSeconds
        let w = max(1, kRound(config.contextSeconds / cs))
        let lMin = max(2 * w, Int((config.minLoopSeconds / cs).rounded(.up)))
        var all: [CoarseCandidate] = []
        var s = [Double](repeating: 0, count: n)
        var prefix = [Double](repeating: 0, count: n + 1)
        var len = lMin
        while len < n {
            if len % 64 == 0 && cancel.isCancelled { throw AnalysisCancelledError() }
            let m = n - len
            if m <= 0 { break }
            for t in 0..<m { s[t] = sim(lv, t, t + len) }
            prefix[0] = 0
            for t in 0..<m { prefix[t + 1] = prefix[t] + s[t] }
            var prev = -1.0
            var prevT = -1
            var rising = false
            for t in 0..<m {
                let lo = max(0, t - w), hi = min(m - 1, t + w)
                // at least half the context must exist on both sides of the seam
                if t - lo < w / 2 || hi - t < w / 2 { prev = -1.0; continue }
                let d = (prefix[hi + 1] - prefix[lo]) / Double(hi - lo + 1)
                if d >= prev {
                    rising = true
                } else if rising && prevT >= 0 {
                    if prev > 0.55 { all.append(CoarseCandidate(a: prevT * c, length: len * c, d: prev)) }
                    rising = false
                }
                prev = d; prevT = t
            }
            if rising && prevT >= 0 && prev > 0.55 { all.append(CoarseCandidate(a: prevT * c, length: len * c, d: prev)) }
            len += 1
        }
        all = all.stableSorted { $0.d > $1.d }
        // non-maximum suppression in (A, length) space
        var picked: [CoarseCandidate] = []
        let supA = kTrunc(2.0 / f.hopSeconds)
        let supL = kTrunc(1.0 / f.hopSeconds)
        for cand in all {
            if !picked.contains(where: { abs($0.a - cand.a) < supA && abs($0.length - cand.length) < supL }) { picked.append(cand) }
            if picked.count >= 24 { break }
        }
        return picked
    }

    // MARK: hop-level refinement

    private func windowScore(_ a: Int, _ len: Int) -> Double {
        let n = f.frames
        if a < 0 || len <= 0 || a + len >= n { return -1.0 }
        var sum = 0.0, cnt = 0
        let step = max(1, wFine / 32)
        var k = -wFine
        while k <= wFine {
            let i = a + k, j = a + len + k
            if i >= 0 && j < n { sum += sim(fine, i, j); cnt += 1 }
            k += step
        }
        return cnt < 4 ? -1.0 : sum / Double(cnt)
    }

    private func componentMeans(_ a: Int, _ len: Int) -> (Double, Double) {
        var t = 0.0, h = 0.0, cnt = 0
        for k in -wFine...wFine {
            let i = a + k, j = a + len + k
            if i >= 0 && j < f.frames { t += timbreSim(fine, i, j); h += chromaSim(fine, i, j); cnt += 1 }
        }
        return (cnt > 0 ? t / Double(cnt) : 0.0, cnt > 0 ? h / Double(cnt) : 0.0)
    }

    private func meanDb(_ from: Int, _ to: Int) -> Double {
        let a = min(max(from, 0), f.frames), b = min(max(to, 0), f.frames)
        if b <= a { return -120.0 }
        var p = 0.0
        for i in a..<b { p += pow(10.0, Double(f.rmsDb[i]) / 10.0) }
        return 10 * log10(p / Double(b - a) + 1e-12)
    }

    func refine(_ c: CoarseCandidate) -> RefinedCandidate {
        var a = c.a
        var len = c.length
        var best = windowScore(a, len)
        let radius = max(2, kRound(0.3 / f.hopSeconds))
        for _ in 0..<2 {
            var bestLen = len
            for dl in -radius...radius {
                let v = windowScore(a, len + dl)
                if v > best { best = v; bestLen = len + dl }
            }
            len = bestLen
            var bestA = a
            for da in -radius...radius {
                let v = windowScore(a + da, len)
                if v > best { best = v; bestA = a + da }
            }
            a = bestA
        }
        var lenD = Double(len)
        var beats: Int? = nil
        var beatScore = 0.5
        if grid.isReliable {
            let p = grid.periodHops
            // Snap both boundaries to tracked beats (the tracker follows tempo drift, unlike n × period).
            let snappedA = grid.nearestBeat(Double(a))
            let snappedB = grid.nearestBeat(Double(a + len))
            if snappedB > snappedA {
                let vSnap = windowScore(snappedA, snappedB - snappedA)
                if vSnap >= best - 0.03 {
                    a = snappedA; lenD = Double(snappedB - snappedA); best = max(best, vSnap)
                }
            }
            let b = Double(a) + lenD
            let dA = grid.distanceToBeat(Double(a))
            let dB = grid.distanceToBeat(b)
            let byPeriod = abs(lenD / p - Double(kRound(lenD / p)))
            let byGrid = (dA + dB) / p
            let lenErr = min(byPeriod, byGrid)
            let nBeats = byGrid <= byPeriod ? max(1, grid.beatsBetween(Double(a), b)) : max(1, kRound(lenD / p))
            let posScore = exp(-pow(dA / p / 0.15, 2))
            let barFactor: Double
            if nBeats % 32 == 0 { barFactor = 1.0 }
            else if nBeats % 16 == 0 { barFactor = 0.9 }
            else if nBeats % 4 == 0 { barFactor = 0.8 }
            else if nBeats % 2 == 0 { barFactor = 0.55 }
            else { barFactor = 0.4 }
            beatScore = exp(-pow(lenErr / 0.1, 2)) * (0.4 + 0.6 * barFactor) * (0.7 + 0.3 * posScore)
            beats = nBeats
        }
        let lenI = kRound(lenD)
        let (timbre, harmony) = componentMeans(a, lenI)
        let half = max(1, kRound(0.5 / f.hopSeconds))
        let b = a + lenI
        let beforeB = meanDb(b - half, b)
        let afterA = meanDb(a, a + half)
        let beforeA = meanDb(a - half, a)
        let afterB = meanDb(b, b + half)
        // The listener hears "before B" then "after A": the seam is natural when the level leading into
        // the jump matches the level that originally led into A.
        let seamDiff = abs(beforeB - beforeA)
        let consistency = afterB > -119 ? abs(afterB - afterA) : seamDiff
        let energy = exp(-(0.7 * seamDiff + 0.3 * consistency) / 3.0)
        var penalty = 1.0
        var reasons: [String] = []
        if beforeB < Double(silenceDb) || afterA < Double(silenceDb) {
            penalty *= 0.5; reasons.append("the seam falls in near-silence")
        }
        if Double(b) > Double(f.frames) * 0.85 {
            let trend = meanDb(b - kTrunc(10 / f.hopSeconds), b - kTrunc(5 / f.hopSeconds)) - beforeB
            if trend > 6 { penalty *= 0.75; reasons.append("B sits inside the fade-out") }
        }
        if seamDiff > 4 {
            penalty *= 1.0 - min(0.4, (seamDiff - 4) / 20); reasons.append("loudness jumps at the seam")
        }
        let lenSec = lenD * f.hopSeconds
        let lengthScore = min(max((lenSec - config.minLoopSeconds) / 60.0, 0.0), 1.0).squareRoot()
        let bd = ScoreBreakdown(timbre: timbre, harmony: harmony, energy: energy, seam: 0, beat: beatScore, length: lengthScore, penalty: penalty)
        let pre = (0.30 * timbre + 0.20 * harmony + 0.10 * energy + 0.10 * beatScore + 0.10 * lengthScore + 0.20 * best) * penalty
        return RefinedCandidate(a: a, length: lenD, breakdown: bd, preScore: pre, beats: beats, seamLevelDiffDb: seamDiff,
                                penaltyReason: reasons.joined(separator: ", "))
    }
}

struct SeamAlignment { let shift: Int64; let correlation: Double; let levelDiffDb: Double }

/// Sample-level alignment of loop start A against loop end B by normalised cross-correlation.
final class SeamRefiner {
    private let source: PcmSource
    private let maxShift: Int
    private let win: Int

    init(source: PcmSource, maxShiftFrames: Int) {
        self.source = source
        maxShift = min(maxShiftFrames, source.sampleRate / 20)
        win = Int(Double(source.sampleRate) * 0.04)
    }

    func align(_ a: Int64, _ b: Int64) throws -> SeamAlignment {
        let regionB = toMono(try source.readRegion(from: b - Int64(win / 2), frames: win), channels: source.channels)
        let startA = a - Int64(maxShift) - Int64(win / 2)
        let regionA = toMono(try source.readRegion(from: max(startA, 0), frames: 2 * maxShift + win), channels: source.channels)
        let padA = Int(max(-startA, 0))
        if regionB.count < win { return SeamAlignment(shift: 0, correlation: 0, levelDiffDb: 0) }
        func corrAt(_ shift: Int) -> Double {
            let off = maxShift + shift - padA
            if off < 0 || off + win > regionA.count { return -2.0 }
            return Crossfade.correlation(regionB, regionA, offA: 0, offB: off, len: win)
        }
        var best = -2.0, bestShift = 0
        var s = -maxShift
        while s <= maxShift { let v = corrAt(s); if v > best { best = v; bestShift = s }; s += 4 }
        for d in -4...4 { let v = corrAt(bestShift + d); if v > best { best = v; bestShift += d } }
        if best < -1.5 { return SeamAlignment(shift: 0, correlation: 0, levelDiffDb: 0) }
        let off = maxShift + bestShift - padA
        let level = rmsDb(regionB) - rmsDb(regionA, off: off, len: win)
        return SeamAlignment(shift: Int64(bestShift), correlation: best, levelDiffDb: level)
    }
}
