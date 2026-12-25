import Foundation
import SeemlessCore

/// Turns playback into listen records exactly once (ListenTracker), stores them, updates play and skip
/// counts, queues scrobbles, and reports newly unlocked achievements. Main thread only.
final class ListeningService: ObservableObject {
    /// Achievements unlocked by the latest listens (for a brief notice).
    @Published var newUnlocks: [AchievementState] = []
    private let library: LibraryModel
    private let tracker = ListenTracker()
    private var checkpointTimer: Timer?
    var onListen: ((ListenRecord) -> Void)?
    struct LoopInfo { let id: UUID?; let source: String }
    /// The loop currently playing (set by the player); stored with each repetition from 1.2.1+ on.
    var currentLoop: LoopInfo?

    init(library: LibraryModel) {
        self.library = library
        // a listen left open when the app was killed is recorded with the time heard until then
        if let r = library.history.recoverOpenListen() { record(r) }
        checkpointTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.checkpoint() }
    }

    private func snapshot(_ t: Track) -> TrackSnapshot {
        TrackSnapshot(trackId: t.id, trackKey: TextKey.track(t.artist ?? t.albumArtist, t.title), title: t.title, artist: t.artist,
                      album: t.album, albumArtist: t.albumArtist, genre: t.genre, trackNumber: t.trackNumber, durationMs: t.durationMs)
    }

    func trackStarted(_ t: Track, playing: Bool, previousEnd: EndReason) {
        if let r = tracker.start(snapshot(t), playing: playing, previousEnd: previousEnd) { record(r) }
        checkpoint()
    }
    func playingChanged(_ playing: Bool) { tracker.onPlayingChanged(playing); checkpoint() }
    func loopPass() { if let r = tracker.onLoopPass() { record(r) } }
    func stopped(_ reason: EndReason) { if let r = tracker.close(reason) { record(r) }; checkpoint() }

    private func checkpoint() {
        library.history.setOpen(tracker.checkpoint())
    }

    private func record(_ listen: ListenRecord) {
        guard library.settings.historyEnabled else { return }
        var r = listen
        if r.loopPass > 0, r.loopSource == nil, let l = currentLoop {
            r.loopSource = l.source; r.loopId = l.id
        }
        guard library.history.add(r) else { return }
        if r.loopPass > 0, let lid = r.loopId, library.loops.contains(where: { $0.id == lid }) {
            let at = Date(timeIntervalSince1970: Double(r.startedAt + r.listenedMs) / 1000)
            library.updateLoop(lid) { $0.passCount += 1; $0.lastUsedAt = at }
        }
        if let id = r.localTrackId, library.track(id) != nil {
            library.update(id) { t in
                if r.meaningful { t.playCount += 1; t.lastPlayedAt = Date(timeIntervalSince1970: Double(r.startedAt) / 1000) }
                if r.skipped { t.skipCount += 1 }
            }
        }
        let s = library.settings
        if ScrobbleRules.eligible(durationMs: r.durationMs, listenedMs: r.listenedMs), let artist = r.artist ?? r.albumArtist {
            let sc = Scrobble(listenId: r.id, artist: artist, track: r.title, album: r.album, albumArtist: r.albumArtist, durationMs: r.durationMs,
                              trackNumber: r.localTrackId.flatMap { library.track($0)?.trackNumber }, timestampSec: r.startedAt / 1000)
            if s.lastFmEnabled { library.history.scrobbleQueue.enqueue(sc, service: .lastfm) }
            if s.listenBrainzEnabled { library.history.scrobbleQueue.enqueue(sc, service: .listenbrainz) }
        }
        library.historyChanged()
        let unlocked = library.checkAchievements()
        if !unlocked.isEmpty && s.achievementNotices { newUnlocks = unlocked }
        onListen?(r)
    }
}
