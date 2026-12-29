import AVFoundation
import SeemlessCore

/// Seemless's audio engine on iOS.
///
/// ```
///  producer thread                                         real-time render thread
///  PlaybackChain: LoopRenderer(s), AutoMix, gain, EQ ──▶ FrameRingBuffer ──▶ AVAudioSourceNode ──▶ mixer
///                                                                              └─▶ SpectrumAnalyzer (visualizer)
/// ```
/// Loops are rendered by `LoopRenderer`, sample-accurately, ahead of time on a producer thread; the
/// render callback only copies from a lock-free ring (and appends to the visualizer's ring), so it
/// never decodes, locks or allocates. No timer or `seek` decides when a loop repeats, when the next
/// song starts (gapless) or when an AutoMix transition begins: all of that is part of the rendered
/// stream (`PlaybackChain`). The ring holds about 0.37 s; changes take effect on audio not yet
/// rendered, and seeks flush the ring.
///
/// All public methods are called from the main thread.
final class PlaybackEngine {
    /// Replaced as a whole after iOS resets its media services (the old object is unusable then).
    private(set) var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var nodeFormat: (rate: Int, channels: Int)?

    /// Guards `chain`, `ring` and the token tables between the main thread and the producer thread.
    private let stateLock = NSLock()
    private var chain: PlaybackChain?
    private(set) var ring: FrameRingBuffer?
    private let positions = PositionMap()
    /// Ring index at which the audio ends (-1: not reached).
    private let endIndex = AtomicInt64(-1)
    /// Render callbacks that found the ring empty while playing (diagnostics).
    let underruns = AtomicInt64(0)
    private let playingFlag = AtomicInt64(0)
    /// Events from the producer, delivered to the main thread once the audio they refer to is heard.
    private var pendingEvents: [PlaybackChain.Event] = []
    private var trackInfo: [Int: (totalFrames: Int64, format: String)] = [:]
    private(set) var spectrum: SpectrumAnalyzer?
    private var eqProfile: EqProfile?

    private var producer: Thread?
    private let wake = DispatchSemaphore(value: 0)
    private let running = AtomicInt64(1)
    private let blockFrames = 1024
    private(set) var sampleRate = 44_100
    private(set) var channels = 2
    let manualRendering: Bool
    /// The track being heard (token given to `load`/`setNext`).
    private(set) var heardToken = 0
    /// Set when the current file could not be decoded further; the song then ends there (diagnostics).
    let decodeFailures = AtomicInt64(0)

    init(manualRendering: Bool = false) {
        self.manualRendering = manualRendering
        if manualRendering {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            try? engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
        }
        let t = Thread { [weak self] in self?.produceLoop() }
        t.name = "Seemless audio producer"
        t.qualityOfService = .userInteractive
        producer = t
        t.start()
    }

    deinit {
        running.value = 0
        wake.signal()
    }

    func shutdown() {
        running.value = 0
        wake.signal()
        engine.stop()
        stateLock.lock(); chain?.close(); chain = nil; stateLock.unlock()
    }

    // MARK: control (main thread)

    /// Loads a track. Playback starts at `startFrame` with the given loop applied.
    func load(_ factory: @escaping PcmSourceFactory, startFrame: Int64, region: LoopRegion?, loopEnabled: Bool, token: Int = 0, gain: Float = 1) throws {
        let r = try LoopRenderer(factory: factory)
        r.setLoop(region, enabled: loopEnabled)
        if startFrame > 0 { try r.seek(to: startFrame) }
        _ = r.drainJumps()
        let needsNewNode = nodeFormat.map { $0.rate != r.sampleRate || $0.channels != r.channels } ?? true
        if needsNewNode {
            let wasRunning = engine.isRunning
            engine.stop()
            stateLock.lock()
            chain?.close()
            let newRing = FrameRingBuffer(capacityFrames: max(r.sampleRate * 3 / 8, 4 * blockFrames), channels: r.channels)
            ring = newRing
            let c = PlaybackChain(sampleRate: r.sampleRate, channels: r.channels)
            c.setEqualizer(eqProfile)
            c.setCurrent(token: token, renderer: r, gain: gain, at: 0)
            chain = c
            positions.reset(outputFrame: 0, sourceFrame: max(startFrame, 0))
            _ = c.drainAnchors()
            spectrum = SpectrumAnalyzer(sampleRate: r.sampleRate)
            resetTokens(token, r)
            stateLock.unlock()
            rebuildNode(rate: r.sampleRate, channels: r.channels, ring: newRing)
            if wasRunning || playingFlag.value == 1 { try? startEngine() }
        } else {
            stateLock.lock()
            let base = ring!.requestFlush()
            chain!.setCurrent(token: token, renderer: r, gain: gain, at: base)
            positions.reset(outputFrame: base, sourceFrame: max(startFrame, 0))
            _ = chain!.drainAnchors()
            resetTokens(token, r)
            stateLock.unlock()
        }
        endIndex.value = -1
        sampleRate = r.sampleRate
        channels = r.channels
        wake.signal()
    }

    private func resetTokens(_ token: Int, _ r: LoopRenderer) {
        pendingEvents.removeAll()
        trackInfo = [token: (r.totalFrames, r.decodedFormat)]
        heardToken = token
    }

    /// A song opened ahead of time. Opening reads the file (for some formats all of it), so it is done
    /// on a background queue; only `setNext` touches the engine.
    final class PreparedTrack {
        fileprivate let renderer: LoopRenderer
        fileprivate init(_ r: LoopRenderer) { renderer = r }
    }

    static func prepare(_ factory: @escaping PcmSourceFactory, region: LoopRegion?, loopEnabled: Bool, startFrame: Int64) throws -> PreparedTrack {
        let r = try LoopRenderer(factory: factory)
        r.setLoop(region, enabled: loopEnabled)
        if startFrame > 0 { try? r.seek(to: startFrame) }
        _ = r.drainJumps()
        return PreparedTrack(r)
    }

    /// Opens the song that follows: it starts at the exact last sample of the current one (gapless), or
    /// with the AutoMix transition `plan`. Returns false when the format differs (then the normal
    /// end-and-load happens).
    @discardableResult
    func setNext(token: Int, factory: @escaping PcmSourceFactory, gain: Float, plan: MixPlan?, beatSec: Double,
                 region: LoopRegion? = nil, loopEnabled: Bool = false, startFrame: Int64 = 0) -> Bool {
        guard let p = try? Self.prepare(factory, region: region, loopEnabled: loopEnabled, startFrame: startFrame) else { return false }
        return setNext(token: token, prepared: p, gain: gain, plan: plan, beatSec: beatSec)
    }

    @discardableResult
    func setNext(token: Int, prepared: PreparedTrack, gain: Float, plan: MixPlan?, beatSec: Double, live: RenderedMix? = nil) -> Bool {
        let r = prepared.renderer
        stateLock.lock(); defer { stateLock.unlock() }
        guard let c = chain, c.setNext(token: token, renderer: r, gain: gain, plan: plan, beatSec: beatSec, live: live) else { return false }
        trackInfo[token] = (r.totalFrames, r.decodedFormat)
        if endIndex.value >= 0 { pendingEvents.removeAll { if case .ended = $0 { return true }; return false } }
        endIndex.value = -1
        wake.signal()
        return true
    }

    func clearNext() { stateLock.lock(); chain?.clearNext(); stateLock.unlock() }
    /// Did the song that follows get its place in the stream (tests)?
    var hasNext: Bool { stateLock.lock(); defer { stateLock.unlock() }; return chain?.hasNext ?? false }
    func dropNextMix() { stateLock.lock(); chain?.dropNextMix(); stateLock.unlock() }

    func setGain(token: Int, _ g: Float) { stateLock.lock(); chain?.setGain(token: token, g); stateLock.unlock() }

    func setEqualizer(_ p: EqProfile?) {
        stateLock.lock(); eqProfile = p; chain?.setEqualizer(p); stateLock.unlock()
    }

    func unload() {
        engine.pause()
        playingFlag.value = 0
        stateLock.lock()
        chain?.close()
        _ = ring?.requestFlush()
        pendingEvents.removeAll()
        stateLock.unlock()
    }

    func setLoop(_ region: LoopRegion?, enabled: Bool) {
        stateLock.lock()
        chain?.currentRenderer?.setLoop(region, enabled: enabled)
        stateLock.unlock()
        endIndex.value = -1
        wake.signal()
    }

    func seek(toFrame frame: Int64) {
        stateLock.lock()
        if let c = chain, let r = c.currentRenderer, let ring {
            try? r.seek(to: frame)
            let base = ring.requestFlush()
            c.resetOutput(to: base)
            _ = c.drainAnchors()
            positions.reset(outputFrame: base, sourceFrame: r.sourcePosition)
            if let t = c.currentToken { heardToken = t }
            pendingEvents.removeAll { if case .loopPass = $0 { return true }; return false }
        }
        stateLock.unlock()
        endIndex.value = -1
        wake.signal()
    }

    func play() throws {
        playingFlag.value = 1
        wake.signal()
        do { try startEngine() } catch { playingFlag.value = 0; throw error }
    }

    func pause() {
        playingFlag.value = 0
        if !manualRendering { engine.pause() }
    }

    var isPlaying: Bool { playingFlag.value == 1 }
    var isRunning: Bool { engine.isRunning }
    var isMixing: Bool { stateLock.lock(); defer { stateLock.unlock() }; return chain?.isMixing ?? false }

    var totalFrames: Int64 { trackInfo[heardToken]?.totalFrames ?? 0 }
    var decodedFormat: String { trackInfo[heardToken]?.format ?? "" }

    /// Source frame currently being heard.
    var currentFrame: Int64 {
        guard let ring else { return 0 }
        return min(max(positions.sourceFrame(atOutput: ring.totalRead), 0), totalFrames > 0 ? totalFrames : .max)
    }

    var currentMs: Int64 { currentFrame * 1000 / Int64(max(sampleRate, 1)) }

    /// True once everything up to the end of the queue has been heard.
    var reachedEnd: Bool {
        let e = endIndex.value
        guard e >= 0, let ring else { return false }
        return ring.totalRead >= e
    }

    /// Events whose audio has now been heard (track hand-overs, loop passes, mixes), oldest first.
    func heardEvents() -> [PlaybackChain.Event] {
        guard let ring else { return [] }
        let heard = ring.totalRead
        stateLock.lock(); defer { stateLock.unlock() }
        var out: [PlaybackChain.Event] = []
        pendingEvents.removeAll { e in
            let f: Int64
            switch e {
            case .advanced(_, _, let o), .loopPass(_, let o), .mixStarted(_, let o), .mixEnded(let o), .ended(let o): f = o
            }
            guard f <= heard else { return false }
            if case .advanced(_, let to, _) = e { heardToken = to }
            out.append(e)
            return true
        }
        return out
    }

    /// Restarts the engine after a configuration change (route change). False when audio should be
    /// playing but could not be started.
    @discardableResult
    func recoverAfterConfigurationChange() -> Bool {
        guard let f = nodeFormat, let ring else { return true }
        engine.stop()
        rebuildNode(rate: f.rate, channels: f.channels, ring: ring)
        return restartIfPlaying()
    }

    /// iOS restarted its audio services: every audio object made before is invalid, so a new engine is
    /// built. The song, its position and what was already decoded are kept.
    @discardableResult
    func rebuildAfterMediaServicesReset() -> Bool {
        guard !manualRendering else { return true }
        sourceNode = nil
        engine = AVAudioEngine()
        guard let f = nodeFormat, let ring else { return true }
        rebuildNode(rate: f.rate, channels: f.channels, ring: ring)
        return restartIfPlaying()
    }

    private func restartIfPlaying() -> Bool {
        guard isPlaying else { return true }
        do { try startEngine(); return true } catch { return false }
    }

    // MARK: engine graph

    private func startEngine() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func rebuildNode(rate: Int, channels: Int, ring: FrameRingBuffer) {
        if let old = sourceNode { engine.disconnectNodeOutput(old); engine.detach(old) }
        let outChannels = min(channels, 2)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(outChannels))!
        let scratchFrames = 8192
        let buffer = RenderBuffer(capacity: scratchFrames * channels)
        let underruns = self.underruns
        let playing = self.playingFlag
        let end = self.endIndex
        let spectrum = self.spectrum
        // The render block captures only the ring, a scratch buffer, the visualizer ring and atomics.
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            let scratch = buffer.samples
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            let frames = min(Int(frameCount), scratchFrames)
            let got = playing.value == 1 ? ring.read(into: scratch, frames: frames) : 0
            if got < frames && playing.value == 1 && end.value < 0 { underruns.add(1) }
            if got > 0 { spectrum?.feed(scratch, frames: got, channels: channels) }
            for (c, buf) in buffers.enumerated() {
                guard let out = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let srcC = min(c, channels - 1)
                for i in 0..<got { out[i] = scratch[i * channels + srcC] }
                for i in got..<Int(frameCount) { out[i] = 0 }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        sourceNode = node
        nodeFormat = (rate, channels)
    }

    /// The render block's scratch memory: released with the block (a new one is made for each format).
    private final class RenderBuffer {
        let samples: UnsafeMutablePointer<Float>
        init(capacity: Int) { samples = .allocate(capacity: capacity); samples.initialize(repeating: 0, count: capacity) }
        deinit { samples.deallocate() }
    }

    // MARK: producer thread

    /// How long the producer may sleep once the ring is full. The ring holds 0.37 s, so refilling it about
    /// ten times a second leaves more than 0.25 s in reserve; every command wakes the thread at once.
    /// Paused, nothing is consumed and it only sleeps. (It used to wake 200 times a second, always.)
    private var idleTime: DispatchTimeInterval {
        if manualRendering { return .milliseconds(5) }
        return playingFlag.value == 1 ? .milliseconds(90) : .seconds(5)
    }

    private func produceLoop() {
        var block = [Float](repeating: 0, count: blockFrames * 8)
        while running.value == 1 {
            var wrote = false
            stateLock.lock()
            if let c = chain, let ring, endIndex.value < 0, ring.availableToWrite >= blockFrames {
                if block.count < blockFrames * c.channels { block = [Float](repeating: 0, count: blockFrames * c.channels) }
                var failed = false
                var n = 0
                do { n = try block.withUnsafeMutableBufferPointer { try c.render(into: $0.baseAddress!, frames: blockFrames) } }
                catch { failed = true; decodeFailures.add(1) }
                if n > 0 {
                    block.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, frames: n) }
                    wrote = true
                }
                for a in c.drainAnchors() { positions.addAnchor(outputFrame: a.outputFrame, sourceFrame: a.sourceFrame) }
                for e in c.drainEvents() {
                    if case .ended(let at) = e { endIndex.value = at }
                    pendingEvents.append(e)
                }
                // an unreadable part ends the song here (the next one follows) instead of being retried forever
                if n == 0 && endIndex.value < 0 && (c.hasEnded || failed) { endIndex.value = c.outputPosition }
            }
            stateLock.unlock()
            if !wrote { _ = wake.wait(timeout: .now() + idleTime) }
        }
    }

    // MARK: offline rendering (tests)

    /// Renders `frames` frames through the real engine graph in manual rendering mode.
    func renderOffline(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        precondition(manualRendering)
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames)!
        // wait until the producer has audio ready, as real time would allow
        let deadline = Date().addingTimeInterval(5)
        wake.signal()
        while let ring, ring.availableToRead < Int(frames) / 2, endIndex.value < 0, Date() < deadline { usleep(500) }
        let status = try engine.renderOffline(frames, to: buffer)
        guard status == .success else { throw PcmError.unreadable("offline render status \(status.rawValue)") }
        return buffer
    }
}
