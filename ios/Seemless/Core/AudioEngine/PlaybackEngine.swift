import AVFoundation
import SeemlessCore

/// Seemless's audio engine on iOS.
///
/// ```
///  producer thread                          real-time render thread
///  LoopRenderer (2 decoders, crossfade) ──▶ FrameRingBuffer ──▶ AVAudioSourceNode ──▶ mixer ──▶ output
/// ```
/// Loops are rendered by `LoopRenderer`, sample-accurately, ahead of time on a producer thread; the
/// render callback only copies from a lock-free ring, so it never decodes, locks or allocates. No timer
/// or `seek` decides when a loop repeats: the seam is part of the rendered stream. The ring holds about
/// 0.37 s; looping changes take effect on audio not yet rendered, and seeks flush the ring.
///
/// All public methods are called from the main thread.
final class PlaybackEngine {
    let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var nodeFormat: (rate: Int, channels: Int)?

    /// Guards `renderer`, `ring` and `ringBase` between the main thread and the producer thread.
    private let stateLock = NSLock()
    private var renderer: LoopRenderer?
    private(set) var ring: FrameRingBuffer?
    private var ringBase: Int64 = 0
    private let positions = PositionMap()
    /// Ring index at which the track's audio ends (-1: not reached).
    private let endIndex = AtomicInt64(-1)
    /// Render callbacks that found the ring empty while playing (diagnostics).
    let underruns = AtomicInt64(0)
    private let playingFlag = AtomicInt64(0)

    private var producer: Thread?
    private let wake = DispatchSemaphore(value: 0)
    private var running = true
    private let blockFrames = 1024
    private(set) var sampleRate = 44_100
    private(set) var channels = 2
    private(set) var totalFrames: Int64 = 0
    private(set) var decodedFormat = ""
    let manualRendering: Bool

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
        running = false
        wake.signal()
    }

    func shutdown() {
        running = false
        wake.signal()
        engine.stop()
        stateLock.lock(); renderer?.close(); renderer = nil; stateLock.unlock()
    }

    // MARK: control (main thread)

    /// Loads a track. Playback starts at `startFrame` with the given loop applied.
    func load(_ factory: @escaping PcmSourceFactory, startFrame: Int64, region: LoopRegion?, loopEnabled: Bool) throws {
        let r = try LoopRenderer(factory: factory)
        r.setLoop(region, enabled: loopEnabled)
        if startFrame > 0 { try r.seek(to: startFrame) }
        _ = r.drainJumps()
        let needsNewNode = nodeFormat.map { $0.rate != r.sampleRate || $0.channels != r.channels } ?? true
        if needsNewNode {
            let wasRunning = engine.isRunning
            engine.stop()
            stateLock.lock()
            renderer?.close()
            renderer = r
            let newRing = FrameRingBuffer(capacityFrames: max(r.sampleRate * 3 / 8, 4 * blockFrames), channels: r.channels)
            ring = newRing
            ringBase = 0
            positions.reset(outputFrame: 0, sourceFrame: max(startFrame, 0))
            stateLock.unlock()
            rebuildNode(rate: r.sampleRate, channels: r.channels, ring: newRing)
            if wasRunning || playingFlag.value == 1 { try? startEngine() }
        } else {
            stateLock.lock()
            renderer?.close()
            renderer = r
            let base = ring!.requestFlush()
            ringBase = base
            positions.reset(outputFrame: base, sourceFrame: max(startFrame, 0))
            stateLock.unlock()
        }
        endIndex.value = -1
        sampleRate = r.sampleRate
        channels = r.channels
        totalFrames = r.totalFrames
        decodedFormat = r.decodedFormat
        wake.signal()
    }

    func unload() {
        engine.pause()
        playingFlag.value = 0
        stateLock.lock()
        renderer?.close(); renderer = nil
        _ = ring?.requestFlush()
        stateLock.unlock()
    }

    func setLoop(_ region: LoopRegion?, enabled: Bool) {
        stateLock.lock()
        renderer?.setLoop(region, enabled: enabled)
        stateLock.unlock()
        endIndex.value = -1
        wake.signal()
    }

    func seek(toFrame frame: Int64) {
        stateLock.lock()
        if let r = renderer, let ring {
            try? r.seek(to: frame)
            _ = r.drainJumps()
            let base = ring.requestFlush()
            // renderer output frames restart their mapping at the flush point
            ringBase = base - r.renderedFrames
            positions.reset(outputFrame: base, sourceFrame: r.sourcePosition)
        }
        stateLock.unlock()
        endIndex.value = -1
        wake.signal()
    }

    func play() throws {
        playingFlag.value = 1
        try startEngine()
    }

    func pause() {
        playingFlag.value = 0
        if !manualRendering { engine.pause() }
    }

    var isPlaying: Bool { playingFlag.value == 1 }

    /// Source frame currently being heard.
    var currentFrame: Int64 {
        guard let ring else { return 0 }
        return min(max(positions.sourceFrame(atOutput: ring.totalRead), 0), totalFrames > 0 ? totalFrames : .max)
    }

    var currentMs: Int64 { currentFrame * 1000 / Int64(max(sampleRate, 1)) }

    /// True once everything up to the end of the track has been heard.
    var reachedEnd: Bool {
        let e = endIndex.value
        guard e >= 0, let ring else { return false }
        return ring.totalRead >= e
    }

    /// Restarts the engine after a configuration change (route change, media services reset).
    func recoverAfterConfigurationChange() {
        guard let f = nodeFormat, let ring else { return }
        engine.stop()
        rebuildNode(rate: f.rate, channels: f.channels, ring: ring)
        if isPlaying { try? startEngine() }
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
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchFrames * channels)
        let underruns = self.underruns
        let playing = self.playingFlag
        let end = self.endIndex
        // The render block captures only the ring, a scratch buffer and atomics: nothing that locks.
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            let frames = min(Int(frameCount), scratchFrames)
            let got = playing.value == 1 ? ring.read(into: scratch, frames: frames) : 0
            if got < frames && playing.value == 1 && end.value < 0 { underruns.add(1) }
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

    // MARK: producer thread

    private func produceLoop() {
        var block = [Float](repeating: 0, count: blockFrames * 8)
        while running {
            var wrote = false
            stateLock.lock()
            if let r = renderer, let ring, endIndex.value < 0, ring.availableToWrite >= blockFrames {
                if block.count < blockFrames * r.channels { block = [Float](repeating: 0, count: blockFrames * r.channels) }
                let before = r.renderedFrames
                let n = (try? block.withUnsafeMutableBufferPointer { try r.render(into: $0.baseAddress!, frames: blockFrames) }) ?? 0
                if n > 0 {
                    block.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, frames: n) }
                    for j in r.drainJumps() { positions.addAnchor(outputFrame: ringBase + j.outputFrame, sourceFrame: j.sourceFrame) }
                    wrote = true
                }
                if n < blockFrames {
                    // physical end of the track with looping inactive
                    endIndex.value = ringBase + before + Int64(n)
                }
            }
            stateLock.unlock()
            if !wrote { _ = wake.wait(timeout: .now() + .milliseconds(5)) }
        }
    }

    // MARK: offline rendering (tests)

    /// Renders `frames` frames through the real engine graph in manual rendering mode.
    func renderOffline(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        precondition(manualRendering)
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames)!
        // wait until the producer has audio ready, as real time would allow
        let deadline = Date().addingTimeInterval(5)
        while let ring, ring.availableToRead < Int(frames) / 2, endIndex.value < 0, Date() < deadline { usleep(500) }
        let status = try engine.renderOffline(frames, to: buffer)
        guard status == .success else { throw PcmError.unreadable("offline render status \(status.rawValue)") }
        return buffer
    }
}
