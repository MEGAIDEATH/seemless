import Foundation

/// Takes a stretch of music apart into four roles, as far as that is possible without a trained model: drums (what
/// is short in time and wide in pitch), bass (what is steady and low), lead (what is steady and in the middle of
/// the stereo picture, where voices are), and the bed (everything else). The four always add up to the recording
/// exactly, so nothing is lost or coloured while all of them are open.
///
/// Drums and tones are told apart by median filters along time and pitch, a published method (Fitzgerald, 2010).
final class SoundRoles {
    struct Gains: Equatable {
        var drums = 1.0, bass = 1.0, lead = 1.0, bed = 1.0
        /// Drums below 200 Hz (the kick).
        var kick = 1.0
        /// The bed below 320 Hz, and the frequency above which the bed is dulled (nil: not at all).
        var warmth = 1.0
        var dull: Double?
        static let open = Gains(), shut = Gains(drums: 0, bass: 0, lead: 0, bed: 0, kick: 0, warmth: 0)
    }

    let rate: Int, frames: Int
    /// Interleaved stereo.
    private let x: [Float]
    static let size = 4096, hop = 1024
    private let fft = FFT(SoundRoles.size), window: [Double]
    private let columns: Int
    private static let bins = size / 2 + 1
    /// 0…1 for each column and bin: how much of it is drums, and how much of the rest is lead.
    private var drum: [Float], lead: [Float]
    /// Level of the lead in each column (mean square).
    private(set) var leadLevel: [Double]

    init(_ samples: [Float], rate: Int, cancel: CancellationFlag? = nil) throws {
        x = samples; self.rate = rate; frames = samples.count / 2
        let n = Self.size
        window = (0..<n).map { (0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n))).squareRoot() }
        columns = (frames + n) / Self.hop + 1
        let bins = Self.bins, columns = columns
        var level = [Float](repeating: 0, count: columns * bins), centre = level
        drum = level; lead = level; leadLevel = [Double](repeating: 0, count: columns)
        var re = [Double](repeating: 0, count: n), im = re
        for c in 0..<columns {
            if cancel?.isCancelled == true { throw AnalysisCancelledError() }
            load(c, &re, &im)
            for k in 0..<bins {
                let (l, r) = Self.split(re, im, k)
                let pl = l.0 * l.0 + l.1 * l.1, pr = r.0 * r.0 + r.1 * r.1
                level[c * bins + k] = Float((pl + pr).squareRoot())
                centre[c * bins + k] = Float(max(0, 2 * (l.0 * r.0 + l.1 * r.1) / (pl + pr + 1e-12)))
            }
        }
        // a recording without a stereo picture says nothing about where the voice is
        var same = 0.0, all = 0.0
        for i in stride(from: 0, to: level.count, by: 7) { let p = Double(level[i] * level[i]); same += p * Double(centre[i]); all += p }
        let mono = same > 0.995 * all
        let hz = Double(rate) / Double(n), reach = 8
        var time = [Float](repeating: 0, count: 2 * reach + 1), pitch = time
        for c in 0..<columns {
            if cancel?.isCancelled == true { throw AnalysisCancelledError() }
            var led = 0.0
            for k in 0..<bins {
                let i = c * bins + k, own = level[i]
                guard own > 1e-5 else { continue }
                for d in -reach...reach {
                    let cc = min(max(c + d, 0), columns - 1), kk = min(max(k + d, 0), bins - 1)
                    time[d + reach] = level[cc * bins + k]; pitch[d + reach] = level[c * bins + kk]
                }
                let steady = Self.median(&time), wide = Self.median(&pitch)
                let p = wide * wide / (wide * wide + steady * steady + 1e-12)
                drum[i] = p
                let f = Double(k) * hz
                guard f > 180, f < 7000 else { continue }
                let band = min(1, (f - 180) / 120) * min(1, (7000 - f) / 2000)
                let mid = mono ? 0.6 : pow(Double(centre[i]), 6)
                let v = band * mid
                lead[i] = Float(v)
                led += pow(Double(own) * v * Double(1 - p), 2)
            }
            leadLevel[c] = led / Double(n) / Double(n)
        }
    }

    /// Column `c` is centred on this frame.
    static func centre(_ c: Int) -> Int { c * hop - size / 2 }

    private func load(_ c: Int, _ re: inout [Double], _ im: inout [Double]) {
        let start = Self.centre(c) - Self.size / 2
        for i in 0..<Self.size {
            let f = start + i
            if f >= 0 && f < frames { re[i] = Double(x[2 * f]) * window[i]; im[i] = Double(x[2 * f + 1]) * window[i] } else { re[i] = 0; im[i] = 0 }
        }
        fft.transform(&re, &im)
    }

    /// Both channels go through one transform; this takes them apart again.
    @inline(__always) private static func split(_ re: [Double], _ im: [Double], _ k: Int) -> ((Double, Double), (Double, Double)) {
        let j = (size - k) & (size - 1)
        return (((re[k] + re[j]) / 2, (im[k] - im[j]) / 2), ((im[k] + im[j]) / 2, (re[j] - re[k]) / 2))
    }

    /// Of 17 values, sorted in place.
    @inline(__always) private static func median(_ v: inout [Float]) -> Float {
        v.withUnsafeMutableBufferPointer { p in
            for i in 1..<p.count { let x = p[i]; var j = i; while j > 0 && p[j - 1] > x { p[j] = p[j - 1]; j -= 1 }; p[j] = x }
            return p[p.count / 2]
        }
    }

    /// The music with each role at its level; `at` is asked for the level at a frame. The lead alone comes as well
    /// when wanted (for its echo).
    func render(cancel: CancellationFlag? = nil, leadToo: Bool = false, at gains: (Int) -> Gains) throws -> (mix: [Float], lead: [Float]) {
        let n = Self.size, bins = Self.bins, hz = Double(rate) / Double(n)
        var out = [Float](repeating: 0, count: frames * 2), alone = leadToo ? out : []
        var re = [Double](repeating: 0, count: n), im = re, ro = re, io = re, rl = re, il = re
        func add(_ c: Int, _ re: inout [Double], _ im: inout [Double], _ to: inout [Float]) {
            // the inverse transform by way of the forward one, real and imaginary part exchanged
            fft.transform(&im, &re)
            let start = Self.centre(c) - n / 2, scale = 1 / (2 * Double(n))
            for i in 0..<n { let f = start + i; if f >= 0 && f < frames { to[2 * f] += Float(re[i] * window[i] * scale); to[2 * f + 1] += Float(im[i] * window[i] * scale) } }
        }
        for c in 0..<columns {
            if cancel?.isCancelled == true { throw AnalysisCancelledError() }
            let g = gains(min(max(Self.centre(c), 0), frames - 1))
            if g == .shut && !leadToo { continue }
            load(c, &re, &im)
            for k in 0..<bins {
                let f = Double(k) * hz, d = Double(drum[c * bins + k]), l = Double(lead[c * bins + k])
                let kick = f < 200 ? 1 : max(0, 1 - (f - 200) / 100), low = f < 160 ? 1 : max(0, 1 - (f - 160) / 80)
                var bed = g.bed
                if f < 400 { bed *= g.warmth + (1 - g.warmth) * min(1, max(0, (f - 240) / 160)) }
                if let cut = g.dull { bed /= (1 + pow(f / cut, 4)).squareRoot() }
                let tone = low * g.bass + (1 - low) * (l * g.lead + (1 - l) * bed)
                let v = d * (kick * g.kick + (1 - kick) * g.drums) + (1 - d) * tone, j = (n - k) & (n - 1)
                ro[k] = re[k] * v; io[k] = im[k] * v
                if j != k { ro[j] = re[j] * v; io[j] = im[j] * v }
                if leadToo {
                    let s = (1 - d) * (1 - low) * l
                    rl[k] = re[k] * s; il[k] = im[k] * s
                    if j != k { rl[j] = re[j] * s; il[j] = im[j] * s }
                }
            }
            add(c, &ro, &io, &out)
            if leadToo { add(c, &rl, &il, &alone) }
        }
        return (out, alone)
    }
}
