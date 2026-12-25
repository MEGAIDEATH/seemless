import Foundation
import UIKit
import SeemlessCore

/// Playback state and commands for the UI, the lock screen and headphone controls. Main thread only.
final class PlayerController: ObservableObject {
    @Published private(set) var current: Track?
    @Published private(set) var queue: [UUID] = []
    @Published private(set) var index = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int64 = 0
    @Published private(set) var durationMs: Int64 = 0
    /// The loop that plays for the current song (nil: no loop available).
    @Published private(set) var resolved: ResolvedLoop?
    /// A region being auditioned in the candidates list or the editor (overrides `resolved`).
    @Published private(set) var preview: (label: String, region: LoopRegion)? = nil
    @Published private(set) var decodedFormat = ""
    @Published var errorMessage: String?

    let engine: PlaybackEngine
    private let library: LibraryModel
    private let analysis: AnalysisService
    private var session: AudioSessionController!
    private var timer: Timer?
    private var wasPlayingBeforeInterruption = false
    private var lastNowPlaying = Date.distantPast

    init(library: LibraryModel, analysis: AnalysisService, engine: PlaybackEngine = PlaybackEngine()) {
        self.library = library
        self.analysis = analysis
        self.engine = engine
        session = AudioSessionController(engine: engine.engine, handlers: .init(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlayPause() },
            next: { [weak self] in self?.next() },
            previous: { [weak self] in self?.previous() },
            seekMs: { [weak self] in self?.seek(toMs: $0) },
            interrupted: { [weak self] in
                guard let self else { return }
                self.wasPlayingBeforeInterruption = self.isPlaying
                self.pause()
            },
            resumeAfterInterruption: { [weak self] in
                guard let self, self.wasPlayingBeforeInterruption else { return }
                self.resume()
            },
            outputLost: { [weak self] in self?.pause() },
            engineNeedsRestart: { [weak self] in self?.engine.recoverAfterConfigurationChange() }
        ))
        analysis.onFinished = { [weak self] id in
            guard let self, id == self.current?.id, self.preview == nil else { return }
            self.applyLoop()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Loop playback is on and a loop exists for this song.
    var isLooping: Bool { preview != nil || (library.settings.loopPlayback && resolved != nil) }

    // MARK: queue

    func play(_ tracks: [Track], startAt i: Int) {
        guard tracks.indices.contains(i) else { return }
        queue = tracks.map(\.id)
        index = i
        load(tracks[i], autoplay: true)
    }

    func playLoop(_ loop: SavedLoop) {
        guard let t = library.track(loop.trackId) else { errorMessage = "The song for this loop is no longer in the library."; return }
        library.selectLoop(loop.id, for: t.id)
        if current?.id == t.id { applyLoop(); if !isPlaying { resume() } }
        else { play([library.track(t.id)!], startAt: 0) }
    }

    func next() {
        guard index + 1 < queue.count, let t = library.track(queue[index + 1]) else { return }
        index += 1
        load(t, autoplay: true)
    }

    func previous() {
        if positionMs > 3000 || index <= 0 { seek(toMs: 0); return }
        guard let t = library.track(queue[index - 1]) else { return }
        index -= 1
        load(t, autoplay: true)
    }

    private func load(_ track: Track, autoplay: Bool) {
        guard library.isAvailable(track) else {
            errorMessage = "“\(track.title)” is missing from Seemless's storage and cannot play."
            return
        }
        preview = nil
        let url = library.fileURL(track)
        let r = LoopResolver.resolve(track: track, loops: library.loops(for: track.id), analysis: library.analysis(for: track.id),
                                     settings: library.settings, decodeRate: track.sampleRate)
        let loopOn = library.settings.loopPlayback && r != nil
        let start: Int64 = (loopOn && !library.settings.playIntroOnce) ? r!.region.startFrame : 0
        do {
            try engine.load(Decoders.factory(url), startFrame: start, region: r?.region, loopEnabled: loopOn)
        } catch {
            errorMessage = "“\(track.title)” could not be played: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            return
        }
        current = track
        resolved = r.map { rr in
            // the decoder's real rate can differ from the stored one; resolve again at the decoder rate
            engine.sampleRate == track.sampleRate ? rr : (LoopResolver.resolve(track: track, loops: library.loops(for: track.id),
                analysis: library.analysis(for: track.id), settings: library.settings, decodeRate: engine.sampleRate) ?? rr)
        }
        if engine.sampleRate != track.sampleRate { engine.setLoop(resolved?.region, enabled: loopOn) }
        durationMs = engine.totalFrames > 0 ? engine.totalFrames * 1000 / Int64(engine.sampleRate) : track.durationMs
        decodedFormat = engine.decodedFormat
        positionMs = start * 1000 / Int64(max(engine.sampleRate, 1))
        library.markPlayed(track.id)
        if library.settings.analyzeOnPlay && r == nil { analysis.analyze(track) }
        if autoplay { resume() }
        updateNowPlaying(force: true)
    }

    // MARK: transport

    func togglePlayPause() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        session.activate()
        do { try engine.play(); isPlaying = true } catch { errorMessage = "Audio could not start: \(error.localizedDescription)" }
        updateNowPlaying(force: true)
    }

    func pause() {
        engine.pause()
        isPlaying = false
        updateNowPlaying(force: true)
    }

    func seek(toMs ms: Int64) {
        guard current != nil else { return }
        let frame = Int64(Double(ms) * Double(engine.sampleRate) / 1000)
        engine.seek(toFrame: frame)
        positionMs = ms
        updateNowPlaying(force: true)
    }

    func stop() {
        engine.unload()
        isPlaying = false
        current = nil
        resolved = nil
        preview = nil
        session.clearNowPlaying()
    }

    // MARK: loops

    func setLoopPlayback(_ on: Bool) {
        library.settings.loopPlayback = on
        applyLoop()
    }

    /// Resolves the current song's loop again (after a new analysis, a saved loop or a setting change).
    func applyLoop() {
        guard let t = current.flatMap({ library.track($0.id) }) else { return }
        current = t
        resolved = LoopResolver.resolve(track: t, loops: library.loops(for: t.id), analysis: library.analysis(for: t.id),
                                        settings: library.settings, decodeRate: engine.sampleRate)
        if let p = preview { engine.setLoop(p.region, enabled: true) }
        else { engine.setLoop(resolved?.region, enabled: library.settings.loopPlayback && resolved != nil) }
        updateNowPlaying(force: true)
    }

    /// Auditions a loop region: playback jumps to 4 s before its end and repeats it.
    func startPreview(_ region: LoopRegion, label: String, for track: Track) {
        if current?.id != track.id {
            queue = [track.id]; index = 0
            load(track, autoplay: false)
        }
        preview = (label, region)
        engine.setLoop(region, enabled: true)
        let lead = Int64(engine.sampleRate) * 4
        engine.seek(toFrame: max(region.startFrame, region.endFrame - lead))
        resume()
    }

    func endPreview() {
        guard preview != nil else { return }
        preview = nil
        applyLoop()
    }

    // MARK: clock

    private func tick() {
        guard current != nil else { return }
        positionMs = engine.currentMs
        if engine.reachedEnd {
            if index + 1 < queue.count { next() }
            else { pause(); seek(toMs: 0) }
        }
        updateNowPlaying(force: false)
    }

    private func updateNowPlaying(force: Bool) {
        guard let t = current else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastNowPlaying) < 1 { return }
        lastNowPlaying = now
        session.updateNowPlaying(title: t.title, artist: t.artist, album: t.album, artwork: library.artwork(for: t),
                                 durationMs: durationMs, positionMs: positionMs, playing: isPlaying, looping: isLooping)
    }
}
