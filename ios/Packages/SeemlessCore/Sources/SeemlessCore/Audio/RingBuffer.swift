import Foundation
import CAtomics

/// Lock-free single-producer / single-consumer ring of interleaved float frames.
///
/// The producer (a normal-priority thread running `LoopRenderer`, which decodes files) writes; the
/// consumer (the real-time audio render callback) reads. The render callback never decodes, locks or
/// allocates, which is what keeps playback glitch-free.
public final class FrameRingBuffer {
    public let channels: Int
    public let capacityFrames: Int
    private let storage: UnsafeMutablePointer<Float>
    private let writeIndex: UnsafeMutablePointer<seemless_atomic_i64>
    private let readIndex: UnsafeMutablePointer<seemless_atomic_i64>
    private let flushTarget: UnsafeMutablePointer<seemless_atomic_i64>

    public init(capacityFrames: Int, channels: Int) {
        self.capacityFrames = capacityFrames
        self.channels = channels
        storage = .allocate(capacity: capacityFrames * channels)
        storage.initialize(repeating: 0, count: capacityFrames * channels)
        writeIndex = .allocate(capacity: 1)
        readIndex = .allocate(capacity: 1)
        flushTarget = .allocate(capacity: 1)
        seemless_atomic_init(writeIndex, 0)
        seemless_atomic_init(readIndex, 0)
        seemless_atomic_init(flushTarget, 0)
    }

    deinit {
        storage.deallocate(); writeIndex.deallocate(); readIndex.deallocate(); flushTarget.deallocate()
    }

    /// Frames ready to read.
    public var availableToRead: Int { Int(seemless_atomic_load(writeIndex) - seemless_atomic_load(readIndex)) }
    /// Free frames for the producer.
    public var availableToWrite: Int { capacityFrames - availableToRead }
    /// Total frames ever read (the consumer's clock, used for position reporting).
    public var totalRead: Int64 { seemless_atomic_load(readIndex) }
    /// Total frames ever written.
    public var totalWritten: Int64 { seemless_atomic_load(writeIndex) }

    /// Producer: copies up to `frames` frames; returns how many fitted.
    @discardableResult
    public func write(_ src: UnsafePointer<Float>, frames: Int) -> Int {
        let w = seemless_atomic_load(writeIndex)
        let r = seemless_atomic_load(readIndex)
        let n = min(frames, capacityFrames - Int(w - r))
        if n <= 0 { return 0 }
        var start = Int(w % Int64(capacityFrames))
        var done = 0
        while done < n {
            let run = min(n - done, capacityFrames - start)
            (storage + start * channels).update(from: src + done * channels, count: run * channels)
            done += run
            start = 0
        }
        seemless_atomic_store(writeIndex, w + Int64(n))
        return n
    }

    /// Consumer: reads up to `frames` frames into `dst` (interleaved); returns how many were available.
    /// Frames the producer asked to drop (`requestFlush`) are skipped first.
    public func read(into dst: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        let w = seemless_atomic_load(writeIndex)
        var r = seemless_atomic_load(readIndex)
        let flush = seemless_atomic_load(flushTarget)
        if flush > r { r = min(flush, w); seemless_atomic_store(readIndex, r) }
        let n = min(frames, Int(w - r))
        if n <= 0 { return 0 }
        var start = Int(r % Int64(capacityFrames))
        var done = 0
        while done < n {
            let run = min(n - done, capacityFrames - start)
            dst.advanced(by: done * channels).update(from: storage + start * channels, count: run * channels)
            done += run
            start = 0
        }
        seemless_atomic_store(readIndex, r + Int64(n))
        return n
    }

    /// Producer: everything written so far is stale (after a seek or a track change); the consumer
    /// skips it on its next read. Returns the write index from which fresh audio starts.
    @discardableResult
    public func requestFlush() -> Int64 {
        let w = seemless_atomic_load(writeIndex)
        seemless_atomic_store(flushTarget, w)
        return w
    }
}

/// Maps frames heard (the consumer's clock) to positions in the source file, using the jumps the
/// renderer reports (loop transitions and seeks). Thread-safe.
public final class PositionMap: @unchecked Sendable {
    private struct Anchor { let output: Int64; let source: Int64 }
    private let lock = NSLock()
    private var anchors: [Anchor] = [Anchor(output: 0, source: 0)]

    public init() {}

    /// Producer: rendered output frame `outputFrame` corresponds to source frame `sourceFrame`.
    public func addAnchor(outputFrame: Int64, sourceFrame: Int64) {
        lock.lock(); defer { lock.unlock() }
        anchors.removeAll { $0.output >= outputFrame }
        anchors.append(Anchor(output: outputFrame, source: sourceFrame))
    }

    public func reset(outputFrame: Int64, sourceFrame: Int64) {
        lock.lock(); defer { lock.unlock() }
        anchors = [Anchor(output: outputFrame, source: sourceFrame)]
    }

    /// Source frame being heard after `played` output frames.
    public func sourceFrame(atOutput played: Int64) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        var a = anchors[0]
        var dropBefore = 0
        for (i, x) in anchors.enumerated() where x.output <= played { a = x; dropBefore = i }
        if dropBefore > 0 { anchors.removeFirst(dropBefore) } // anchors already passed are no longer needed
        // right after a seek or a song change, audio from before it is still being skipped: the position is the new one
        return a.source + max(0, played - a.output)
    }
}

/// A 64-bit value shared between threads without locks (safe to touch from the audio render thread).
public final class AtomicInt64: @unchecked Sendable {
    private let p: UnsafeMutablePointer<seemless_atomic_i64>
    public init(_ value: Int64 = 0) { p = .allocate(capacity: 1); seemless_atomic_init(p, value) }
    deinit { p.deallocate() }
    public var value: Int64 {
        get { seemless_atomic_load(p) }
        set { seemless_atomic_store(p, newValue) }
    }
    @discardableResult public func add(_ v: Int64) -> Int64 { seemless_atomic_add(p, v) + v }
}
