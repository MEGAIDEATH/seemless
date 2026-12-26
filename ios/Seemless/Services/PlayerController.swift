import Foundation
import UIKit
import Combine
import SeemlessCore

/// Playback state and commands for the UI, the lock screen and headphone controls. Main thread only.
///
/// The queue, shuffle and repeat follow the Android player: the next song is opened ahead of time
/// and starts at the exact last sample of the current one (gapless), or with an AutoMix transition,
/// both rendered sample-accurately by the engine. A song whose seamless loop is on never ends, so it
/// never hands over; repeat-one never applies to a song marked unloopable.
final class PlayerController: ObservableObject {
    @Published private(set) var current: Track?
    @Published private(set) var queue: [UUID] = []
    @Published private(set) var index = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int64 = 0
    @Published private(set) var durationMs: Int64 = 0
    /// The loop that plays for the current song (nil: no loop available).
    @Published private(set) var resolved: ResolvedLoop? {
        didSet {
            // which loop plays, for loop statistics (saved loop id and whether it is manual or detected)
            switch resolved?.source {
            case .saved(let id)?:
                let origin = library.loops.first { $0.id == id }?.origin
                listening.currentLoop = .init(id: id, source: origin == .manual ? "manual" : "detected")
            case .detected?: listening.currentLoop = .init(id: nil, source: "detected")
            case nil: listening.currentLoop = nil
            }
        }
    }
    /// A region being auditioned in the candidates list or the editor (overrides `resolved`).
    @Published private(set) var preview: (label: String, region: LoopRegion)? = nil
    @Published private(set) var decodedFormat = ""
    @Published private(set) var shuffleOn = false
    @Published private(set) var repeatMode: RepeatMode = .off
    /// The AutoMix transition offered into the next song (nil: gapless or none).
    @Published private(set) var upcomingMix: (trackId: UUID, plan: MixPlan)?
    @Published private(set) var mixing = false
    @Published var errorMessage: String?

    let engine: PlaybackEngine
    let listening: ListeningService
    let sound: SoundAnalysisService
    private let library: LibraryModel
    private let analysis: AnalysisService
    private var session: AudioSessionController!
    private var timer: Timer?
    private var wasPlayingBeforeInterruption = false
    private var lastNowPlaying = Date.distantPast
    private var favoritesSink: AnyCancellable?
    private var nextToken = 1
    private var tokenTrack: [Int: UUID] = [:]
    private var currentToken = 0
    private var offeredNext: (token: Int, index: Int)?
    /// Queue order before shuffling, restored when shuffle is turned off.
    private var unshuffled: [UUID]?
    private var shuffler = ShuffleEngine(random: SystemShuffleRandom())

    init(library: LibraryModel, analysis: AnalysisService, engine: PlaybackEngine = PlaybackEngine(), listening: ListeningService? = nil) {
        self.library = library
        self.analysis = analysis
        self.engine = engine
        self.listening = listening ?? ListeningService(library: library)
        self.sound = SoundAnalysisService(library: library)
        repeatMode = library.settings.repeatMode
        session = AudioSessionController(engine: engine.engine, handlers: .init(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlayPause() },
            next: { [weak self] in self?.next() },
            previous: { [weak self] in self?.previous() },
            seekMs: { [weak self] in self?.seek(toMs: $0) },
            toggleFavorite: { [weak self] in
                guard let self, let id = self.current?.id else { return nil }
                self.library.toggleFavorite(id)
                return self.library.track(id)?.favorite
            },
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
        applySoundSettings()
        favoritesSink = library.favoritesChanged.receive(on: DispatchQueue.main).sink { [weak self] in self?.refreshNowPlayingInfo() }
        restoreQueue()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// The last queue comes back (paused) at launch, as on Android.
    private func restoreQueue() {
        guard let p = library.store.snapshot.playback, p.queue.indices.contains(p.index) else { return }
        let q = p.queue.filter { library.track($0) != nil }
        guard let cur = library.track(p.queue[p.index]), let i = q.firstIndex(of: cur.id) else { return }
        queue = q; index = i; unshuffled = p.unshuffled; shuffleOn = p.unshuffled != nil
        load(cur, autoplay: false, previousEnd: .stopped)
        if p.positionMs > 0 { seek(toMs: p.positionMs) }
    }

    /// Stores the queue and position (called on pause, track changes and when the app leaves the foreground).
    func saveQueue() {
        library.store.setPlayback(index >= 0 ? PlaybackSnapshot(queue: queue, index: index, positionMs: positionMs, unshuffled: unshuffled) : nil)
        library.scheduleSave()
    }

    /// Loop playback is on and a loop exists for this song.
    var isLooping: Bool { preview != nil || (library.settings.loopFeaturesEnabled && library.settings.loopPlayback && resolved != nil && current?.unloopable != true) }

    var upcoming: [Track] { index + 1 < queue.count ? queue[(index + 1)...].compactMap { library.track($0) } : [] }

    // MARK: queue

    func play(_ tracks: [Track], startAt i: Int, shuffle: Bool? = nil) {
        guard tracks.indices.contains(i) else { return }
        let ids = tracks.map(\.id)
        if shuffle ?? shuffleOn {
            shuffleOn = true
            unshuffled = ids
            let items = tracks.map(shuffleItem)
            queue = shuffler.shuffle(items, library.settings.shuffleSettings, first: ids[i], now: nowMs).map(\.id)
            index = 0
        } else {
            if shuffle == false { shuffleOn = false }
            unshuffled = nil
            queue = ids
            index = i
        }
        load(library.track(queue[index])!, autoplay: true, previousEnd: .userSelected)
    }

    func playLoop(_ loop: SavedLoop) {
        guard let t = library.track(loop.trackId) else { errorMessage = "The song for this loop is no longer in the library."; return }
        library.selectLoop(loop.id, for: t.id)
        if current?.id == t.id { applyLoop(); if !isPlaying { resume() } }
        else { play([library.track(t.id)!], startAt: 0) }
    }

    func playNext(_ ids: [UUID]) {
        guard current != nil else { if let t = ids.first.flatMap(library.track) { play([t], startAt: 0) }; return }
        queue.insert(contentsOf: ids, at: index + 1)
        unshuffled?.append(contentsOf: ids)
        prepareNext()
    }

    func addToQueue(_ ids: [UUID]) {
        guard current != nil else { let ts = ids.compactMap(library.track); if !ts.isEmpty { play(ts, startAt: 0) }; return }
        queue.append(contentsOf: ids)
        unshuffled?.append(contentsOf: ids)
        prepareNext()
    }

    /// Removes upcoming entries (offsets relative to the first upcoming song).
    func removeUpcoming(at offsets: IndexSet) {
        for o in offsets.sorted(by: >) where index + 1 + o < queue.count { queue.remove(at: index + 1 + o) }
        prepareNext()
    }

    func moveUpcoming(from: IndexSet, to: Int) {
        var up = Array(queue[(index + 1)...])
        let moving = from.sorted().map { up[$0] }
        for i in from.sorted(by: >) { up.remove(at: i) }
        up.insert(contentsOf: moving, at: min(max(to - from.filter { $0 < to }.count, 0), up.count))
        queue = Array(queue[...index]) + up
        prepareNext()
    }

    func jumpToUpcoming(_ offset: Int) {
        let i = index + 1 + offset
        guard queue.indices.contains(i), let t = library.track(queue[i]) else { return }
        index = i
        load(t, autoplay: true, previousEnd: .userSelected)
    }

    func toggleShuffle() {
        shuffleOn.toggle()
        library.settings.shuffle = shuffleOn
        guard index >= 0, let cur = current else { return }
        if shuffleOn {
            unshuffled = queue
            let rest = queue[(index + 1)...].compactMap(library.track).map(shuffleItem)
            queue = Array(queue[...index]) + shuffler.shuffle(rest, library.settings.shuffleSettings, now: nowMs).map(\.id)
        } else if let orig = unshuffled {
            queue = orig
            index = orig.firstIndex(of: cur.id) ?? 0
            unshuffled = nil
        }
        prepareNext()
    }

    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off
        library.settings.repeatMode = repeatMode
        prepareNext()
    }

    func next() {
        guard let i = followingIndex(userInitiated: true), let t = library.track(queue[i]) else { return }
        index = i
        load(t, autoplay: true, previousEnd: .userNext)
    }

    func previous() {
        if positionMs > 3000 || index <= 0 { seek(toMs: 0); return }
        guard let t = library.track(queue[index - 1]) else { return }
        index -= 1
        load(t, autoplay: true, previousEnd: .userPrevious)
    }

    /// Index of the song after the current one (repeat-all wraps; repeat-one stays, except for unloopable songs).
    private func followingIndex(userInitiated: Bool) -> Int? {
        guard index >= 0, !queue.isEmpty else { return nil }
        let status = LoopStatus(unloopable: current?.unloopable ?? false, loopApplied: resolved != nil)
        if userInitiated { return index + 1 < queue.count ? index + 1 : (repeatMode == .off ? nil : 0) }
        return RepeatPolicy.nextIndex(after: index, count: queue.count, repeat: repeatMode, status: status)
    }

    private var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private func shuffleItem(_ t: Track) -> ShuffleItem {
        ShuffleItem(id: t.id, artist: t.artist, album: t.album, skipCount: t.skipCount, playCount: t.playCount,
                    lastPlayedAt: t.lastPlayedAt.map { Int64($0.timeIntervalSince1970 * 1000) })
    }

    // MARK: loading

    private func resolve(_ track: Track, rate: Int) -> ResolvedLoop? {
        if track.unloopable || !library.settings.loopFeaturesEnabled { return nil }
        return LoopResolver.resolve(track: track, loops: library.loops(for: track.id), analysis: library.analysis(for: track.id),
                                    settings: library.settings, decodeRate: rate)
    }

    private func load(_ track: Track, autoplay: Bool, previousEnd: EndReason) {
        guard library.isAvailable(track) else {
            errorMessage = "“\(track.title)” is missing from Seemless's storage and cannot play."
            return
        }
        preview = nil
        let url = library.fileURL(track)
        let r = resolve(track, rate: track.sampleRate)
        let loopOn = library.settings.loopPlayback && r != nil
        let start: Int64 = (loopOn && !library.settings.playIntroOnce) ? r!.region.startFrame : 0
        let token = nextToken; nextToken += 1
        tokenTrack[token] = track.id
        do {
            try engine.load(Decoders.factory(url), startFrame: start, region: r?.region, loopEnabled: loopOn, token: token, gain: sound.gain(for: track))
        } catch {
            errorMessage = "“\(track.title)” could not be played: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            return
        }
        currentToken = token
        offeredNext = nil
        upcomingMix = nil
        becameCurrent(track, startFrame: start)
        listening.trackStarted(track, playing: autoplay, previousEnd: previousEnd)
        if autoplay { resume() }
        prepareNext()
    }

    /// UI state for a song that is now being heard (loaded directly or handed over by the engine).
    private func becameCurrent(_ track: Track, startFrame: Int64) {
        current = track
        resolved = resolve(track, rate: engine.sampleRate)
        if engine.sampleRate != track.sampleRate || current?.unloopable == true {
            engine.setLoop(resolved?.region, enabled: library.settings.loopPlayback && resolved != nil)
        }
        durationMs = engine.totalFrames > 0 ? engine.totalFrames * 1000 / Int64(engine.sampleRate) : track.durationMs
        decodedFormat = engine.decodedFormat
        positionMs = startFrame * 1000 / Int64(max(engine.sampleRate, 1))
        library.markPlayed(track.id)
        if library.settings.loopFeaturesEnabled && library.settings.analyzeOnPlay && resolved == nil && !track.unloopable { analysis.analyze(track) }
        if library.settings.normalizationEnabled && track.loudness == nil {
            let token = currentToken
            sound.loudness(for: track) { [weak self] _ in
                guard let self, let t = self.library.track(track.id) else { return }
                self.engine.setGain(token: token, self.sound.gain(for: t))
            }
        }
        updateNowPlaying(force: true)
    }

    /// Opens the following song in the engine: gapless, or with an AutoMix transition when enabled.
    private func prepareNext() {
        upcomingMix = nil
        guard library.settings.gapless, preview == nil, let cur = current, let ni = followingIndex(userInitiated: false),
              let nt = library.track(queue[ni]), library.isAvailable(nt) else {
            engine.clearNext(); offeredNext = nil; return
        }
        let token = nextToken; nextToken += 1
        tokenTrack[token] = nt.id
        let r = resolve(nt, rate: nt.sampleRate)
        let loopOn = library.settings.loopPlayback && r != nil
        let start: Int64 = (loopOn && !library.settings.playIntroOnce) ? r!.region.startFrame : 0
        let ok = engine.setNext(token: token, factory: Decoders.factory(library.fileURL(nt)), gain: sound.gain(for: nt), plan: nil, beatSec: 0.5,
                                region: r?.region, loopEnabled: loopOn, startFrame: start)
        offeredNext = ok ? (token, ni) : nil
        guard ok, library.settings.autoMix.enabled, ni != index else { return }
        // AutoMix: analyse both songs (once per file), then offer the transition
        let curToken = currentToken
        sound.mixAnalysis(for: cur) { [weak self] ma in
            self?.sound.mixAnalysis(for: nt) { mb in
                guard let self, let ma, let mb, self.currentToken == curToken, self.offeredNext?.token == token else { return }
                let sameAlbum = cur.album != nil && cur.album == nt.album && (nt.trackNumber ?? 0) == (cur.trackNumber ?? -1) + 1
                let plan = MixPlanner.plan(ma, mb, sameAlbumInOrder: sameAlbum, prefs: self.library.settings.autoMix)
                guard plan.style != MixStyle.none else { return }
                let t2 = self.nextToken; self.nextToken += 1
                self.tokenTrack[t2] = nt.id
                let r2 = self.resolve(nt, rate: nt.sampleRate)
                if self.engine.setNext(token: t2, factory: Decoders.factory(self.library.fileURL(nt)), gain: self.sound.gain(for: nt), plan: plan,
                                       beatSec: mb.beatSec, region: r2?.region, loopEnabled: self.library.settings.loopPlayback && r2 != nil) {
                    self.offeredNext = (t2, ni)
                    self.upcomingMix = (nt.id, plan)
                }
            }
        }
    }

    /// Plays the next song in without the planned mix (gaplessly), for this transition only.
    func skipUpcomingMix() { engine.dropNextMix(); upcomingMix = nil }

    /// Jumps to 5 s before the planned mix so it can be heard.
    func previewUpcomingMix() {
        guard let m = upcomingMix else { return }
        seek(toMs: Int64(max(m.plan.outStartSec - 5, 0) * 1000))
    }

    // MARK: transport

    func togglePlayPause() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        session.activate()
        do { try engine.play(); isPlaying = true; listening.playingChanged(true) } catch { errorMessage = "Audio could not start: \(error.localizedDescription)" }
        updateNowPlaying(force: true)
    }

    func pause() {
        engine.pause()
        isPlaying = false
        listening.playingChanged(false)
        updateNowPlaying(force: true)
        saveQueue()
    }

    func seek(toMs ms: Int64) {
        guard current != nil else { return }
        let frame = Int64(Double(ms) * Double(engine.sampleRate) / 1000)
        engine.seek(toFrame: frame)
        positionMs = ms
        updateNowPlaying(force: true)
    }

    func stop() {
        listening.stopped(.stopped)
        engine.unload()
        isPlaying = false
        current = nil
        resolved = nil
        preview = nil
        session.clearNowPlaying()
    }

    // MARK: sound settings

    /// Applies equalizer and normalisation settings to the running engine.
    func applySoundSettings() {
        let s = library.settings
        engine.setEqualizer(s.eqEnabled ? s.eqProfile : nil)
        if let t = current.flatMap({ library.track($0.id) }) { engine.setGain(token: currentToken, sound.gain(for: t)) }
        prepareNext()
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
        resolved = resolve(t, rate: engine.sampleRate)
        if let p = preview { engine.setLoop(p.region, enabled: true) }
        else { engine.setLoop(resolved?.region, enabled: library.settings.loopPlayback && resolved != nil) }
        prepareNext()
        updateNowPlaying(force: true)
    }

    /// Auditions a loop region: playback jumps to 4 s before its end and repeats it.
    func startPreview(_ region: LoopRegion, label: String, for track: Track) {
        if current?.id != track.id {
            queue = [track.id]; index = 0
            load(track, autoplay: false, previousEnd: .userSelected)
        }
        preview = (label, region)
        engine.clearNext()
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
        for e in engine.heardEvents() {
            switch e {
            case .advanced(_, let to, _):
                guard let id = tokenTrack[to], let t = library.track(id) else { continue }
                currentToken = to
                if let o = offeredNext, o.token == to { index = o.index } else if let i = queue.firstIndex(of: id) { index = i }
                offeredNext = nil
                upcomingMix = nil
                listening.trackStarted(t, playing: isPlaying, previousEnd: .completed)
                becameCurrent(t, startFrame: engine.currentFrame)
                prepareNext()
            case .loopPass:
                listening.loopPass()
            case .mixStarted:
                mixing = true
            case .mixEnded:
                mixing = false
            case .ended:
                break
            }
        }
        positionMs = engine.currentMs
        if engine.reachedEnd {
            if let i = followingIndex(userInitiated: false), let t = library.track(queue[i]) {
                index = i
                load(t, autoplay: true, previousEnd: .completed)
            } else {
                listening.stopped(.completed)
                pause(); seek(toMs: 0)
            }
        }
        updateNowPlaying(force: false)
    }

    private func updateNowPlaying(force: Bool) {
        guard let t = current else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastNowPlaying) < 1 { return }
        lastNowPlaying = now
        let fresh = library.track(t.id) ?? t
        session.updateNowPlaying(title: fresh.title, artist: fresh.artist, album: fresh.album, artwork: library.artwork(for: fresh),
                                 durationMs: durationMs, positionMs: positionMs, playing: isPlaying, looping: isLooping, favorite: fresh.favorite)
    }

    /// After song information or a favourite changed: picks up the library's copy of the current song
    /// and updates the lock screen at once.
    func refreshNowPlayingInfo() {
        if let c = current, let fresh = library.track(c.id), fresh != c { current = fresh }
        updateNowPlaying(force: true)
    }
}
