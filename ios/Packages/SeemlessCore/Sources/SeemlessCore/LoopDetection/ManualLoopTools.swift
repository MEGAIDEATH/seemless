import Foundation

/// Helpers for loops set by hand in the editor.
public enum ManualLoopTools {
    /// Seam quality of a hand-set loop: the waveform correlation of 40 ms just before B with 40 ms just
    /// before A (what the listener hears across the jump), and the crossfade the detector would use
    /// for that correlation (`Crossfade.recommendedMs`).
    public static func measureSeam(_ factory: PcmSourceFactory, start: Int64, end: Int64) throws -> (correlation: Double, crossfadeMs: Int) {
        let src = try factory()
        defer { src.close() }
        let win = max(Int(Double(src.sampleRate) * 0.04), 16)
        let b = toMono(try src.readRegion(from: max(end - Int64(win), 0), frames: win), channels: src.channels)
        let a = toMono(try src.readRegion(from: max(start - Int64(win), 0), frames: win), channels: src.channels)
        let n = min(a.count, b.count)
        let rho = n > 16 ? Crossfade.correlation(b, a, len: n) : 0
        let loopMs = (end - start) * 1000 / Int64(src.sampleRate)
        return (rho, Crossfade.recommendedMs(rho: rho, loopMs: loopMs))
    }

    /// Moves a boundary to the nearest rising zero crossing within ±`radiusMs` (fewer clicks on hard cuts).
    public static func nearestZeroCrossing(_ factory: PcmSourceFactory, frame: Int64, radiusMs: Int = 5) throws -> Int64 {
        let src = try factory()
        defer { src.close() }
        let r = Int(Double(src.sampleRate) * Double(radiusMs) / 1000)
        let from = max(frame - Int64(r), 0)
        let mono = toMono(try src.readRegion(from: from, frames: 2 * r + 1), channels: src.channels)
        var best = frame, bestDist = Int64.max
        if mono.count > 1 {
            for i in 1..<mono.count where mono[i - 1] < 0 && mono[i] >= 0 {
                let f = from + Int64(i)
                let d = abs(f - frame)
                if d < bestDist { bestDist = d; best = f }
            }
        }
        return best
    }
}

/// Peak envelope for drawing a waveform, computed by decoding the file once (constant memory).
public enum WaveformBuilder {
    /// Returns `buckets` peaks in 0...1 and the total frame count.
    public static func peaks(_ factory: PcmSourceFactory, buckets: Int, cancel: CancellationFlag = .none) throws -> (peaks: [Float], totalFrames: Int64) {
        let src = try factory()
        defer { src.close() }
        var total = src.totalFrames
        if total <= 0 { total = 1 }
        let perBucket = max(Double(total) / Double(buckets), 1)
        var peaks = [Float](repeating: 0, count: buckets)
        var buf = [Float](repeating: 0, count: 8192 * src.channels)
        var pos: Int64 = 0
        try src.seek(to: 0)
        while true {
            if cancel.isCancelled { throw AnalysisCancelledError() }
            let n = try buf.withUnsafeMutableBufferPointer { try src.read(into: $0.baseAddress!, maxFrames: 8192) }
            if n <= 0 { break }
            for f in 0..<n {
                var m: Float = 0
                for c in 0..<src.channels { m = max(m, abs(buf[f * src.channels + c])) }
                let b = min(Int(Double(pos + Int64(f)) / perBucket), buckets - 1)
                if m > peaks[b] { peaks[b] = m }
            }
            pos += Int64(n)
        }
        return (peaks, src.totalFrames > 0 ? src.totalFrames : pos)
    }
}
