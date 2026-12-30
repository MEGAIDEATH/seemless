import XCTest
@testable import Seemless
import SeemlessCore

final class WidgetSnapshotTests: XCTestCase {
    private let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Riyadh")!; return c }()
    // midday in Riyadh, so "10 minutes ago" and "30 minutes ago" are both today
    private let now = Date(timeIntervalSince1970: 1_798_016_400)

    private func track(_ title: String, artist: String = "Artist", fav: Date? = nil) -> Track {
        var t = Track(fileName: "\(title).wav", title: title, artist: artist, durationMs: 200_000, format: "wav", sampleRate: 44_100, channels: 2, fileSize: 1)
        t.favorite = fav != nil
        t.favoritedAt = fav
        return t
    }

    private func listen(_ t: Track, minutesAgo: Double, ms: Int64, loopPass: Int = 0) -> ListenRecord {
        ListenRecord(trackKey: t.title, title: t.title, artist: t.artist, album: nil, albumArtist: nil, genre: nil,
                     startedAt: Int64((now.timeIntervalSince1970 - minutesAgo * 60) * 1000), utcOffsetSeconds: 3 * 3600, listenedMs: ms,
                     durationMs: t.durationMs, completed: true, skipped: false, localTrackId: t.id, loopPass: loopPass)
    }

    private func input(tracks: [Track], history: [ListenRecord] = [], playlists: [Playlist] = [], loops: [SavedLoop] = [],
                       current: Track? = nil, playing: Bool = false) -> WidgetSnapshotBuilder.Input {
        .init(now: now, calendar: cal, current: current, isPlaying: playing, positionMs: 30_000, durationMs: 200_000, looping: false, loopLabel: nil,
              tracks: tracks, recentlyPlayed: Array(tracks.prefix(3)), playlists: playlists, loops: loops, history: history, recognitions: [],
              feed: DiscoveryFeed(), loopFeaturesEnabled: true, artworkName: { "\($0.id.uuidString)-0.jpg" })
    }

    func testFavouritesNowPlayingAndLinks() {
        let a = track("A", fav: now.addingTimeInterval(-100)), b = track("B", fav: now.addingTimeInterval(-10)), c = track("C")
        var p = Playlist(name: "Mix", trackIds: [c.id, a.id], createdAt: now)
        p.favoritedAt = now
        let s = WidgetSnapshotBuilder.build(input(tracks: [a, b, c], playlists: [p], current: b, playing: true))
        XCTAssertEqual(s.favoriteSongs.map(\.title), ["B", "A"], "latest favourite first, unfavourited songs left out")
        XCTAssertEqual(s.favoritePlaylists.first?.detail, "2 songs")
        XCTAssertEqual(s.favoritePlaylists.first?.artwork, "\(c.id.uuidString)-0.jpg", "playlist shows its first song's artwork")
        XCTAssertEqual(s.favoritePlaylists.first?.url, "seemless://playlist/\(p.id.uuidString)")
        XCTAssertEqual(s.nowPlaying?.title, "B")
        XCTAssertEqual(s.nowPlaying?.isPlaying, true)
        XCTAssertEqual(s.recentlyPlayed.first?.url, "seemless://track/\(a.id.uuidString)")
    }

    func testListeningAndLoopStatistics() {
        let a = track("A", artist: "Ann"), b = track("B", artist: "Bob")
        let h = [listen(a, minutesAgo: 10, ms: 120_000), listen(a, minutesAgo: 60 * 24 * 2, ms: 180_000), listen(b, minutesAgo: 30, ms: 60_000, loopPass: 1),
                 listen(b, minutesAgo: 60 * 24 * 30, ms: 600_000)]   // a month ago: outside the week
        var loop = SavedLoop(trackId: b.id, name: "Chorus", startFrame: 0, endFrame: 44_100, sampleRate: 44_100, crossfadeMs: 0,
                             correlation: 1, origin: .manual, createdAt: now, trackTitle: "B", trackArtist: "Bob")
        loop.passCount = 7
        let s = WidgetSnapshotBuilder.build(input(tracks: [a, b], history: h, loops: [loop]))
        XCTAssertEqual(s.listening.minutesToday, 3)
        XCTAssertEqual(s.listening.minutesThisWeek, 6)
        XCTAssertEqual(s.listening.lastSevenDays.count, 7)
        XCTAssertEqual(s.listening.lastSevenDays.reduce(0, +), 6)
        XCTAssertEqual(s.listening.topArtistThisWeek, "Ann")
        XCTAssertEqual(s.listening.topSongThisWeek?.title, "A")
        XCTAssertEqual(s.loopStats.savedLoops, 1)
        XCTAssertEqual(s.loopStats.passesThisWeek, 1)
        XCTAssertEqual(s.loopStats.topLoop?.title, "B")
        XCTAssertEqual(s.loopStats.topLoop?.detail, "7 passes")
    }

    func testOnlyChangedWidgetsReload() {
        let a = track("A")
        let first = WidgetSnapshotBuilder.build(input(tracks: [a], current: a, playing: true))
        XCTAssertEqual(WidgetSnapshotBuilder.changedKinds(nil, first), Set(WidgetSnapshotBuilder.allKinds))
        XCTAssertTrue(WidgetSnapshotBuilder.changedKinds(first, first).isEmpty)
        // while playing, position moving on as expected needs no reload (the widget's timer draws it)
        var later = first
        later.generatedAt = first.generatedAt.addingTimeInterval(20)
        later.nowPlaying?.positionMs += 20_000
        later.nowPlaying?.capturedAt = later.generatedAt
        XCTAssertTrue(WidgetSnapshotBuilder.changedKinds(first, later).isEmpty)
        // a seek does
        later.nowPlaying?.positionMs += 60_000
        XCTAssertTrue(WidgetSnapshotBuilder.changedKinds(first, later).contains(WidgetKinds.nowPlaying))
        // pausing does, and only for playback widgets
        var paused = first
        paused.nowPlaying?.isPlaying = false
        XCTAssertEqual(WidgetSnapshotBuilder.changedKinds(first, paused), [WidgetKinds.nowPlaying, WidgetKinds.loop])
    }

    func testSnapshotFileRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = WidgetSnapshotBuilder.build(input(tracks: [track("A")]))
        XCTAssertTrue(WidgetStore.save(s, to: dir))
        XCTAssertEqual(WidgetStore.load(from: dir), s)
        XCTAssertNil(WidgetStore.load(from: nil))
        XCTAssertFalse(WidgetStore.save(s, to: nil))
    }

    /// What the Battery Saver control shows and leaves for the app.
    func testBatterySaverIsSharedWithItsControl() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertFalse(BatterySaverShare.isOn(in: dir)); XCTAssertNil(BatterySaverShare.takeAsked(in: dir))
        BatterySaverShare.set(true, in: dir); XCTAssertTrue(BatterySaverShare.isOn(in: dir))
        BatterySaverShare.set(false, in: dir); XCTAssertFalse(BatterySaverShare.isOn(in: dir))
        BatterySaverShare.ask(true, in: dir)
        XCTAssertEqual(BatterySaverShare.takeAsked(in: dir), true); XCTAssertNil(BatterySaverShare.takeAsked(in: dir), "done once")
    }

    /// Shortcuts has an action for each way, and none of them turns into its opposite.
    @MainActor func testPlayPauseAndBatterySaverAreApartInShortcuts() async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("intents need iOS 17") }
        var asked: [SeemlessCommand] = []
        let saved = SeemlessIntentBridge.handler
        SeemlessIntentBridge.handler = { asked.append($0); return true }
        defer { SeemlessIntentBridge.handler = saved }
        _ = try await PlayIntent().perform(); _ = try await PauseIntent().perform()
        _ = try await BatterySaverOnIntent().perform(); _ = try await BatterySaverOffIntent().perform()
        XCTAssertEqual(asked, [.play, .pause, .batterySaver(true), .batterySaver(false)])
        XCTAssertFalse(PlayPauseIntent.isDiscoverable, "the two together are only for the one button of widgets")
    }

    func testIdentifyCommandOnlyNavigates() {
        let exp = expectation(forNotification: .seemlessDeepLink, object: nil) { ($0.object as? URL)?.absoluteString == "seemless://identify" }
        let saved = SeemlessIntentBridge.handler
        SeemlessIntentBridge.handler = { c in
            if c == .openIdentify { NotificationCenter.default.post(name: .seemlessDeepLink, object: URL(string: "seemless://identify")!) }
            return true
        }
        XCTAssertTrue(SeemlessIntentBridge.send(.openIdentify))
        wait(for: [exp], timeout: 1)
        SeemlessIntentBridge.handler = saved
    }
}
