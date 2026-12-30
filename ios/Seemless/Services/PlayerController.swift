import Foundation
import UIKit
import Combine
import MediaPlayer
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
    /// The position for progress bars and synced lyrics (see `PlaybackClock` for why it is separate).
    let clock = PlaybackClock()
    /// The position right now.
    var positionMs: Int64 { current == nil ? 0 : engine.currentMs }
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
    private var observers: [NSObjectProtocol] = []
    private var foreground = true
    /// The current song still has to be noted as played (it is loaded but was not started yet).
    private var startPending = false
    /// The current song's artwork: the one source for the mini-player, Now Playing and the lock screen. It
    /// follows the player, not a view, so it is right whatever is on screen when the song changes.
    let artwork = ArtworkLoader()
    private var lockScreenArtwork: (image: UIImage, item: MPMediaItemArtwork)?
    private var bag: Set<AnyCancellable> = []
    private let diagnostics = Diagnostics.shared.log
    private var nextToken = 1
    private var seenDecodeFailures: Int64 = 0
    private var unreadableInARow = 0
    private var tokenTrack: [Int: UUID] = [:]
    private var currentToken = 0
    private var offeredNext: (token: Int, index: Int)?
    /// What the engine was last asked to play next; asking for the same again changes nothing.
    private struct NextRequest: Equatable {
        let trackId: UUID, index: Int, region: LoopRegion?, loopOn: Bool, start: Int64, mix: MixPreferences?
    }
    private var requestedNext: NextRequest?
    private var openingNext = CancellationFlag()
    /// Opens following songs one after the other, never on the main thread.
    private let opener = DispatchQueue(label: "Seemless next song", qos: .userInitiated)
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
        session = AudioSessionController(handlers: .init(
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
                // iOS can report the same interruption twice
                let playing = self.wasPlayingBeforeInterruption || self.isPlaying
                self.diagnostics.record(.audio, "interrupted by the system", detail: "playing \(playing)")
                self.pause()
                self.wasPlayingBeforeInterruption = playing
            },
            resumeAfterInterruption: { [weak self] in
                guard let self, self.wasPlayingBeforeInterruption else { return }
                self.diagnostics.record(.audio, "interruption ended")
                self.resume()
            },
            outputLost: { [weak self] in self?.diagnostics.record(.audio, "output disconnected"); self?.pause() },
            engineNeedsRestart: { [weak self] changed in
                guard let self, changed === self.engine.engine else { return }
                self.diagnostics.record(.audio, "engine configuration changed")
                self.recover { $0.recoverAfterConfigurationChange() }
            },
            mediaServicesReset: { [weak self] in
                self?.diagnostics.record(.audio, "media services reset")
                self?.recover { $0.rebuildAfterMediaServicesReset() }
            }
        ))
        // who shows the loop search (see loopSearch) hears when it starts, ends or fails, not each progress report
        analysis.$status
            .map { $0.mapValues { if case .running = $0 { return AnalysisService.Status.running(0) } else { return $0 } } }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)
        analysis.onFinished = { [weak self] id in
            guard let self, id == self.current?.id, self.preview == nil else { return }
            self.applyLoop()
        }
        applySoundSettings()
        favoritesSink = library.favoritesChanged.receive(on: DispatchQueue.main).sink { [weak self] in self?.refreshNowPlayingInfo() }
        artwork.onLoaded = { [weak self] in self?.updateNowPlaying(force: true) }
        // edited, added or removed artwork of the song that is playing
        library.$artworkRevision.dropFirst().map { _ in () }.merge(with: library.contentChanged).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshArtwork() }.store(in: &bag)
        restoreQueue()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.setForeground(false) })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in self?.setForeground(true) })
    }

    deinit { timer?.invalidate(); observers.forEach { NotificationCenter.default.removeObserver($0) } }

    private func setForeground(_ on: Bool) {
        foreground = on
        if isPlaying { startClock() }
        guard on else { return }
        // iOS can stop the engine while the app is suspended without telling it
        if isPlaying && !engine.isRunning { recover { $0.recoverAfterConfigurationChange() } }
        clock.show(positionMs)
        refreshArtwork(retry: true)
        updateNowPlaying(force: true)
    }

    /// Runs only while music plays, slower while nobody can see it. The engine changes songs by itself;
    /// the timer only lets the app notice.
    private func startClock() {
        timer?.invalidate()
        let saving = library.settings.batterySaver
        let t = Timer(timeInterval: foreground ? (saving ? 0.25 : 0.1) : (saving ? 1 : 0.25), repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = saving ? 0.1 : foreground ? 0.02 : 0.05
        RunLoop.main.add(t, forMode: .common)   // also while a list is being scrolled
        timer = t
    }

    private func stopClock() { timer?.invalidate(); timer = nil }

    /// Restarts audio after iOS changed or reset it. If that fails twice, the app shows that it is paused.
    private func recover(_ restart: @escaping (PlaybackEngine) -> Bool) {
        if isPlaying { session.activate() }
        guard !restart(engine) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.isPlaying else { return }
            self.session.activate()
            if !self.engine.recoverAfterConfigurationChange() {
                self.diagnostics.record(.audio, "engine could not be restarted")
                self.pause()
                self.errorMessage = "Audio stopped because the output changed. Press Play to continue."
            }
        }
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

    func play(_ all: [Track], startAt chosen: Int, shuffle: Bool? = nil) {
        guard all.indices.contains(chosen) else { return }
        // songs whose music is only on the other iPhone are not queued; Play starts at the first song that is here
        var start = all[chosen]
        if start.isPlaceholder, chosen == 0 || shuffle == true, let here = (all[chosen...] + all[..<chosen]).first(where: { !$0.isPlaceholder }) { start = here }
        let tracks = all.filter { !$0.isPlaceholder || $0.id == start.id }
        let i = start.id == all[chosen].id ? all[..<chosen].reduce(0) { $0 + ($1.isPlaceholder && $1.id != start.id ? 0 : 1) } : tracks.firstIndex { $0.id == start.id } ?? 0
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
        guard let t = library.track(queue[index]) else { return }
        load(t, autoplay: true, previousEnd: .userSelected)
    }

    func playLoop(_ loop: SavedLoop) {
        guard let t = library.track(loop.trackId) else { errorMessage = "The song for this loop is no longer in the library."; return }
        library.selectLoop(loop.id, for: t.id)
        if current?.id == t.id { applyLoop(); if !isPlaying { resume() } }
        else { play([library.track(t.id) ?? t], startAt: 0) }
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

    /// False when the song could not be opened (the previous one then stays loaded).
    @discardableResult
    private func load(_ track: Track, autoplay: Bool, previousEnd: EndReason) -> Bool {
        guard library.isAvailable(track) else {
            diagnostics.record(.audio, "file missing", track: track.id)
            errorMessage = track.isPlaceholder ? "The music of “\(track.title)” is not on this iPhone. Share it with its music from your other iPhone, or import its file."
                                               : "“\(track.title)” is missing from Seemless's storage and cannot play."
            return false
        }
        preview = nil
        let url = library.fileURL(track)
        let r = resolve(track, rate: track.sampleRate)
        let loopOn = library.settings.loopPlayback && r != nil
        let start: Int64 = (loopOn && !library.settings.playIntroOnce) ? r!.region.startFrame : 0
        let token = nextToken; nextToken += 1
        do {
            try engine.load(Decoders.factory(url), startFrame: start, region: r?.region, loopEnabled: loopOn, token: token, gain: sound.gain(for: track))
        } catch {
            diagnostics.record(.audio, "song could not be opened", track: track.id, error: error)
            errorMessage = "“\(track.title)” could not be played: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            return false
        }
        currentToken = token
        tokenTrack = [token: track.id]
        diagnostics.record(.transition, "song loaded", track: track.id, detail: "\(previousEnd) \(engine.decodedFormat) \(engine.sampleRate) Hz loop \(loopOn)")
        withdrawNext()
        mixing = false
        becameCurrent(track)
        listening.trackStarted(track, playing: autoplay, previousEnd: previousEnd)
        if autoplay { resume() }
        prepareNext()
        return true
    }

    /// UI state for a song that is now being heard (loaded directly or handed over by the engine).
    private func becameCurrent(_ track: Track) {
        current = track
        refreshArtwork()
        resolved = resolve(track, rate: engine.sampleRate)
        if engine.sampleRate != track.sampleRate || current?.unloopable == true {
            engine.setLoop(resolved?.region, enabled: library.settings.loopPlayback && resolved != nil)
        }
        durationMs = engine.totalFrames > 0 ? engine.totalFrames * 1000 / Int64(engine.sampleRate) : track.durationMs
        decodedFormat = engine.decodedFormat
        clock.show(positionMs)
        startPending = true
        // work for the previous song stops here
        analysis.songChanged(to: track.id)
        sound.keepOnly([track.id])
        if isPlaying { noteStarted() }
        updateNowPlaying(force: true)
        Diagnostics.shared.touch()
    }

    /// The song is really being heard (not merely restored at launch): it was played recently, and what is
    /// still unknown about it may be found out, once it has played for a moment.
    private func noteStarted() {
        guard startPending, let id = current?.id else { return }
        startPending = false
        library.markStarted(id)
        guard let track = library.track(id) else { return }
        let s = library.settings
        if s.loopFeaturesEnabled && s.analyzeOnPlay && !s.batterySaver && resolved == nil && !track.unloopable { analysis.analyzeAutomatically(track) }
        if s.normalizationEnabled && !s.batterySaver && track.loudness == nil {
            let token = currentToken
            sound.loudness(for: track) { [weak self] _ in
                guard let self, let t = self.library.track(id) else { return }
                self.engine.setGain(token: token, self.sound.gain(for: t))
            }
        }
        if offeredNext != nil, let r = requestedNext, r.mix != nil, let next = library.track(r.trackId) { planMix(from: track, to: next, r) }
    }

    private func withdrawNext() {
        openingNext.cancel()
        requestedNext = nil
        offeredNext = nil
    }

    /// Opens the following song in the engine: gapless, or with an AutoMix transition when enabled.
    private func prepareNext() {
        guard library.settings.gapless, preview == nil, let cur = current, let ni = followingIndex(userInitiated: false),
              let nt = library.track(queue[ni]), library.isAvailable(nt) else {
            engine.clearNext(); withdrawNext(); return
        }
        let r = resolve(nt, rate: nt.sampleRate)
        let loopOn = library.settings.loopPlayback && r != nil
        let start: Int64 = (loopOn && !library.settings.playIntroOnce) ? r!.region.startFrame : 0
        var prefs = library.settings.autoMix
        if library.settings.batterySaver { prefs.enabled = false }
        let request = NextRequest(trackId: nt.id, index: ni, region: r?.region, loopOn: loopOn, start: start, mix: prefs.enabled && !isLooping ? prefs : nil)
        if request == requestedNext {
            if let o = offeredNext { engine.setGain(token: o.token, sound.gain(for: nt)) }
            return
        }
        withdrawNext()
        engine.clearNext()
        requestedNext = request
        offerNext(nt, request, plan: nil, beatSec: 0.5) { [weak self] in
            if let self, request.mix != nil, !self.startPending { self.planMix(from: cur, to: nt, request) }
        }
    }

    /// Opens a song on a background queue and hands it to the engine, unless another one is wanted by then.
    private func offerNext(_ t: Track, _ request: NextRequest, plan: MixPlan?, beatSec: Double, live: RenderedMix? = nil, done: @escaping () -> Void) {
        let flag = CancellationFlag()
        openingNext = flag
        let token = nextToken; nextToken += 1
        let factory = Decoders.factory(library.fileURL(t))
        opener.async { [weak self] in
            if flag.isCancelled { return }
            let opened = try? PlaybackEngine.prepare(factory, region: request.region, loopEnabled: request.loopOn, startFrame: request.start)
            DispatchQueue.main.async {
                guard let self, let opened, !flag.isCancelled, self.requestedNext == request else { return }
                // the plan arrived too late: the engine has already gone on to the next song
                if (plan != nil || live != nil) && !self.engine.hasNext { return }
                self.tokenTrack[token] = t.id
                guard self.engine.setNext(token: token, prepared: opened, gain: self.sound.gain(for: self.library.track(t.id) ?? t), plan: plan, beatSec: beatSec, live: live) else { return }
                self.offeredNext = (token, request.index)
                done()
            }
        }
    }

    /// AutoMix: analyses both songs (once per file, after the current one has settled), renders their transition ahead
    /// of time and offers it. A song that repeats is mixed into itself. Until it is ready the next song follows gaplessly.
    private func planMix(from cur: Track, to nt: Track, _ request: NextRequest) {
        guard let prefs = request.mix else { return }
        sound.keepOnly([cur.id, nt.id])
        sound.mixAnalysis(for: cur) { [weak self] ma in
            guard let self, self.requestedNext == request else { return }
            self.sound.mixAnalysis(for: nt, isNext: true) { [weak self] mb in
                guard let self, let ma, let mb, self.requestedNext == request, self.current?.id == cur.id else { return }
                let sameAlbum = cur.album != nil && cur.album == nt.album && (nt.trackNumber ?? 0) == (cur.trackNumber ?? -1) + 1
                if prefs.style == .beatMatched {
                    self.sound.liveMix(from: cur, ma, to: nt, mb, sameAlbumInOrder: sameAlbum) { [weak self] mix in
                        guard let self, let mix, self.requestedNext == request, self.current?.id == cur.id else { return }
                        self.offerNext(nt, request, plan: nil, beatSec: mb.beatSec, live: mix) {}
                    }
                    return
                }
                let plan = TransitionPlanner.plan(ma, mb, sameAlbumInOrder: sameAlbum, prefs: prefs)
                guard plan.style != MixStyle.none else { return }
                self.offerNext(nt, request, plan: plan, beatSec: mb.beatSec) {}
            }
        }
    }

    // MARK: transport

    func togglePlayPause() { isPlaying ? pause() : resume() }

    func resume() {
        wasPlayingBeforeInterruption = false
        guard current != nil else { return }
        session.activate()
        do { try engine.play(); isPlaying = true; noteStarted(); startClock(); listening.playingChanged(true); diagnostics.record(.player, "playing", track: current?.id) } catch { diagnostics.record(.audio, "engine could not start", track: current?.id, error: error); errorMessage = "Audio could not start: \(error.localizedDescription)" }
        updateNowPlaying(force: true)
    }

    func pause() {
        wasPlayingBeforeInterruption = false
        engine.pause()
        isPlaying = false
        stopClock()
        clock.show(positionMs)
        listening.playingChanged(false)
        diagnostics.record(.player, "paused", track: current?.id, detail: "at \(positionMs) ms")
        updateNowPlaying(force: true)
        saveQueue()
        Diagnostics.shared.touch()
    }

    func seek(toMs ms: Int64) {
        guard current != nil else { return }
        let frame = Int64(Double(ms) * Double(engine.sampleRate) / 1000)
        engine.seek(toFrame: frame)
        clock.show(ms)
        if mixing {
            // a transition that was running is over; the next song is offered again
            mixing = false
            withdrawNext()
            prepareNext()
        }
        updateNowPlaying(force: true)
    }

    func stop() {
        listening.stopped(.stopped)
        engine.unload()
        stopClock()
        withdrawNext()
        isPlaying = false
        current = nil
        refreshArtwork()
        clock.show(0)
        resolved = nil
        preview = nil
        session.clearNowPlaying()
    }

    // MARK: sound settings

    /// Applies equalizer, normalisation, AutoMix and Battery Saver to the running engine.
    func applySoundSettings() {
        if isPlaying { startClock() }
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

    /// What the automatic loop search is doing for a song.
    func loopSearch(_ id: UUID) -> AnalysisService.Status? { analysis.status[id] }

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
        withdrawNext()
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
                withdrawNext()
                tokenTrack = [to: id]
                listening.trackStarted(t, playing: isPlaying, previousEnd: .completed)
                diagnostics.record(.transition, mixing ? "mixed into the next song" : "went on to the next song without a gap", track: id)
                becameCurrent(t)
                prepareNext()
            case .loopPass:
                listening.loopPass()
                updateNowPlaying(force: true)   // the time jumped back
            case .mixStarted:
                mixing = true
            case .mixEnded:
                mixing = false
            case .ended:
                break
            }
        }
        if foreground { clock.show(positionMs) }
        if engine.reachedEnd {
            if !playFollowing() {
                listening.stopped(.completed)
                pause(); seek(toMs: 0)
            }
        }
        updateNowPlaying(force: false)
    }

    /// Goes on to the first following song that can be opened. False at the end of the queue, and when
    /// nothing in it plays: a queue of damaged or missing files must not be tried over and over.
    private func playFollowing() -> Bool {
        let failures = engine.decodeFailures.value
        if failures > seenDecodeFailures { diagnostics.record(.audio, "decoding stopped early", track: current?.id, detail: "at \(positionMs) ms") }
        unreadableInARow = failures > seenDecodeFailures && positionMs < 1000 ? unreadableInARow + 1 : 0
        seenDecodeFailures = failures
        guard unreadableInARow < max(queue.count, 1) else {
            unreadableInARow = 0
            diagnostics.record(.audio, "nothing in the queue can be read")
            errorMessage = "The songs in the queue could not be read."
            return false
        }
        let before = index
        for _ in queue.indices {
            guard let i = followingIndex(userInitiated: false) else { break }
            index = i
            if let t = library.track(queue[i]), load(t, autoplay: true, previousEnd: .completed) { return true }
            if i == before { break }   // back where it started, or repeating a song that is gone
        }
        index = before
        return false
    }

    private func updateNowPlaying(force: Bool) {
        guard let t = current else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastNowPlaying) < 30 { return }
        lastNowPlaying = now
        let fresh = library.track(t.id) ?? t
        session.updateNowPlaying(title: fresh.title, artist: fresh.artist, album: fresh.album, artwork: lockScreenItem(for: fresh.id),
                                 durationMs: durationMs, positionMs: positionMs, playing: isPlaying, looping: isLooping, favorite: fresh.favorite)
    }

    /// Asks for the current song's artwork; a song that already has its own is left alone. `retry` also asks
    /// again for one that could not be read before.
    private func refreshArtwork(retry: Bool = false) {
        if retry && artwork.image == nil { artwork.forget() }
        let store = library.artworkStore, loader = artwork
        let t = current.flatMap { library.track($0.id) ?? $0 }
        loader.request(trackId: t?.id, hasArtwork: t?.hasArtwork ?? false, px: Self.artworkPixels, revision: t.map { store.revision($0.id) } ?? 0,
                       cached: { store.cached($0, maxPixel: $1) },
                       fetch: { id, px, done in
                           let flag = store.load(id, maxPixel: px, done: done)
                           loader.cancelFetch = { flag.cancel() }
                       })
    }
    static let artworkPixels = 1200

    /// While the artwork loads there is none on the lock screen, never the previous song's.
    private func lockScreenItem(for id: UUID) -> MPMediaItemArtwork? {
        guard let image = artwork.image, artwork.shownTrackId == id else { lockScreenArtwork = nil; return nil }
        if let a = lockScreenArtwork, a.image === image { return a.item }
        let item = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        lockScreenArtwork = (image, item)
        return item
    }

    /// For diagnostics: what is going on right now.
    var diagnosticState: DiagnosticState {
        var s = DiagnosticState(at: Date())
        s.foreground = foreground; s.playing = isPlaying; s.engineRunning = engine.isRunning; s.mixing = mixing; s.looping = isLooping
        s.trackId = current?.id; s.positionMs = positionMs; s.dropouts = engine.underruns.value; s.decodeFailures = engine.decodeFailures.value
        s.backgroundWork = ResourceGovernor.shared.work.runningKey.map { String($0.prefix { $0 != "-" }) }
        s.thermal = "\(ResourceGovernor.shared.thermal)"
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.memoryMB = Diagnostics.memoryMB
        return s
    }

    /// After song information or a favourite changed: picks up the library's copy of the current song
    /// and updates the lock screen at once.
    func refreshNowPlayingInfo() {
        if let c = current, let fresh = library.track(c.id), fresh != c { current = fresh }
        updateNowPlaying(force: true)
    }
}
