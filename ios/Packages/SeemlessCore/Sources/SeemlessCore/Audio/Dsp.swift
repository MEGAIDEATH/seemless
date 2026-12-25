import Foundation

// Port of loopengine Loudness.kt (BS.1770-4 meter + gain decision), Equalizer.kt (ten RBJ peaking
// biquads) and Spectrum.kt (visualizer levels). Gain is one fixed value per track, capped by the
// true peak: no limiter or compressor, so normalisation never clips and never changes dynamics.

public struct LoudnessResult: Codable, Equatable, Sendable {
    /// Integrated loudness, LUFS (≤ -70 = silence).
    public var integratedLufs: Double
    /// Highest inter-sample peak (4× oversampled), dBTP.
    public var truePeakDb: Double
    public var samplePeakDb: Double
    public var sampleRate: Int
    public var channels: Int
    public var measuredSeconds: Double
    public var isSilent: Bool { integratedLufs <= LoudnessMeter.absoluteGate }
    public init(integratedLufs: Double, truePeakDb: Double, samplePeakDb: Double, sampleRate: Int, channels: Int, measuredSeconds: Double) {
        self.integratedLufs = integratedLufs; self.truePeakDb = truePeakDb; self.samplePeakDb = samplePeakDb
        self.sampleRate = sampleRate; self.channels = channels; self.measuredSeconds = measuredSeconds
    }
}

public struct GainDecision: Equatable, Sendable { public let automaticDb: Double, manualDb: Double, appliedDb: Double, peakLimited: Bool }

public enum GainMode: String, Codable, CaseIterable, Sendable {
    case track, album
    public var label: String { self == .track ? "Track gain" : "Album gain" }
}

public enum LoudnessNormalization {
    public static let targetLufs = -18.0
    public static let peakCeilingDb = -1.0
    public static let maxBoostDb = 12.0
    public static let maxCutDb = -24.0
    public static let version = 1
    public static let targets: [Double] = [-23, -18, -16, -14]
    public static let manualRangeDb = 12.0

    public static func gainDb(_ r: LoudnessResult, targetLufs: Double = targetLufs) -> Double { decide(r, targetLufs: targetLufs, manualDb: 0).appliedDb }

    public static func decide(_ r: LoudnessResult?, targetLufs: Double, manualDb: Double) -> GainDecision {
        let silent = r == nil || r!.isSilent
        let auto = silent ? 0 : min(max(targetLufs - r!.integratedLufs, maxCutDb), maxBoostDb)
        let wanted = auto + manualDb
        let peakLimit = silent ? Double.infinity : peakCeilingDb - r!.truePeakDb
        let applied = min(max(min(wanted, peakLimit), maxCutDb - manualRangeDb), maxBoostDb + manualRangeDb)
        return GainDecision(automaticDb: auto, manualDb: manualDb, appliedDb: applied, peakLimited: applied < wanted - 1e-9)
    }

    public static func linear(_ gainDb: Double) -> Float { Float(pow(10, gainDb / 20)) }

    /// Duration-weighted power average of the album's tracks (silent ones left out) and its highest peak.
    public static func album(_ tracks: [(LoudnessResult, Double)]) -> LoudnessResult? {
        let sound = tracks.filter { !$0.0.isSilent && $0.1 > 0 }
        guard let first = sound.first?.0 else { return nil }
        var power = 0.0, dur = 0.0
        for (r, d) in sound { power += d * pow(10, r.integratedLufs / 10); dur += d }
        return LoudnessResult(integratedLufs: 10 * log10(power / dur), truePeakDb: sound.map(\.0.truePeakDb).max()!,
                              samplePeakDb: sound.map(\.0.samplePeakDb).max()!, sampleRate: first.sampleRate, channels: first.channels, measuredSeconds: dur)
    }

    /// A ReplayGain tag as a measurement; without a peak the gain is never raised above 0 dB.
    public static func fromReplayGain(gainDb: Double, peakLinear: Double?) -> LoudnessResult {
        let peakDb = peakLinear.flatMap { $0 > 0 ? 20 * log10($0) : nil } ?? peakCeilingDb
        return LoudnessResult(integratedLufs: -18 - gainDb, truePeakDb: peakDb, samplePeakDb: peakDb, sampleRate: 0, channels: 0, measuredSeconds: 0)
    }
}

/// Streaming BS.1770-4 meter (K-weighting, 400 ms blocks with 75 % overlap, absolute and relative gates, 4× true peak).
public final class LoudnessMeter {
    public static let absoluteGate = -70.0

    public static func measure(_ source: PcmSource, cancel: CancellationFlag? = nil) throws -> LoudnessResult {
        let m = LoudnessMeter(sampleRate: source.sampleRate, channels: source.channels)
        var buf = [Float](repeating: 0, count: 8192 * source.channels)
        try source.seek(to: 0)
        while true {
            if cancel?.isCancelled == true { throw AnalysisCancelledError() }
            let n = try buf.withUnsafeMutableBufferPointer { try source.read(into: $0.baseAddress!, maxFrames: 8192) }
            if n <= 0 { break }
            buf.withUnsafeBufferPointer { m.process($0.baseAddress!, frameCount: n) }
        }
        return m.result()
    }

    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0
        init(_ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) { self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2 }
        mutating func process(_ x: Double) -> Double { let y = b0 * x + z1; z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; return y }
    }

    private let sampleRate: Int, channels: Int
    private var shelf: [Biquad], highPass: [Biquad]
    private let weights: [Double]
    private let subLen: Int
    private var subPos = 0
    private var subSum: [Double]
    private var recent: [[Double]] = []
    private var blocks: [Double] = []
    private var frames: Int64 = 0
    private let oversample: Int
    private let tpTaps = 12
    private let tpFilter: [[Double]]
    private var tpHistory: [[Double]]
    private var tpIdx = 0
    private var truePeak = 0.0, samplePeak = 0.0

    public init(sampleRate: Int, channels: Int) {
        self.sampleRate = sampleRate; self.channels = channels
        let fs = Double(sampleRate)
        shelf = Array(repeating: Self.kShelf(fs), count: channels)
        highPass = Array(repeating: Self.kHighPass(fs), count: channels)
        weights = (0..<channels).map { c in
            if channels == 5 && c >= 3 { return 1.41 }
            if (channels == 6 || channels == 8) && c == 3 { return 0 }
            if (channels == 6 || channels == 8) && c >= 4 { return 1.41 }
            return 1
        }
        subLen = max(1, sampleRate / 10)
        subSum = Array(repeating: 0, count: channels)
        oversample = sampleRate >= 192_000 ? 1 : sampleRate >= 96_000 ? 2 : 4
        tpFilter = Self.designInterpolator(oversample, 12)
        tpHistory = Array(repeating: Array(repeating: 0, count: 12), count: channels)
    }

    public func process(_ interleaved: UnsafePointer<Float>, frameCount: Int) {
        for f in 0..<frameCount {
            let base = f * channels
            for c in 0..<channels {
                let x = Double(interleaved[base + c])
                let a = abs(x)
                if a > samplePeak { samplePeak = a }
                tpHistory[c][tpIdx] = x
                if oversample > 1 {
                    for ph in 0..<oversample {
                        let coef = tpFilter[ph]
                        var acc = 0.0, k = tpIdx
                        for t in 0..<tpTaps { acc += coef[t] * tpHistory[c][k]; k = k == 0 ? tpTaps - 1 : k - 1 }
                        if abs(acc) > truePeak { truePeak = abs(acc) }
                    }
                } else if a > truePeak { truePeak = a }
                if weights[c] > 0 {
                    let y = highPass[c].process(shelf[c].process(x))
                    subSum[c] += y * y
                }
            }
            tpIdx = (tpIdx + 1) % tpTaps
            frames += 1
            subPos += 1
            if subPos == subLen {
                recent.append(subSum); subSum = Array(repeating: 0, count: channels); subPos = 0
                if recent.count > 4 { recent.removeFirst() }
                if recent.count == 4 {
                    var z = 0.0
                    for c in 0..<channels {
                        var s = 0.0
                        for sb in recent { s += sb[c] }
                        z += weights[c] * s / (4.0 * Double(subLen))
                    }
                    blocks.append(z)
                }
            }
        }
    }

    public func result() -> LoudnessResult {
        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(z + 1e-20) }
        func avg(_ a: [Double]) -> Double { a.reduce(0, +) / Double(a.count) }
        let absGated = blocks.filter { lufs($0) > Self.absoluteGate }
        var integrated = -120.0
        if !absGated.isEmpty {
            let rel = lufs(avg(absGated)) - 10
            let gated = absGated.filter { lufs($0) > rel }
            if !gated.isEmpty { integrated = lufs(avg(gated)) }
        }
        let tp = max(truePeak, samplePeak)
        return LoudnessResult(integratedLufs: integrated, truePeakDb: 20 * log10(tp + 1e-20), samplePeakDb: 20 * log10(samplePeak + 1e-20),
                              sampleRate: sampleRate, channels: channels, measuredSeconds: Double(frames) / Double(sampleRate))
    }

    private static func kShelf(_ fs: Double) -> Biquad {
        let f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196
        let k = tan(Double.pi * f0 / fs), vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad((vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0)
    }

    private static func kHighPass(_ fs: Double) -> Biquad {
        let f0 = 38.13547087602444, q = 0.5003270373238773
        let k = tan(Double.pi * f0 / fs)
        let a0 = 1 + k / q + k * k
        return Biquad(1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0)
    }

    private static func designInterpolator(_ l: Int, _ taps: Int) -> [[Double]] {
        if l <= 1 { var a = [Double](repeating: 0, count: taps); a[0] = 1; return [a] }
        let total = l * taps
        let center = Double(total - 1) / 2
        let h: [Double] = (0..<total).map { n in
            let x = (Double(n) - center) / Double(l)
            let sinc = abs(x) < 1e-12 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            let w = 0.5 - 0.5 * cos(2 * Double.pi * (Double(n) + 0.5) / Double(total))
            return sinc * w
        }
        return (0..<l).map { p in (0..<taps).map { t in h[t * l + p] } }
    }
}

// MARK: - Equalizer

public struct EqProfile: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// dB per band, same order as GraphicEqualizer.bandsHz.
    public var gainsDb: [Double]
    public var preampDb: Double
    /// Lowers the level by the largest boost, so a boosted band cannot clip.
    public var clippingProtection: Bool

    public init(name: String, gainsDb: [Double], preampDb: Double = 0, clippingProtection: Bool = true) {
        precondition(gainsDb.count == GraphicEqualizer.bandsHz.count, "need \(GraphicEqualizer.bandsHz.count) bands")
        self.name = name; self.gainsDb = gainsDb; self.preampDb = preampDb; self.clippingProtection = clippingProtection
    }

    public var isFlat: Bool { gainsDb.allSatisfy { $0 == 0 } && preampDb == 0 }
    public var effectivePreampDb: Double { preampDb - (clippingProtection ? max(0, gainsDb.max() ?? 0) : 0) }

    private static func p(_ n: String, _ g: Double...) -> EqProfile { EqProfile(name: n, gainsDb: g) }
    public static let flat = p("Flat", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    public static let presets: [EqProfile] = [
        flat,
        p("Bass Boost", 6, 5, 4, 2, 0, 0, 0, 0, 0, 0),
        p("Bass Reducer", -6, -5, -4, -2, 0, 0, 0, 0, 0, 0),
        p("Treble Boost", 0, 0, 0, 0, 0, 1, 2, 4, 5, 6),
        p("Vocal", -2, -2, -1, 1, 3, 4, 3, 1, 0, -1),
        p("Rock", 4, 3, 2, 0, -1, -1, 1, 3, 4, 4),
        p("Pop", -1, 0, 2, 3, 4, 3, 1, 0, -1, -1),
        p("Classical", 3, 2, 1, 0, 0, 0, 0, 1, 2, 3),
        p("Jazz", 3, 2, 1, 2, -1, -1, 0, 1, 2, 3),
        p("Electronic", 5, 4, 1, 0, -2, 1, 0, 1, 4, 5),
        p("Spoken Word", -4, -3, 0, 2, 4, 4, 3, 1, 0, -2),
        p("Late Night", 3, 2, 1, 0, -1, -1, -2, -2, -3, -4),
    ]
}

/// Ten peaking filters (RBJ, Q 1.41) in series with the preamp. Filter state carries across calls,
/// so loop jumps and buffer boundaries stay seamless. Not used at all when off or flat.
public final class GraphicEqualizer {
    public static let bandsHz: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let q = 1.41
    public static let maxDb = 12.0

    public let sampleRate: Int, channels: Int
    private let n = bandsHz.count
    private var b0: [Double], b1: [Double], b2: [Double], a1: [Double], a2: [Double]
    private var active: [Bool]
    private var state: [[Double]]
    private var pre = 1.0, preTarget = 1.0
    public private(set) var profile: EqProfile?

    public init(sampleRate: Int, channels: Int) {
        self.sampleRate = sampleRate; self.channels = channels
        let n = Self.bandsHz.count
        b0 = Array(repeating: 0, count: n); b1 = b0; b2 = b0; a1 = b0; a2 = b0
        active = Array(repeating: false, count: n)
        state = Array(repeating: Array(repeating: 0, count: channels * 4), count: n)
    }

    /// Call on the audio thread (or before playback starts); nil switches the EQ off.
    public func setProfile(_ p: EqProfile?) {
        profile = p
        guard let p else { preTarget = 1; for i in 0..<n { active[i] = false }; return }
        for i in 0..<n {
            let g = min(max(p.gainsDb[i], -Self.maxDb), Self.maxDb)
            let f = Self.bandsHz[i]
            if g == 0 || f >= Double(sampleRate) / 2 * 0.95 { active[i] = false; continue }
            let a = pow(10, g / 40)
            let w0 = 2 * Double.pi * f / Double(sampleRate)
            let alpha = sin(w0) / (2 * Self.q)
            let c = cos(w0)
            let a0 = 1 + alpha / a
            b0[i] = (1 + alpha * a) / a0; b1[i] = -2 * c / a0; b2[i] = (1 - alpha * a) / a0
            a1[i] = -2 * c / a0; a2[i] = (1 - alpha / a) / a0
            if !active[i] { for k in 0..<state[i].count { state[i][k] = 0 } }
            active[i] = true
        }
        preTarget = pow(10, p.effectivePreampDb / 20)
    }

    public func process(_ buf: UnsafeMutablePointer<Float>, frames: Int) {
        if profile == nil && pre == 1 { return }
        let ch = channels
        if pre != 1 || preTarget != 1 {
            let step = (preTarget - pre) / Double(max(1, frames))
            var g = pre
            for f in 0..<frames { g += step; let gf = Float(g); for c in 0..<ch { buf[f * ch + c] *= gf } }
            pre = preTarget
        }
        for i in 0..<n where active[i] {
            let k0 = b0[i], k1 = b1[i], k2 = b2[i], m1 = a1[i], m2 = a2[i]
            for c in 0..<ch {
                var x1 = state[i][c * 4], x2 = state[i][c * 4 + 1], y1 = state[i][c * 4 + 2], y2 = state[i][c * 4 + 3]
                var idx = c
                for _ in 0..<frames {
                    let x = Double(buf[idx])
                    let y = k0 * x + k1 * x1 + k2 * x2 - m1 * y1 - m2 * y2
                    x2 = x1; x1 = x; y2 = y1; y1 = y
                    buf[idx] = Float(y)
                    idx += ch
                }
                if abs(y1) < 1e-25 { y1 = 0 }
                if abs(y2) < 1e-25 { y2 = 0 }
                state[i][c * 4] = x1; state[i][c * 4 + 1] = x2; state[i][c * 4 + 2] = y1; state[i][c * 4 + 3] = y2
            }
        }
    }

    /// Magnitude response in dB at `hz` for the current profile (the UI curve and tests).
    public func responseDb(_ hz: Double) -> Double {
        var re = 1.0
        let w = 2 * Double.pi * hz / Double(sampleRate)
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        for i in 0..<n where active[i] {
            let nr = b0[i] + b1[i] * c1 + b2[i] * c2, ni = -(b1[i] * s1 + b2[i] * s2)
            let dr = 1 + a1[i] * c1 + a2[i] * c2, di = -(a1[i] * s1 + a2[i] * s2)
            re *= sqrt((nr * nr + ni * ni) / (dr * dr + di * di))
        }
        return 20 * log10(re * preTarget)
    }
}

// MARK: - Spectrum

/// Visualizer levels: 24 log-spaced bands from 40 Hz to 16 kHz in 0…1 (−60…0 dBFS), falling slowly.
/// The audio thread only appends samples to a ring (`feed`, lock-free, no allocation); the UI calls
/// `update()` to analyse the latest 2048 samples, so what is drawn is what is being heard.
public final class SpectrumAnalyzer: @unchecked Sendable {
    public let sampleRate: Int, bands: Int
    private let n = 2048
    private let fft: FFT
    private let window: [Double]
    private let ring: UnsafeMutablePointer<Float>
    private let written = AtomicInt64(0)
    private var re: [Double], im: [Double]
    public private(set) var levels: [Float]
    public private(set) var waveform: [Float]
    private let edges: [Int]

    public init(sampleRate: Int, bands: Int = 24) {
        self.sampleRate = sampleRate; self.bands = bands
        let n = 2048
        fft = FFT(n)
        window = (0..<n).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n - 1)) }
        ring = .allocate(capacity: n); ring.initialize(repeating: 0, count: n)
        re = Array(repeating: 0, count: n); im = re
        levels = Array(repeating: 0, count: bands); waveform = Array(repeating: 0, count: n)
        let nn = n
        edges = (0...bands).map { i in
            let f = 40.0 * pow(16_000.0 / 40.0, Double(i) / Double(bands))
            return min(max(Int(f * Double(nn) / Double(sampleRate)), 1), nn / 2)
        }
    }
    deinit { ring.deallocate() }

    /// Audio thread: mixes to mono and appends.
    public func feed(_ interleaved: UnsafePointer<Float>, frames: Int, channels: Int) {
        var pos = Int(written.value % Int64(n))
        var i = 0
        for _ in 0..<frames {
            var s: Float = 0
            for _ in 0..<channels { s += interleaved[i]; i += 1 }
            ring[pos] = s / Float(channels)
            pos = (pos + 1) % n
        }
        written.add(Int64(frames))
    }

    /// UI thread: recomputes the levels from the latest samples. Returns false until enough audio arrived.
    @discardableResult
    public func update() -> Bool {
        let w = written.value
        guard w >= Int64(n) else { return false }
        let pos = Int(w % Int64(n))
        for k in 0..<n { let v = ring[(pos + k) % n]; waveform[k] = v; re[k] = Double(v) * window[k]; im[k] = 0 }
        fft.transform(&re, &im)
        for b in 0..<bands {
            var peak = 0.0
            for k in edges[b]..<max(edges[b] + 1, edges[b + 1]) { peak = max(peak, (re[k] * re[k] + im[k] * im[k]).squareRoot()) }
            let db = 20 * log10(max(peak / (Double(n) / 4), 1e-6))
            let v = Float(min(max((db + 60) / 60, 0), 1))
            levels[b] = v >= levels[b] ? v : levels[b] * 0.85 + v * 0.15
        }
        return true
    }

    /// Fades the bars out (paused playback).
    public func decay() { for b in 0..<bands { levels[b] *= 0.85 } }

    public func waveformPoints(_ points: Int = 128) -> [Float] {
        let per = n / points
        return (0..<points).map { p in
            var v: Float = 0
            for k in p * per..<(p + 1) * per where abs(waveform[k]) > abs(v) { v = waveform[k] }
            return min(max(v, -1), 1)
        }
    }

    public func bandOf(_ hz: Double) -> Int {
        let x = hz * Double(n) / Double(sampleRate)
        return min(max(edges.lastIndex { Double($0) <= x } ?? 0, 0), bands - 1)
    }
}
