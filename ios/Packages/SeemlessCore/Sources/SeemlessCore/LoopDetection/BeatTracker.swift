import Foundation

/// Result of tempo estimation and beat tracking (port of loopengine/BeatTracker.kt).
/// `periodHops` is the beat period in feature hops; `beats` are beat positions in hops.
public struct BeatGrid {
    public let bpm: Double
    public let periodHops: Double
    /// 0...1: how clearly periodic the onset envelope is. Ambient material scores low.
    public let confidence: Double
    public let beats: [Int]

    public var isReliable: Bool { confidence >= 0.35 && beats.count >= 8 }

    public static let none = BeatGrid(bpm: 0, periodHops: 0, confidence: 0, beats: [])

    /// Distance (hops) from `hop` to the nearest tracked beat.
    func distanceToBeat(_ hop: Double) -> Double {
        if beats.isEmpty { return Double.greatestFiniteMagnitude }
        var lo = 0, hi = beats.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(beats[mid]) < hop { lo = mid + 1 } else { hi = mid }
        }
        var best = abs(Double(beats[lo]) - hop)
        if lo > 0 { best = min(best, abs(Double(beats[lo - 1]) - hop)) }
        return best
    }

    /// Number of tracked beats spanned by [from, to) (half-period tolerance).
    func beatsBetween(_ from: Double, _ to: Double) -> Int {
        let tol = periodHops / 2
        var n = 0
        for b in beats where Double(b) >= from - tol && Double(b) < to - tol { n += 1 }
        if let last = beats.last, to > Double(last) + tol {
            n += kTrunc((to - max(from, Double(last))) / periodHops)
        }
        return n
    }

    func nearestBeat(_ hop: Double) -> Int {
        guard var best = beats.first else { return kRound(hop) }
        for b in beats where abs(Double(b) - hop) < abs(Double(best) - hop) { best = b }
        return best
    }
}

/// Tempo by autocorrelation of the onset envelope with a log-normal tempo prior, then dynamic-programming
/// beat tracking (Ellis, "Beat Tracking by Dynamic Programming", 2007).
enum BeatTracker {
    static func track(_ features: AudioFeatures, minBpm: Double = 60.0, maxBpm: Double = 190.0) -> BeatGrid {
        let n = features.frames
        let hopSec = features.hopSeconds
        if n < 64 || hopSec > 0.06 { return .none }

        // 1) Normalised onset envelope: local mean (~1 s) removed, half-wave rectified, unit std.
        let raw = features.onset
        let win = max(1, kRound(1.0 / hopSec))
        var env = [Float](repeating: 0, count: n)
        var acc = 0.0
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { acc += Double(raw[i]); prefix[i + 1] = acc }
        for i in 0..<n {
            let a = max(0, i - win), b = min(n, i + win + 1)
            let mean = (prefix[b] - prefix[a]) / Double(b - a)
            env[i] = Float(max(0.0, Double(raw[i]) - mean))
        }
        var sd = 0.0
        for v in env { sd += Double(v * v) }
        sd = (sd / Double(n)).squareRoot()
        if sd < 1e-9 { return .none }
        for i in 0..<n { env[i] = Float(Double(env[i]) / sd) }

        // 2) Tempo: weighted autocorrelation over plausible beat lags.
        let minLag = max(2, kTrunc(60.0 / maxBpm / hopSec))
        let maxLag = min(n / 4, kTrunc(60.0 / minBpm / hopSec) + 1)
        if maxLag <= minLag + 2 { return .none }
        var acf = [Double](repeating: 0, count: maxLag + 2)
        for lag in minLag...(maxLag + 1) {
            var s = 0.0
            for i in 0..<(n - lag) { s += Double(env[i] * env[i + lag]) }
            acf[lag] = s / Double(n - lag)
        }
        let priorLag = 60.0 / 120.0 / hopSec
        var bestLag = -1
        var bestVal = -Double.infinity
        var sumW = 0.0
        var cnt = 0
        for lag in minLag...maxLag {
            let oct = log(Double(lag) / priorLag) / log(2.0)
            let w = exp(-0.5 * (oct / 0.9) * (oct / 0.9))
            let v = acf[lag] * w
            sumW += v; cnt += 1
            if v > bestVal { bestVal = v; bestLag = lag }
        }
        if bestLag <= 0 || bestVal <= 0 { return .none }
        // Octave correction: kick on beats 1 and 3 makes the half-tempo lag win.
        let half = bestLag / 2
        if half - 1 >= minLag {
            var hl = half
            for l in (half - 1)...(half + 1) where acf[l] > acf[hl] { hl = l }
            func strength(_ l: Int) -> Double { acf[l] + max(acf[l - 1], acf[l + 1]) }
            if strength(hl) >= 0.5 * strength(bestLag) && 60.0 / (Double(hl) * hopSec) <= maxBpm {
                bestLag = hl
                bestVal = acf[hl]
            }
        }
        let y0 = acf[bestLag - 1], y1 = acf[bestLag], y2 = acf[bestLag + 1]
        let denom = y0 - 2 * y1 + y2
        let frac = abs(denom) > 1e-12 ? min(max(0.5 * (y0 - y2) / denom, -0.5), 0.5) : 0.0
        let period = Double(bestLag) + frac
        let meanW = sumW / Double(cnt)
        var zero = 0.0
        for v in env { zero += Double(v * v) }
        zero /= Double(n)
        let prominence = min(max((bestVal - meanW) / (zero + 1e-9), 0.0), 1.0)
        let confidence = min(max(prominence * 2.5, 0.0), 1.0)

        // 3) DP beat tracking.
        let alpha = 400.0
        var score = [Double](repeating: 0, count: n)
        var back = [Int](repeating: -1, count: n)
        let pMin = max(kTrunc(period * 0.5), 1)
        let pMax = max(kTrunc(period * 2.0), pMin + 1)
        for t in 0..<n {
            var best = 0.0
            var arg = -1
            let from = t - pMax, to = t - pMin
            var tau = max(0, from)
            while tau <= to {
                let r = log(Double(t - tau) / period)
                let v = score[tau] - alpha * r * r * 0.01
                if arg < 0 || v > best { best = v; arg = tau }
                tau += 1
            }
            score[t] = Double(env[t]) + (arg >= 0 ? max(0.0, best) : 0.0)
            back[t] = (arg >= 0 && best > 0) ? arg : -1
        }
        var end = n - 1
        var endBest = -Double.infinity
        for t in max(0, n - kRound(period) - 1)..<n where score[t] > endBest { endBest = score[t]; end = t }
        var beats: [Int] = []
        var t = end
        while t >= 0 { beats.append(t); t = back[t] }
        beats.reverse()
        return BeatGrid(bpm: 60.0 / (period * hopSec), periodHops: period, confidence: confidence, beats: beats)
    }
}
