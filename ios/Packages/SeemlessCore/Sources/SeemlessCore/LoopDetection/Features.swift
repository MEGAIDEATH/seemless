import Foundation

// Port of loopengine/Features.kt. Arithmetic deliberately mirrors the Kotlin code (Float where Kotlin
// stores Float, Double where Kotlin computes in Double) so both platforms find the same loops.

/// In-place iterative radix-2 complex FFT with cached twiddles.
final class FFT {
    let n: Int
    private let cosT: [Double]
    private let sinT: [Double]
    private let rev: [Int]

    init(_ n: Int) {
        precondition(n > 1 && n & (n - 1) == 0, "FFT size must be a power of two")
        self.n = n
        cosT = (0..<n / 2).map { cos(-2.0 * Double.pi * Double($0) / Double(n)) }
        sinT = (0..<n / 2).map { sin(-2.0 * Double.pi * Double($0) / Double(n)) }
        let bits = n.trailingZeroBitCount
        rev = (0..<n).map { i in Int(UInt32(i).bitReversed >> UInt32(32 - bits)) }
    }

    func transform(_ re: inout [Double], _ im: inout [Double]) {
        for i in 0..<n {
            let j = rev[i]
            if j > i { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var size = 2
        while size <= n {
            let half = size / 2
            let step = n / size
            var start = 0
            while start < n {
                var k = 0
                for j in start..<(start + half) {
                    let wr = cosT[k], wi = sinT[k]
                    let l = j + half
                    let tr = re[l] * wr - im[l] * wi
                    let ti = re[l] * wi + im[l] * wr
                    re[l] = re[j] - tr; im[l] = im[j] - ti
                    re[j] += tr; im[j] += ti
                    k += step
                }
                start += size
            }
            size *= 2
        }
    }
}

private extension UInt32 {
    var bitReversed: UInt32 {
        var v = self, r: UInt32 = 0
        for _ in 0..<32 { r = (r << 1) | (v & 1); v >>= 1 }
        return r
    }
}

/// Frame-level audio descriptors for one track, indexed by hop. Multi-dimensional features are row-major.
public struct AudioFeatures {
    public let hopSeconds: Double
    public let frames: Int
    /// RMS level per hop in dBFS.
    public let rmsDb: [Float]
    /// Peak absolute amplitude per hop (0...1), used for the waveform display.
    public let peak: [Float]
    /// Zero-crossing rate per hop.
    public let zcr: [Float]
    /// Log-band energies in dB, frames × bandCount.
    public let bandsDb: [Float]
    public let bandCount: Int
    /// L2-normalised 12-bin pitch-class profile, frames × 12.
    public let chroma: [Float]
    /// Positive spectral flux (onset strength).
    public let onset: [Float]
}

/// Streaming feature extractor: mono samples are pushed in chunks; a Hann-windowed FFT frame is
/// analysed every `hop` samples. Memory grows with the number of hops, never with the audio length.
final class FeatureExtractor {
    let sampleRate: Int, frameSize: Int, hop: Int, bandCount: Int
    /// Octave-weighted chroma (AutoMix on Android). The loop detector uses plain chroma, as in 1.0.
    let weightChroma: Bool
    private let fft: FFT
    private let window: [Double]
    private var ring: [Float]
    private var filled = 0
    private var sinceLast = 0
    private var re: [Double]
    private var im: [Double]
    private let bins: Int
    private var prevLogMag: [Double]
    private var hasPrev = false
    private var bandEdges: [Int]
    private let chromaBin: [Int]
    private let chromaWeight: [Double]

    private var rms: [Float] = []
    private var peaks: [Float] = []
    private var zcrs: [Float] = []
    private var bands: [Float] = []
    private var chromaL: [Float] = []
    private var onsets: [Float] = []

    init(sampleRate: Int, frameSize: Int, hop: Int, bandCount: Int = 32, weightChroma: Bool = true) {
        self.sampleRate = sampleRate; self.frameSize = frameSize; self.hop = hop
        self.bandCount = bandCount; self.weightChroma = weightChroma
        fft = FFT(frameSize)
        window = (0..<frameSize).map { 0.5 - 0.5 * cos(2.0 * Double.pi * Double($0) / Double(frameSize)) }
        ring = [Float](repeating: 0, count: frameSize)
        re = [Double](repeating: 0, count: frameSize)
        im = [Double](repeating: 0, count: frameSize)
        bins = frameSize / 2
        prevLogMag = [Double](repeating: 0, count: bins + 1)
        let nyq = Double(sampleRate) / 2.0
        let fLo = 40.0
        let fHi = min(12000.0, nyq * 0.95)
        let bins = self.bins
        var edges = (0...bandCount).map { b -> Int in
            let f = fLo * pow(fHi / fLo, Double(b) / Double(bandCount))
            return min(max(kRound(f / nyq * Double(bins)), 1), bins)
        }
        for b in 1...bandCount where edges[b] <= edges[b - 1] { edges[b] = min(bins, edges[b - 1] + 1) }
        bandEdges = edges
        chromaWeight = (0...bins).map { k in
            let f = Double(k) * nyq / Double(bins)
            return f <= 0 ? 0.0 : exp(-0.5 * pow(log(f / 523.25) / log(2.0) / 2.0, 2))
        }
        chromaBin = (0...bins).map { k in
            let f = Double(k) * nyq / Double(bins)
            if f < 55.0 || f > 5000.0 { return -1 }
            let midi = 69.0 + 12.0 * log(f / 440.0) / log(2.0)
            return ((kRound(midi) % 12) + 12) % 12
        }
    }

    var frames: Int { rms.count }

    /// Pushes `count` mono samples.
    func push(_ samples: UnsafePointer<Float>, count: Int) {
        var i = 0
        while i < count {
            if filled < frameSize {
                let take = min(frameSize - filled, count - i)
                for k in 0..<take { ring[filled + k] = samples[i + k] }
                filled += take; sinceLast += take; i += take
                if filled == frameSize && sinceLast >= hop { sinceLast = 0; analyseFrame() }
                continue
            }
            let need = hop - sinceLast
            let take = min(need, count - i, frameSize)
            // shift left by `take`, append new samples
            for k in 0..<(frameSize - take) { ring[k] = ring[k + take] }
            for k in 0..<take { ring[frameSize - take + k] = samples[i + k] }
            sinceLast += take; i += take
            if sinceLast >= hop { sinceLast = 0; analyseFrame() }
        }
    }

    private func analyseFrame() {
        var sumSq = 0.0
        var pk: Float = 0
        var zc = 0
        for i in 0..<frameSize {
            let s = ring[i]
            sumSq += Double(s * s)
            let a = abs(s)
            if a > pk { pk = a }
            if i > 0 && (s >= 0) != (ring[i - 1] >= 0) { zc += 1 }
            re[i] = Double(s) * window[i]
            im[i] = 0
        }
        rms.append(Float(10.0 * log10(sumSq / Double(frameSize) + 1e-12)))
        peaks.append(pk)
        zcrs.append(Float(zc) / Float(frameSize))

        fft.transform(&re, &im)
        var chroma = [Double](repeating: 0, count: 12)
        var flux = 0.0
        let norm = 4.0 / Double(frameSize * frameSize)
        for b in 0..<bandCount {
            var e = 0.0
            let upper = max(bandEdges[b + 1], bandEdges[b] + 1)
            for k in bandEdges[b]..<upper { e += re[k] * re[k] + im[k] * im[k] }
            bands.append(Float(10.0 * log10(e * norm + 1e-12)))
        }
        let top = min(bins, frameSize / 2 - 1)
        if top >= 1 {
            for k in 1...top {
                let p = re[k] * re[k] + im[k] * im[k]
                let mag = p.squareRoot()
                let logMag = log(1.0 + 100.0 * mag * 2.0 / Double(frameSize))
                if hasPrev {
                    let d = logMag - prevLogMag[k]
                    if d > 0 { flux += d }
                }
                prevLogMag[k] = logMag
                let c = chromaBin[k]
                if c >= 0 { chroma[c] += weightChroma ? mag * chromaWeight[k] : mag }
            }
        }
        onsets.append(hasPrev ? Float(flux) : 0)
        hasPrev = true
        var cn = 0.0
        for c in 0..<12 { cn += chroma[c] * chroma[c] }
        cn = cn.squareRoot()
        for c in 0..<12 { chromaL.append(cn > 1e-9 ? Float(chroma[c] / cn) : 0) }
    }

    func finish() -> AudioFeatures {
        AudioFeatures(hopSeconds: Double(hop) / Double(sampleRate), frames: rms.count, rmsDb: rms, peak: peaks,
                      zcr: zcrs, bandsDb: bands, bandCount: bandCount, chroma: chromaL, onset: onsets)
    }
}

/// Integer-factor decimator with a windowed-sinc anti-alias filter (brings 44.1/48 kHz+ down to ~22–24 kHz).
final class Decimator {
    static let taps = 31
    let factor: Int
    private let h: [Float]
    private var hist: [Float]
    private var histLen = 0
    private var phase = 0

    init(factor: Int, taps: Int = Decimator.taps) {
        precondition(factor >= 1)
        self.factor = factor
        let m = factor == 1 ? 1 : taps
        if factor == 1 {
            h = [1]
        } else {
            let fc = 0.45 / Double(factor)
            let mid = Double(m - 1) / 2.0
            let tmp: [Double] = (0..<m).map { i in
                let x = Double(i) - mid
                let sinc = x == 0.0 ? 2 * fc : sin(2 * Double.pi * fc * x) / (Double.pi * x)
                let w = 0.42 - 0.5 * cos(2 * Double.pi * Double(i) / Double(m - 1)) + 0.08 * cos(4 * Double.pi * Double(i) / Double(m - 1))
                return sinc * w
            }
            var sum = 0.0
            for v in tmp { sum += v }
            h = tmp.map { Float($0 / sum) }
        }
        hist = [Float](repeating: 0, count: h.count)
    }

    /// Decimates `count` samples into `out`; returns the number of output samples.
    func process(_ input: UnsafePointer<Float>, count: Int, out: UnsafeMutablePointer<Float>) -> Int {
        if factor == 1 {
            out.update(from: input, count: count); return count
        }
        var o = 0
        let m = h.count
        for i in 0..<count {
            hist[histLen % m] = input[i]
            histLen += 1
            phase += 1
            if phase == factor {
                phase = 0
                var acc: Float = 0
                var idx = histLen - 1
                for t in 0..<m {
                    let v: Float = idx >= 0 ? hist[idx % m] : 0
                    acc += h[t] * v
                    idx -= 1
                }
                out[o] = acc; o += 1
            }
        }
        return o
    }
}
