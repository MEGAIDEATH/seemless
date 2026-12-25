import Foundation

/// Correlation-adaptive constant-power crossfade (port of loopengine/Crossfade.kt).
///
/// Mixing an outgoing signal x (gain g_out) with an incoming y (gain g_in) gives an expected power of
/// g_out² + g_in² + 2ρ·g_out·g_in. Starting from the sine/cosine pair, the gains are rescaled so this
/// stays exactly 1 across the fade: ρ = 0 (unrelated material) → classic equal-power fade, no dip;
/// ρ = 1 (identical, phase-aligned material) → equal-gain fade, no +3 dB bump. Negative ρ clamps to 0.
public enum Crossfade {
    /// Fills `gIn`/`gOut` with `length` gains for a fade with seam correlation `rho`.
    public static func gains(length: Int, rho: Double) -> (gIn: [Float], gOut: [Float]) {
        let r = min(max(rho, 0.0), 1.0)
        var gIn = [Float](repeating: 0, count: length)
        var gOut = [Float](repeating: 0, count: length)
        for i in 0..<length {
            let t = (Double(i) + 0.5) / Double(length)
            let theta = t * Double.pi / 2
            let p = sin(theta), q = cos(theta)
            let k = 1.0 / (p * p + q * q + 2 * r * p * q).squareRoot()
            gIn[i] = Float(p * k)
            gOut[i] = Float(q * k)
        }
        return (gIn, gOut)
    }

    /// Expected relative output power at fade position t in 0...1 (tests).
    public static func expectedPower(t: Double, rho: Double) -> Double {
        let r = min(max(rho, 0.0), 1.0)
        let theta = t * Double.pi / 2
        let p = sin(theta), q = cos(theta)
        let k = 1.0 / (p * p + q * q + 2 * r * p * q).squareRoot()
        let gi = p * k, go = q * k
        return gi * gi + go * go + 2 * rho * gi * go
    }

    /// Pearson correlation of two mono buffers over `len` samples.
    public static func correlation(_ a: [Float], _ b: [Float], offA: Int = 0, offB: Int = 0, len: Int? = nil) -> Double {
        let len = len ?? min(a.count - offA, b.count - offB)
        if len <= 1 { return 0 }
        var sa = 0.0, sb = 0.0
        for i in 0..<len { sa += Double(a[offA + i]); sb += Double(b[offB + i]) }
        let ma = sa / Double(len), mb = sb / Double(len)
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<len {
            let x = Double(a[offA + i]) - ma, y = Double(b[offB + i]) - mb
            num += x * y; da += x * x; db += y * y
        }
        let den = (da * db).squareRoot()
        let r = den < 1e-12 ? 0.0 : num / den
        return r.isNaN ? 0.0 : r
    }

    /// Recommended fade length: short for well-correlated seams, longer to smear textures.
    public static func recommendedMs(rho: Double, loopMs: Int64) -> Int {
        let r = min(max(rho, 0.0), 1.0)
        let ms = 25 + (1.0 - r) * 175
        return kTrunc(max(min(ms, Double(loopMs) / 4.0), 5.0))
    }
}

/// RMS level of `len` samples from `off`, in dB.
public func rmsDb(_ x: [Float], off: Int = 0, len: Int? = nil) -> Double {
    let len = len ?? (x.count - off)
    if len <= 0 { return -120.0 }
    var s = 0.0
    for i in off..<(off + len) { s += Double(x[i] * x[i]) }
    return 10 * log10(s / Double(len) + 1e-12)
}
