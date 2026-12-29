import Foundation

/// The producer side of playback, independent of the audio API (port of the render logic of the
/// Android SeemlessAudioEngine): the current track's LoopRenderer, the pre-opened next track
/// (gapless hand-over at its exact last sample), AutoMix transitions starting at the plan's mix-out
/// sample, loudness gain with a 0.75 s glide, and the equalizer. Output frames are counted in the
/// caller's index space (the ring buffer's write index), so anchors and events can be matched to
/// what is being heard.
///
/// Not thread-safe: the caller serialises access (PlaybackEngine holds its lock).
public final class PlaybackChain {
    public struct Anchor: Equatable { public let outputFrame: Int64; public let sourceFrame: Int64 }
    public enum Event: Equatable {
        /// The track `token` starts being heard at `outputFrame` (gapless hand-over or the middle of a mix).
        case advanced(from: Int, to: Int, outputFrame: Int64)
        /// A seamless loop jumped back (one completed pass) around `outputFrame`.
        case loopPass(token: Int, outputFrame: Int64)
        /// An AutoMix transition starts / ends at `outputFrame`.
        case mixStarted(token: Int, outputFrame: Int64)
        case mixEnded(outputFrame: Int64)
        /// Nothing more to play after `outputFrame`.
        case ended(outputFrame: Int64)
    }

    public static let nearEndSeconds = 8

    private final class Slot {
        let token: Int
        let renderer: LoopRenderer
        var gain: Float
        var plan: MixPlan?
        let beatSec: Double
        /// A transition that was rendered ahead of time (`LiveMix`); it is played instead of a plan.
        var live: RenderedMix?
        init(token: Int, renderer: LoopRenderer, gain: Float, plan: MixPlan?, beatSec: Double) {
            self.token = token; self.renderer = renderer; self.gain = gain; self.plan = plan; self.beatSec = beatSec
        }
    }
    private final class Mixing {
        let a: LoopRenderer, b: Slot, tr: MixTransition
        var swapped = false
        var lastAnchor: Int64 = 0
        init(a: LoopRenderer, b: Slot, tr: MixTransition) { self.a = a; self.b = b; self.tr = tr }
    }

    /// A rendered transition being played: `b` waits at the frame at which its own recording goes on.
    private final class LiveMixing {
        let a: LoopRenderer, b: Slot, mix: RenderedMix, gainA: Float, gainB: Float
        var at = 0, swapped = false, lastAnchor: Int64 = 0
        init(a: LoopRenderer, b: Slot, mix: RenderedMix, gainA: Float) { self.a = a; self.b = b; self.mix = mix; self.gainA = gainA; gainB = b.gain }
    }

    public let sampleRate: Int
    public let channels: Int
    private var current: Slot?
    private var next: Slot?
    private var mix: Mixing?
    private var liveMix: LiveMixing?
    /// Output index of the next frame produced.
    public private(set) var outputPosition: Int64 = 0
    /// current renderer's renderedFrames + offset = output index.
    private var offset: Int64 = 0
    private var gain: Float = 1, targetGain: Float = 1, glideStep: Float = 0
    private var transitionsSeen = 0
    private var anchors: [Anchor] = []
    private var events: [Event] = []
    private var ended = false
    private let eq: GraphicEqualizer
    private var scratch: [Float] = []

    public init(sampleRate: Int, channels: Int) {
        self.sampleRate = sampleRate; self.channels = channels
        eq = GraphicEqualizer(sampleRate: sampleRate, channels: channels)
    }

    // MARK: control

    public var currentToken: Int? { current?.token }
    public var currentRenderer: LoopRenderer? { current?.renderer }
    public var isMixing: Bool { mix != nil || liveMix != nil }
    public var hasEnded: Bool { ended }
    public var hasNext: Bool { next != nil }

    /// Makes `renderer` the current track from output index `at` (after a flush or at start).
    public func setCurrent(token: Int, renderer: LoopRenderer, gain: Float, at: Int64) {
        precondition(renderer.sampleRate == sampleRate && renderer.channels == channels, "format differs: use a new chain")
        closeAll()
        current = Slot(token: token, renderer: renderer, gain: gain, plan: nil, beatSec: 0.5)
        self.gain = gain; targetGain = gain
        transitionsSeen = renderer.transitionsCompleted
        resetOutput(to: at)
        ended = false
    }

    /// After a seek on the current renderer and a ring flush to index `at`. Cancels a mix in progress.
    public func resetOutput(to at: Int64) {
        if let m = mix { cancelMix(m) }
        if let m = liveMix { liveMix = nil; if m.swapped { m.a.close() } else { m.b.renderer.close() } }
        outputPosition = at
        guard let r = current?.renderer else { return }
        offset = at - r.renderedFrames
        _ = r.drainJumps()
        anchors.append(Anchor(outputFrame: at, sourceFrame: r.sourcePosition))
        ended = false
        // a plan whose mix-out point has passed becomes a plain gapless start (as on Android)
    }

    /// The next track, gapless, or with an AutoMix transition (`plan`). Same format only.
    @discardableResult
    public func setNext(token: Int, renderer: LoopRenderer, gain: Float, plan: MixPlan?, beatSec: Double, live: RenderedMix? = nil) -> Bool {
        guard renderer.sampleRate == sampleRate && renderer.channels == channels else { renderer.close(); return false }
        next?.renderer.close()
        next = Slot(token: token, renderer: renderer, gain: gain, plan: plan?.style == MixStyle.none ? nil : plan, beatSec: beatSec)
        if let live, live.rate == sampleRate, channels <= 2, !live.samples.isEmpty { next?.live = live; next?.plan = nil }
        if ended && current != nil {
            // the current song already ran out: the next one follows straight on
            ended = false
            events.removeAll { if case .ended = $0 { return true }; return false }
        }
        return true
    }

    public func clearNext() { next?.renderer.close(); next = nil }

    /// Withdraws only the mix of the offered next track (it then starts gaplessly).
    public func dropNextMix() { next?.plan = nil; next?.live = nil }

    /// Loudness gain of `token`; a change while it plays glides over ~0.75 s. The next track simply starts with it.
    public func setGain(token: Int, _ g: Float) {
        if let nx = next, nx.token == token { nx.gain = g; return }
        guard current?.token == token else { return }
        targetGain = g
        // a straight 0.75 s glide from the current level (the Android engine recomputes the slope per
        // buffer, which makes the glide slightly exponential; the result is the same inaudible change)
        glideStep = abs(targetGain - gain) / (0.75 * Float(sampleRate))
    }

    public func setEqualizer(_ profile: EqProfile?) { eq.setProfile(profile.flatMap { $0.isFlat ? nil : $0 }) }

    public func drainAnchors() -> [Anchor] { defer { anchors.removeAll(keepingCapacity: true) }; return anchors }
    public func drainEvents() -> [Event] { defer { events.removeAll(keepingCapacity: true) }; return events }

    public func close() { closeAll() }

    private func closeAll() {
        if let m = mix { m.a.close(); if !m.swapped { m.b.renderer.close() } }
        mix = nil
        if let m = liveMix { m.a.close(); if !m.swapped { m.b.renderer.close() } }
        liveMix = nil
        current?.renderer.close(); current = nil
        next?.renderer.close(); next = nil
    }

    // MARK: rendering

    /// Renders up to `frames` frames. Returns fewer only at the end of everything queued.
    public func render(into dst: UnsafeMutablePointer<Float>, frames: Int) throws -> Int {
        var produced = 0
        while produced < frames && !ended {
            let n = try renderStep(dst + produced * channels, frames - produced)
            if n == 0 && !ended { break }
            produced += n
        }
        return produced
    }

    private func renderStep(_ dst: UnsafeMutablePointer<Float>, _ want: Int) throws -> Int {
        if let m = mix { return try renderMix(m, dst, want) }
        if let m = liveMix { return renderLive(m, dst, want) }
        guard let cur = current else { ended = true; events.append(.ended(outputFrame: outputPosition)); return 0 }
        let r = cur.renderer
        var frames = want
        if let nx = next, !r.loopEnabled, let live = nx.live {
            // the seam was made for exactly this frame; past it the next song simply follows
            let start = Int64((live.aUntilSec * Double(sampleRate)).rounded()), pos = r.sourcePosition
            if pos > start { nx.live = nil }
            else if pos == start { startLive(cur, nx, live); return renderLive(liveMix!, dst, want) }
            else { frames = Int(min(Int64(frames), start - pos)) }
        }
        if let nx = next, !r.loopEnabled, let plan = nx.plan {
            let outStart = Int64(plan.mixStartSec * Double(sampleRate))
            let pos = r.sourcePosition
            if pos > outStart + Int64(sampleRate / 20) { nx.plan = nil }
            else if pos >= outStart { startMix(cur, nx, plan); return try renderMix(mix!, dst, want) }
            else { frames = Int(min(Int64(frames), outStart - pos)) }
        }
        let n = try r.render(into: dst, frames: frames)
        for j in r.drainJumps() { anchors.append(Anchor(outputFrame: j.outputFrame + offset, sourceFrame: j.sourceFrame)) }
        if r.transitionsCompleted > transitionsSeen {
            transitionsSeen = r.transitionsCompleted
            events.append(.loopPass(token: cur.token, outputFrame: outputPosition + Int64(n)))
        }
        if n > 0 {
            applyGain(dst, n)
            eq.process(dst, frames: n)
            outputPosition += Int64(n)
        }
        if n < frames {
            if let nx = next, !r.loopEnabled { swapTo(nx) } else { ended = true; events.append(.ended(outputFrame: outputPosition)) }
        }
        return n
    }

    private func applyGain(_ buf: UnsafeMutablePointer<Float>, _ frames: Int) {
        let samples = frames * channels
        if gain == 1 && targetGain == 1 { return }
        if gain == targetGain { for i in 0..<samples { buf[i] *= gain }; return }
        let dir: Float = targetGain > gain ? 1 : -1
        let perFrame = max(glideStep, 1e-7)
        var i = 0
        while i < samples {
            for c in 0..<channels { buf[i + c] *= gain }
            gain += dir * perFrame
            if (dir > 0 && gain >= targetGain) || (dir < 0 && gain <= targetGain) { gain = targetGain }
            i += channels
        }
    }

    /// Straight into the pre-opened next track at its first sample.
    private func swapTo(_ nx: Slot) {
        let from = current?.token ?? -1
        current?.renderer.close()
        next = nil
        current = nx
        offset = outputPosition - nx.renderer.renderedFrames
        for j in nx.renderer.drainJumps() { anchors.append(Anchor(outputFrame: j.outputFrame + offset, sourceFrame: j.sourceFrame)) }
        anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: nx.renderer.sourcePosition))
        gain = nx.gain; targetGain = nx.gain
        transitionsSeen = nx.renderer.transitionsCompleted
        events.append(.advanced(from: from, to: nx.token, outputFrame: outputPosition))
    }

    private func startMix(_ cur: Slot, _ nx: Slot, _ plan: MixPlan) {
        let b = nx.renderer
        let inStart = min(max(Int64(plan.inStartSec * Double(b.sampleRate)), 0), max(0, b.totalFrames - 1))
        if inStart > 0 { try? b.seek(to: inStart) }
        _ = b.drainJumps(); _ = cur.renderer.drainJumps()
        next = nil
        // during the mix the outgoing song's position advances with the output
        anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: cur.renderer.sourcePosition))
        let a = cur.renderer
        let tr = MixTransition(readA: { try a.render(into: $0, frames: $1) }, readB: { try b.render(into: $0, frames: $1) },
                               channels: channels, sampleRate: sampleRate, plan: plan, gainA: targetGain, gainB: nx.gain, beatSec: nx.beatSec)
        mix = Mixing(a: a, b: nx, tr: tr)
        events.append(.mixStarted(token: nx.token, outputFrame: outputPosition))
    }

    private func startLive(_ cur: Slot, _ nx: Slot, _ live: RenderedMix) {
        let b = nx.renderer
        try? b.seek(to: min(max(Int64((live.bFromSec * Double(sampleRate)).rounded()), 0), max(0, b.totalFrames - 1)))
        _ = b.drainJumps(); _ = cur.renderer.drainJumps()
        next = nil
        liveMix = LiveMixing(a: cur.renderer, b: nx, mix: live, gainA: gain)
        nx.live = nil
        events.append(.mixStarted(token: nx.token, outputFrame: outputPosition))
        anchorLive(liveMix!)
    }

    private func renderLive(_ m: LiveMixing, _ dst: UnsafeMutablePointer<Float>, _ want: Int) -> Int {
        let total = m.mix.samples.count / 2, rate = Double(sampleRate), swapAt = Int(m.mix.swapSec * rate)
        // stops at the change of songs, so it is reported where it is heard
        let n = min(want, (m.swapped ? total : max(min(swapAt, total), m.at)) - m.at)
        let from = m.mix.leadSec * rate, over = max(m.mix.overlapSec * rate, 1), gB = m.gainB
        m.mix.samples.withUnsafeBufferPointer { s in
            for i in 0..<n {
                let k = m.at + i, t = Float(min(max((Double(k) - from) / over, 0), 1)), g = m.gainA + (gB - m.gainA) * t
                if channels == 2 { dst[2 * i] = s[2 * k] * g; dst[2 * i + 1] = s[2 * k + 1] * g } else { dst[i] = (s[2 * k] + s[2 * k + 1]) / 2 * g }
            }
        }
        if n > 0 { eq.process(dst, frames: n); outputPosition += Int64(n); m.at += n }
        if !m.swapped && m.at >= min(swapAt, total) {
            let from = current?.token ?? -1, b = m.b.renderer
            current = m.b; m.swapped = true
            offset = outputPosition - b.renderedFrames
            gain = m.gainB; targetGain = m.b.gain
            transitionsSeen = b.transitionsCompleted
            events.append(.advanced(from: from, to: m.b.token, outputFrame: outputPosition))
            anchorLive(m)
            // nothing was rendered when the songs change at once: go straight on
            if n == 0 && m.at < total { return renderLive(m, dst, want) }
        } else if outputPosition - m.lastAnchor >= Int64(sampleRate / 4) { anchorLive(m) }
        if m.at >= total {
            m.a.close(); liveMix = nil
            offset = outputPosition - m.b.renderer.renderedFrames
            anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: m.b.renderer.sourcePosition))
            events.append(.mixEnded(outputFrame: outputPosition))
        }
        return n
    }

    private func anchorLive(_ m: LiveMixing) {
        m.lastAnchor = outputPosition
        let t = Double(m.at) / Double(sampleRate)
        anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: Int64((m.swapped ? m.mix.positionB(at: t) : m.mix.positionA(at: t)) * Double(sampleRate))))
    }

    private func renderMix(_ m: Mixing, _ dst: UnsafeMutablePointer<Float>, _ want: Int) throws -> Int {
        let n = try m.tr.render(into: dst, frames: want)
        _ = m.a.drainJumps()
        let bj = m.b.renderer.drainJumps()
        if m.swapped { for j in bj { anchors.append(Anchor(outputFrame: j.outputFrame + offset, sourceFrame: j.sourceFrame)) } }
        if n > 0 { eq.process(dst, frames: n); outputPosition += Int64(n) }
        if !m.swapped && m.tr.pastMiddle { swapMix(m) }
        else if outputPosition - m.lastAnchor >= Int64(sampleRate / 4) { anchorStretched(m) }
        if m.tr.finished || n == 0 {
            if !m.swapped { swapMix(m) }
            m.a.close()
            mix = nil
            if m.tr.plan.stretchIn != 1 {
                // the incoming song was read ahead while its tempo changed: from here the two agree again
                offset = outputPosition - m.b.renderer.renderedFrames
                anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: m.b.renderer.sourcePosition))
            }
            events.append(.mixEnded(outputFrame: outputPosition))
        }
        return n
    }

    /// While a song's tempo is changed its position does not follow the output frame for frame.
    private func anchorStretched(_ m: Mixing) {
        m.lastAnchor = outputPosition
        let plan = m.tr.plan
        if m.swapped {
            guard plan.stretchIn != 1, !m.b.renderer.loopEnabled else { return }
            anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: m.b.renderer.sourcePosition - Int64(m.tr.unheardB)))
        } else if plan.stretch != 1 {
            anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: m.a.sourcePosition - Int64(m.tr.unheardA)))
        }
    }

    /// The incoming song becomes the current track at the middle of the overlap.
    private func swapMix(_ m: Mixing) {
        let from = current?.token ?? -1
        let b = m.b.renderer
        current = m.b
        offset = outputPosition - b.renderedFrames
        anchors.append(Anchor(outputFrame: outputPosition, sourceFrame: max(0, b.sourcePosition - Int64(m.tr.unheardB))))
        m.swapped = true
        gain = m.b.gain; targetGain = m.b.gain
        transitionsSeen = b.transitionsCompleted
        events.append(.advanced(from: from, to: m.b.token, outputFrame: outputPosition))
    }

    /// Before the middle the outgoing song plays on alone; after it, the incoming one.
    private func cancelMix(_ m: Mixing) {
        mix = nil
        if m.swapped { m.a.close(); return }
        m.b.renderer.close()
    }
}
