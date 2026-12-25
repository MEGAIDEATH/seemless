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

    private func record(_ r: ListenRecord) {
        guard library.settings.historyEnabled else { return }
        guard library.history.add(r) else { return }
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
