import Foundation

/// A seekable stream of decoded PCM audio, delivered as interleaved float frames in [-1, 1].
/// Port of `PcmSource` (loopengine/Pcm.kt). Positions are always frames (one sample per channel).
public protocol PcmSource: AnyObject {
    var sampleRate: Int { get }
    var channels: Int { get }
    /// Total number of frames, or -1 when unknown.
    var totalFrames: Int64 { get }
    /// Frame index of the next frame `read` will return.
    var position: Int64 { get }
    /// Sample-accurate seek. Implementations discard decoder pre-roll themselves.
    func seek(to frame: Int64) throws
    /// Reads up to `maxFrames` interleaved frames into `dst` (index 0 on). Returns frames read, 0 at the end.
    func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int
    /// Human-readable description of how the audio is decoded.
    var decodedFormat: String { get }
    func close()
}

/// Opens independent instances of the same audio (the loop renderer needs two at once).
public typealias PcmSourceFactory = () throws -> PcmSource

/// Cooperative cancellation for long analyses.
public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public static let none = CancellationFlag()
}

public struct AnalysisCancelledError: Error {}

public enum PcmError: Error, LocalizedError {
    case unreadable(String)
    case unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .unreadable(let s): return s
        case .unsupported(let s): return s
        }
    }
}

/// In-memory source (tests, short previews).
public final class ArrayPcmSource: PcmSource {
    private let data: [Float]
    public let channels: Int
    public let sampleRate: Int
    public let totalFrames: Int64
    public private(set) var position: Int64 = 0
    public var decodedFormat: String { "In-memory PCM" }

    public init(data: [Float], channels: Int, sampleRate: Int) {
        self.data = data
        self.channels = channels
        self.sampleRate = sampleRate
        self.totalFrames = Int64(data.count / channels)
    }

    public func seek(to frame: Int64) { position = min(max(frame, 0), totalFrames) }

    public func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
        let n = Int(min(Int64(maxFrames), totalFrames - position))
        if n <= 0 { return 0 }
        data.withUnsafeBufferPointer { src in
            dst.update(from: src.baseAddress! + Int(position) * channels, count: n * channels)
        }
        position += Int64(n)
        return n
    }

    public func close() {}
}

public extension PcmSource {
    /// Reads exactly `frames` frames from `frameStart` into a new interleaved array (shorter at EOF).
    func readRegion(from frameStart: Int64, frames: Int) throws -> [Float] {
        try seek(to: max(frameStart, 0))
        var out = [Float](repeating: 0, count: max(frames, 0) * channels)
        var got = 0
        let chunk = 4096
        try out.withUnsafeMutableBufferPointer { buf in
            while got < frames {
                let n = try read(into: buf.baseAddress! + got * channels, maxFrames: min(chunk, frames - got))
                if n <= 0 { break }
                got += n
            }
        }
        if got < frames { out.removeSubrange((got * channels)...) }
        return out
    }
}

/// Down-mixes interleaved frames to mono.
public func toMono(_ x: [Float], channels: Int) -> [Float] {
    if channels == 1 { return x }
    let frames = x.count / channels
    var out = [Float](repeating: 0, count: frames)
    let inv: Float = 1 / Float(channels)
    for f in 0..<frames {
        var s: Float = 0
        let base = f * channels
        for c in 0..<channels { s += x[base + c] }
        out[f] = s * inv
    }
    return out
}

// MARK: - Kotlin-compatible numeric helpers (needed for an exact port)

/// Kotlin `roundToInt()` / Java `Math.round`: floor(x + 0.5).
@inline(__always) func kRound(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
@inline(__always) func kRound64(_ x: Double) -> Int64 { Int64((x + 0.5).rounded(.down)) }
/// Kotlin `Double.toInt()`: truncation toward zero, saturating, NaN → 0.
@inline(__always) func kTrunc(_ x: Double) -> Int {
    if x.isNaN { return 0 }
    if x >= Double(Int.max) { return Int.max }
    if x <= Double(Int.min) { return Int.min }
    return Int(x)
}

extension Sequence {
    /// Stable sort, like Kotlin's `sortedBy`/`sortedByDescending` (TimSort is stable).
    public func stableSorted(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { a, b in
            if areInIncreasingOrder(a.element, b.element) { return true }
            if areInIncreasingOrder(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }
}
