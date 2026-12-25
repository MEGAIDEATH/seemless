import Foundation

/// Produces a continuous PCM stream from a track, repeating a loop region indefinitely with
/// sample-accurate, crossfaded transitions. Port of loopengine/LoopRenderer.kt.
///
/// Design: a dual-decoder renderer. The primary source plays forward. Shortly before loop end B, a
/// second, independent decoder is positioned (sample-accurately) at the matching point before A.
/// Across the crossfade window both are decoded in lock-step and mixed with the correlation-adaptive
/// constant-power curve from `Crossfade`; afterwards the second decoder becomes the primary and the
/// old one is kept as a spare. Nothing is ever seeked in the audible path, so there is no gap, no
/// decoder priming glitch and no click.
///
///  - The intro (before A) plays once; the loop engages when B is reached.
///  - Enabling the loop when the playhead is already past the crossfade start uses a longer musical
///    fade back to A (playback never reaches the physical end).
///  - Disabling the loop lets playback continue past B to the end. A transition in progress completes.
///
/// Not thread-safe: call every method from one thread (the audio producer thread).
public final class LoopRenderer {
    public struct Jump: Equatable { public let outputFrame: Int64; public let sourceFrame: Int64 }

    private let factory: PcmSourceFactory
    private var primary: PcmSource
    private var spare: PcmSource?
    private var incoming: PcmSource?
    private var incomingStart: Int64 = -1

    public let sampleRate: Int
    public let channels: Int
    public let totalFrames: Int64
    public var decodedFormat: String { primary.decodedFormat }

    public private(set) var region: LoopRegion?
    public private(set) var loopEnabled = false
    /// Lead time at which the second decoder is positioned ahead of the crossfade.
    public var prepareLeadFrames: Int64
    /// Fade used when the loop is engaged from beyond its end.
    public var lateEngageFrames: Int
    /// Completed B→A transitions since the last seek.
    public private(set) var transitionsCompleted = 0

    private var outputFrames: Int64 = 0
    private var pendingJumps: [Jump] = []

    private final class Transition {
        let length: Int, midSource: Int64, gIn: [Float], gOut: [Float]
        var done = 0
        var jumpRecorded = false
        init(length: Int, midSource: Int64, gIn: [Float], gOut: [Float]) {
            self.length = length; self.midSource = midSource; self.gIn = gIn; self.gOut = gOut
        }
    }

    private var transition: Transition?
    private let blockFrames = 4096
    private var bufA: UnsafeMutablePointer<Float>
    private var bufB: UnsafeMutablePointer<Float>

    public init(factory: @escaping PcmSourceFactory) throws {
        self.factory = factory
        primary = try factory()
        sampleRate = primary.sampleRate
        channels = primary.channels
        totalFrames = primary.totalFrames
        prepareLeadFrames = Int64(sampleRate) * 2
        lateEngageFrames = Int(Double(sampleRate) * 1.5)
        bufA = .allocate(capacity: blockFrames * channels)
        bufB = .allocate(capacity: blockFrames * channels)
    }

    deinit {
        close()
        bufA.deallocate(); bufB.deallocate()
    }

    /// Source frame of the next frame `render` will output.
    public var sourcePosition: Int64 {
        if let t = transition, t.done >= t.length / 2 { return incoming?.position ?? primary.position }
        return primary.position
    }

    /// Total frames rendered so far.
    public var renderedFrames: Int64 { outputFrames }

    public func setLoop(_ region: LoopRegion?, enabled: Bool) {
        let r = region.map(clampRegion)
        self.region = r
        loopEnabled = enabled && r != nil
        if incoming != nil && transition == nil && (r == nil || incomingStart != prepTarget(r!)) { recycleIncoming() }
    }

    public func setLoopEnabled(_ enabled: Bool) { setLoop(region, enabled: enabled) }

    public func seek(to frame: Int64) throws {
        if transition != nil { transition = nil; recycleIncoming() }
        try primary.seek(to: min(max(frame, 0), totalFrames > 0 ? totalFrames : Int64.max))
        transitionsCompleted = 0
        pendingJumps.append(Jump(outputFrame: outputFrames, sourceFrame: primary.position))
    }

    /// Discontinuities in the output→source mapping since the last call (for position reporting).
    public func drainJumps() -> [Jump] {
        defer { pendingJumps.removeAll(keepingCapacity: true) }
        return pendingJumps
    }

    /// Renders up to `frames` interleaved frames into `dst`. Returns fewer only at the physical end
    /// of the track with looping inactive.
    public func render(into dst: UnsafeMutablePointer<Float>, frames: Int) throws -> Int {
        var produced = 0
        while produced < frames {
            if let tr = transition {
                produced += try mixTransition(tr, dst, produced, frames - produced)
                continue
            }
            let pos = primary.position
            var limit = frames - produced
            if let r = region, loopEnabled {
                let (pre, _) = splitCrossfade(r)
                let xfStart = r.endFrame - pre
                if pos < xfStart {
                    let untilXf = xfStart - pos
                    if untilXf <= prepareLeadFrames && incoming == nil { try prepareIncoming(prepTarget(r)) }
                    limit = Int(min(Int64(limit), untilXf))
                } else if pos == xfStart {
                    try startTransition(r, late: false); continue
                } else {
                    try startTransition(r, late: true); continue
                }
            }
            let got = try readInto(primary, dst + produced * channels, limit)
            if got <= 0 { break }
            produced += got
            outputFrames += Int64(got)
        }
        return produced
    }

    private func mixTransition(_ tr: Transition, _ dst: UnsafeMutablePointer<Float>, _ offset: Int, _ maxFrames: Int) throws -> Int {
        guard let inc = incoming else { fatalError("transition without incoming source") }
        let n = min(maxFrames, tr.length - tr.done, blockFrames)
        let gotOut = try readFully(primary, bufA, n)
        let gotIn = try readFully(inc, bufB, n)
        if gotOut < n { (bufA + gotOut * channels).initialize(repeating: 0, count: (n - gotOut) * channels) }
        if gotIn < n { (bufB + gotIn * channels).initialize(repeating: 0, count: (n - gotIn) * channels) }
        for i in 0..<n {
            let gi = tr.gIn[tr.done + i], go = tr.gOut[tr.done + i]
            let base = i * channels
            let d = (offset + i) * channels
            for c in 0..<channels { dst[d + c] = bufA[base + c] * go + bufB[base + c] * gi }
        }
        let half = tr.length / 2
        if !tr.jumpRecorded && tr.done + n > half {
            pendingJumps.append(Jump(outputFrame: outputFrames + Int64(half - tr.done), sourceFrame: tr.midSource))
            tr.jumpRecorded = true
        }
        tr.done += n
        outputFrames += Int64(n)
        if tr.done >= tr.length {
            let old = primary
            primary = inc
            incoming = nil
            incomingStart = -1
            spare?.close()
            spare = old
            transition = nil
            transitionsCompleted += 1
        }
        return n
    }

    private func startTransition(_ r: LoopRegion, late: Bool) throws {
        let length: Int, target: Int64, rho: Double
        if late {
            length = lateEngageFrames
            target = r.startFrame
            rho = 0
            recycleIncoming()
        } else {
            let (pre, post) = splitCrossfade(r)
            length = Int(pre + post)
            target = prepTarget(r)
            rho = r.correlation
        }
        if length <= 0 {
            // zero-length crossfade: sample-exact cut (only when the region leaves no room)
            try primary.seek(to: r.startFrame)
            pendingJumps.append(Jump(outputFrame: outputFrames, sourceFrame: r.startFrame))
            transitionsCompleted += 1
            return
        }
        if incoming == nil || incomingStart != target { try prepareIncoming(target) }
        let g = Crossfade.gains(length: length, rho: rho)
        transition = Transition(length: length, midSource: target + Int64(length / 2), gIn: g.gIn, gOut: g.gOut)
    }

    private func prepTarget(_ r: LoopRegion) -> Int64 { r.startFrame - splitCrossfade(r).pre }

    /// Splits the crossfade around the seam, respecting file boundaries.
    private func splitCrossfade(_ r: LoopRegion) -> (pre: Int64, post: Int64) {
        let x = Int64(r.crossfadeFrames)
        let room = totalFrames > 0 ? totalFrames - r.endFrame : x
        var post = min(x / 2, room)
        let pre = min(x - post, r.startFrame)
        if pre + post < x { post = min(x - pre, room) }
        return (pre, post)
    }

    private func clampRegion(_ r: LoopRegion) -> LoopRegion {
        let end = totalFrames > 0 ? min(r.endFrame, totalFrames) : r.endFrame
        let start = min(max(r.startFrame, 0), end - 1)
        let maxXf = Int(min((end - start) / 2, Int64(Int32.max)))
        return LoopRegion(startFrame: start, endFrame: end, crossfadeFrames: min(r.crossfadeFrames, maxXf), correlation: r.correlation)
    }

    private func prepareIncoming(_ target: Int64) throws {
        let src: PcmSource
        if let i = incoming { src = i } else if let s = spare { src = s; spare = nil } else { src = try factory() }
        try src.seek(to: max(target, 0))
        incoming = src
        incomingStart = target
    }

    private func recycleIncoming() {
        guard let inc = incoming else { return }
        incoming = nil
        incomingStart = -1
        if spare == nil { spare = inc } else { inc.close() }
    }

    private func readInto(_ src: PcmSource, _ dst: UnsafeMutablePointer<Float>, _ frames: Int) throws -> Int {
        var total = 0
        while total < frames {
            let got = try src.read(into: dst + total * channels, maxFrames: min(frames - total, blockFrames))
            if got <= 0 { break }
            total += got
        }
        return total
    }

    private func readFully(_ src: PcmSource, _ dst: UnsafeMutablePointer<Float>, _ frames: Int) throws -> Int {
        var total = 0
        while total < frames {
            let got = try src.read(into: dst + total * channels, maxFrames: frames - total)
            if got <= 0 { break }
            total += got
        }
        return total
    }

    private var closed = false
    public func close() {
        if closed { return }
        closed = true
        primary.close()
        incoming?.close()
        spare?.close()
        incoming = nil
        spare = nil
    }
}
