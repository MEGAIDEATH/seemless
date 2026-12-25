import XCTest
@testable import SeemlessCore

/// Upgrading a 1.2.1 (schema 1) library keeps every track, loop, analysis and setting, backs up the
/// original document, and adds the schema 2 fields with their defaults.
final class MigrationTests: XCTestCase {
    private func dir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("seemless-mig-\(UUID().uuidString)", isDirectory: true) }

    /// Exactly what the 1.2.1 iOS build writes (schema 1).
    private let v1 = """
    {"schemaVersion":1,"settings":{"loopPlayback":false,"useDetectedLoopByDefault":true,"analyzeOnPlay":false,"playIntroOnce":true,"crossfadeOverrideMs":120},
     "tracks":[{"id":"11111111-1111-1111-1111-111111111111","fileName":"a.flac","title":"Song A","artist":"Artist","durationMs":32000,"format":"FLAC",
       "sampleRate":22050,"channels":2,"fileSize":1006463,"hasArtwork":false,"addedAt":"2026-12-25T12:00:00Z","playCount":3,
       "selectedLoopId":"22222222-2222-2222-2222-222222222222","lyrics":"[00:01.00]hi"}],
     "loops":[{"id":"22222222-2222-2222-2222-222222222222","trackId":"11111111-1111-1111-1111-111111111111","startFrame":143326,"endFrame":496128,
       "sampleRate":22050,"crossfadeMs":60,"correlation":0.97,"origin":"manual","createdAt":"2026-12-25T12:05:00Z","trackTitle":"Song A","trackArtist":"Artist"}],
     "analyses":[]}
    """

    func testV1LibraryUpgradesWithoutLoss() throws {
        let d = dir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(v1.utf8).write(to: d.appendingPathComponent("library.json"))
        let store = try LibraryStore(directory: d)
        XCTAssertEqual(store.snapshot.schemaVersion, LibrarySnapshot.currentSchema)
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.appendingPathComponent("library-v1-backup.json").path), "original kept")
        let t = try XCTUnwrap(store.tracks.first)
        XCTAssertEqual(t.title, "Song A"); XCTAssertEqual(t.playCount, 3); XCTAssertEqual(t.lyrics, "[00:01.00]hi")
        XCTAssertEqual(t.selectedLoopId?.uuidString, "22222222-2222-2222-2222-222222222222")
        XCTAssertFalse(t.favorite); XCTAssertEqual(t.rating, 0); XCTAssertFalse(t.unloopable); XCTAssertNil(t.loudness)
        XCTAssertEqual(store.allLoops.count, 1); XCTAssertEqual(store.allLoops[0].startFrame, 143_326)
        XCTAssertFalse(store.settings.loopPlayback); XCTAssertFalse(store.settings.analyzeOnPlay); XCTAssertEqual(store.settings.crossfadeOverrideMs, 120)
        XCTAssertTrue(store.settings.normalizationEnabled); XCTAssertFalse(store.settings.autoMix.enabled); XCTAssertEqual(store.settings.repeatMode, .off)
        XCTAssertTrue(store.playlists.isEmpty)
        // saved and reloaded in schema 2, nothing changes
        store.createPlaylist("Mix", trackIds: [t.id])
        try store.save()
        let again = try LibraryStore(directory: d)
        XCTAssertEqual(again.snapshot, store.snapshot)
        // the backup is written once and never replaced
        let backup = try String(contentsOf: d.appendingPathComponent("library-v1-backup.json"))
        XCTAssertTrue(backup.contains("\"schemaVersion\":1"))
    }

    func testUnreadableLibraryIsKeptAside() throws {
        let d = dir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: d.appendingPathComponent("library.json"))
        let store = try LibraryStore(directory: d)
        XCTAssertTrue(store.tracks.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: d.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("library-unreadable-") })
    }

    func testHistoryStoreDedupRecoveryAndPersistence() throws {
        let d = dir()
        let h = try HistoryStore(directory: d)
        let r = ListenRecord(trackKey: "k", title: "T", artist: "A", album: nil, albumArtist: nil, genre: nil, startedAt: 1_766_000_000_000, utcOffsetSeconds: 10_800,
                             listenedMs: 90_000, durationMs: 180_000, completed: false, skipped: false)
        XCTAssertTrue(h.add(r)); XCTAssertFalse(h.add(r), "never counted twice")
        let snap = TrackSnapshot(trackId: nil, trackKey: "k", title: "T", artist: "A", album: nil, albumArtist: nil, genre: nil, trackNumber: nil, durationMs: 180_000)
        h.setOpen(ListenTracker.Checkpoint(id: "open-1", startedAt: 1_766_000_500_000, offset: 10_800, listened: 30_000, pass: 0, track: snap))
        try h.save()
        let h2 = try HistoryStore(directory: d)
        XCTAssertEqual(h2.records, [r]); XCTAssertEqual(h2.openListen?.id, "open-1")
        XCTAssertEqual(h2.recoverOpenListen()?.listenedMs, 30_000)
        XCTAssertNil(h2.recoverOpenListen(), "recovered once")
        XCTAssertEqual(h2.records.count, 2)
        XCTAssertEqual(h2.recap(.day, anyDay: r.localDate, today: r.localDate.plusDays(1)).listenedMs, 120_000)
        h2.scrobbleQueue.enqueue(Scrobble(listenId: r.id, artist: "A", track: "T", album: nil, albumArtist: nil, durationMs: 180_000, trackNumber: nil, timestampSec: 1), service: .lastfm)
        try h2.save()
        XCTAssertEqual(try HistoryStore(directory: d).scrobbleQueue.pendingCount, 1)
    }

    /// Schema 2 → 3: older saved loops, songs and settings decode with the new fields at their defaults,
    /// and the old "accent from artwork" switch becomes the matching accent mode.
    func testSchema3DecodesOlderData() throws {
        let loopJSON = #"{"id":"6F1E2B3C-0000-4000-8000-000000000001","trackId":"6F1E2B3C-0000-4000-8000-000000000002","startFrame":100,"endFrame":200,"sampleRate":44100,"crossfadeMs":10,"correlation":0.9,"origin":"manual","createdAt":0,"trackTitle":"T"}"#
        let loop = try JSONDecoder().decode(SavedLoop.self, from: Data(loopJSON.utf8))
        XCTAssertEqual(loop.passCount, 0); XCTAssertNil(loop.lastUsedAt); XCTAssertEqual(loop.endFrame, 200)
        let s1 = try JSONDecoder().decode(PlayerSettings.self, from: Data(#"{"accentFromArtwork":true}"#.utf8))
        XCTAssertEqual(s1.accentMode, .nowPlaying)
        let s2 = try JSONDecoder().decode(PlayerSettings.self, from: Data(#"{"accentColor":255}"#.utf8))
        XCTAssertEqual(s2.accentMode, .custom)
        XCTAssertEqual(try JSONDecoder().decode(PlayerSettings.self, from: Data("{}".utf8)).accentMode, .seemless)
        // a round trip keeps the new fields
        var t = Track(fileName: "a.flac", title: "A", durationMs: 1, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        t.composer = "C"; t.favoritedAt = Date(timeIntervalSince1970: 5); t.libraryOnlyFields = ["album"]; t.artworkEdited = true
        let back = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
    }
}
