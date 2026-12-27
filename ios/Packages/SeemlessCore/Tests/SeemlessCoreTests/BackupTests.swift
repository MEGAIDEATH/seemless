import XCTest
@testable import SeemlessCore

/// Full backups: export → clear → restore → compare, merge and replace, damaged and foreign files,
/// ZIP64, and that no credentials or device-only data end up in the archive.
final class BackupTests: XCTestCase {
    private func dir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A library of `n` songs with real files, artwork for every third, loops, playlists, history and settings.
    private func makeLibrary(_ n: Int, in d: URL) throws -> (LibraryStore, HistoryStore) {
        let store = try LibraryStore(directory: d)
        let history = try HistoryStore(directory: d)
        for i in 0..<n {
            let name = "\(UUID().uuidString).flac"
            let bytes = Data((0..<(512 + i)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i) })
            try bytes.write(to: store.musicDirectory.appendingPathComponent(name))
            var t = Track(fileName: name, title: "Song \(i)", artist: "Artist \(i % 13)", album: "Album \(i % 37)", trackNumber: i % 12 + 1,
                          durationMs: 200_000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: Int64(bytes.count), hasArtwork: i % 3 == 0)
            t.contentHash = "hash-\(i)"
            t.favorite = i % 5 == 0; if t.favorite { t.favoritedAt = Date(timeIntervalSince1970: Double(1_700_000_000 + i)) }
            t.playCount = i % 7; t.composer = i % 4 == 0 ? "Composer" : nil
            if i % 9 == 0 { t.originalTags = t.tagSnapshot; t.title = "Edited \(i)"; t.libraryOnlyFields = ["title"] }
            if t.hasArtwork { try Data(repeating: UInt8(i % 255), count: 300).write(to: store.artworkURL(for: t.id)) }
            store.add(t)
            if i % 4 == 0 {
                store.saveLoop(SavedLoop(trackId: t.id, name: "Loop \(i)", startFrame: 1000, endFrame: 50_000, sampleRate: 44_100, crossfadeMs: 10,
                                         correlation: 0.9, origin: .manual, trackTitle: t.title, trackArtist: t.artist), select: i % 8 == 0)
            }
            history.add(ListenRecord(trackKey: "k\(i)", title: t.title, artist: t.artist, album: t.album, albumArtist: nil, genre: nil,
                                     startedAt: 1_766_000_000_000 + Int64(i) * 1000, utcOffsetSeconds: 0, listenedMs: 60_000, durationMs: 200_000,
                                     completed: true, skipped: false, localTrackId: t.id))
        }
        let mix = store.createPlaylist("Mix", trackIds: store.tracks.prefix(20).map(\.id))
        store.setPlaylistFavorite(mix.id, true)
        _ = store.createPlaylist("Not a favourite")
        var s = store.settings
        s.theme = .ocean; s.accentMode = .custom; s.accentColor = 0x34D399
        s.setSort(SortPreference(key: .year, ascending: false), for: .albums)
        s.eqEnabled = true; s.normalizationEnabled = true
        store.settings = s
        try store.save(); try history.save()
        return (store, history)
    }

    func testExportClearRestoreGivesTheSameLibrary() throws {
        let src = dir()
        let (store, history) = try makeLibrary(300, in: src)
        let zip = dir().appendingPathComponent("Seemless Backup.zip")
        let m = try LibraryBackup.export(snapshot: store.snapshot, history: history.records, musicDirectory: store.musicDirectory,
                                         artworkDirectory: store.artworkDirectory, includeAudio: true, appVersion: "1.2.1", to: zip)
        XCTAssertEqual(m.media.tracks, 300); XCTAssertEqual(m.media.audioFiles, 300); XCTAssertEqual(m.media.artworkFiles, 100)
        XCTAssertEqual(m.media.historyRecords, 300)

        // a brand-new, empty library restores it
        let dst = dir()
        let empty = try LibraryStore(directory: dst), emptyHistory = try HistoryStore(directory: dst)
        let summary = try LibraryBackup.inspect(zip)
        let plan = LibraryBackup.plan(current: empty.snapshot, currentHistory: [], backup: summary, mode: .replace, restoreSettings: true,
                                      musicFileExists: { FileManager.default.fileExists(atPath: empty.musicDirectory.appendingPathComponent($0).path) })
        XCTAssertEqual(plan.audioToRestore.count, 300); XCTAssertEqual(plan.artworkToRestore.count, 100)
        let staging = dst.appendingPathComponent("staging")
        try LibraryBackup.stage(zip, plan: plan, manifest: summary.manifest, staging: staging)
        for f in try FileManager.default.contentsOfDirectory(atPath: staging.appendingPathComponent("Music").path) {
            try FileManager.default.moveItem(at: staging.appendingPathComponent("Music/\(f)"), to: empty.musicDirectory.appendingPathComponent(f))
        }
        for f in try FileManager.default.contentsOfDirectory(atPath: staging.appendingPathComponent("Artwork").path) {
            try FileManager.default.moveItem(at: staging.appendingPathComponent("Artwork/\(f)"), to: empty.artworkDirectory.appendingPathComponent(f))
        }
        empty.replaceSnapshot(plan.snapshot); emptyHistory.replaceAll(plan.history)
        try empty.save(); try emptyHistory.save()

        let restored = try LibraryStore(directory: dst), rh = try HistoryStore(directory: dst)
        // dates are stored to the second, so compare with the library as read back from disk
        var expected = try LibraryStore(directory: src).snapshot; expected.playback = nil
        XCTAssertEqual(restored.snapshot.tracks, expected.tracks, "songs, edits, favourites, counts")
        XCTAssertEqual(restored.snapshot.loops, expected.loops)
        XCTAssertEqual(restored.snapshot.playlists, expected.playlists)
        XCTAssertEqual(restored.snapshot.settings, expected.settings, "theme, accent, sorts, EQ, normalisation")
        XCTAssertEqual(rh.records, history.records)
        for t in expected.tracks {
            XCTAssertEqual(try Data(contentsOf: restored.fileURL(for: t)), try Data(contentsOf: store.fileURL(for: t)), "audio identical")
            if t.hasArtwork { XCTAssertEqual(try Data(contentsOf: restored.artworkURL(for: t.id)), try Data(contentsOf: store.artworkURL(for: t.id))) }
        }
    }

    func testMergeKeepsLocalDataAndSkipsDuplicates() throws {
        let src = dir()
        let (store, history) = try makeLibrary(40, in: src)
        let zip = dir().appendingPathComponent("b.zip")
        try LibraryBackup.export(snapshot: store.snapshot, history: history.records, musicDirectory: store.musicDirectory,
                                 artworkDirectory: store.artworkDirectory, includeAudio: false, appVersion: "1.2.1", to: zip)
        // here: a different song, plus a re-import of song 0 under a new id (same audio)
        var here = LibrarySnapshot()
        let mine = Track(fileName: "mine.flac", title: "Mine", durationMs: 1, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        var copy = Track(fileName: "copy.flac", title: "Song 0", durationMs: 1, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        copy.contentHash = "hash-0"; copy.playCount = 99
        here.tracks = [mine, copy]
        here.settings.theme = .graphite
        let s = try LibraryBackup.inspect(zip)
        let plan = LibraryBackup.plan(current: here, currentHistory: [], backup: s, mode: .merge, restoreSettings: false, musicFileExists: { _ in true })
        XCTAssertEqual(plan.snapshot.tracks.count, 41, "39 new + the 2 here (song 0 kept once)")
        XCTAssertEqual(plan.duplicatesSkipped, 1)
        let merged0 = plan.snapshot.tracks.first { $0.id == copy.id }!
        XCTAssertEqual(merged0.playCount, 99, "higher count kept")
        XCTAssertTrue(merged0.favorite, "favourite from the backup")
        XCTAssertEqual(plan.snapshot.settings.theme, .graphite, "settings kept unless asked")
        XCTAssertTrue(plan.removedTrackIds.isEmpty, "a merge never removes anything")
        // the backup's loop for song 0 now points at the copy that was kept
        let loop0 = plan.snapshot.loops.first { $0.name == "Loop 0" }!
        XCTAssertEqual(loop0.trackId, copy.id)
        XCTAssertEqual(plan.history.filter { $0.localTrackId == copy.id }.count, 1)
        // replace lists what it would remove
        let rep = LibraryBackup.plan(current: here, currentHistory: [], backup: s, mode: .replace, restoreSettings: true, musicFileExists: { _ in false })
        XCTAssertEqual(Set(rep.removedTrackIds), [mine.id, copy.id])
        XCTAssertEqual(rep.withoutAudio, 40, "audio not included: songs restored without files are counted")
    }

    func testDamagedAndForeignFilesAreRefused() throws {
        let src = dir()
        let (store, history) = try makeLibrary(10, in: src)
        let zip = dir().appendingPathComponent("b.zip")
        try LibraryBackup.export(snapshot: store.snapshot, history: history.records, musicDirectory: store.musicDirectory,
                                 artworkDirectory: store.artworkDirectory, includeAudio: true, appVersion: "1.2.1", to: zip)
        var bytes = try Data(contentsOf: zip)
        // inside the library document; a header field that nothing reads would not count as damage
        let at = try XCTUnwrap(bytes.range(of: Data("library.json".utf8))).upperBound + 200
        bytes[at] ^= 0x55
        let bad = dir().appendingPathComponent("bad.zip"); try bytes.write(to: bad)
        XCTAssertThrowsError(try LibraryBackup.inspect(bad))
        let foreign = dir().appendingPathComponent("other.zip")
        try ZipArchive.write([("hello.txt", Data("hi".utf8))]).write(to: foreign)
        XCTAssertThrowsError(try LibraryBackup.inspect(foreign)) { XCTAssertTrue("\($0.localizedDescription)".contains("not a Seemless backup")) }
        let text = dir().appendingPathComponent("x.zip"); try Data("not a zip".utf8).write(to: text)
        XCTAssertThrowsError(try LibraryBackup.inspect(text))
    }

    func testNewerBackupsAreRefusedWithAReason() throws {
        let d = dir(), zip = d.appendingPathComponent("n.zip")
        let w = try StreamingZip.Writer(url: zip)
        let m = LibraryBackup.Manifest(format: LibraryBackup.format, formatVersion: 99, appVersion: "9.0", platform: "iOS", createdAt: Date(), schemaVersion: 3,
                                       sections: [], files: [], media: .init(tracks: 0, audioIncluded: false, audioFiles: 0, audioBytes: 0, artworkFiles: 0, loops: 0, playlists: 0, historyRecords: 0),
                                       excluded: [])
        try w.add("manifest.json", data: try JSONEncoder.seemless.encode(m)); try w.finish()
        XCTAssertThrowsError(try LibraryBackup.inspect(zip)) { XCTAssertTrue($0.localizedDescription.contains("newer Seemless")) }
    }

    func testNoCredentialsOrDeviceBookmarksInBackups() throws {
        let src = dir()
        let (store, history) = try makeLibrary(3, in: src)
        var snap = store.snapshot
        snap.folders = [MusicFolder(name: "Music", bookmark: Data(repeating: 7, count: 64), displayPath: "On My iPhone/Music")]
        let zip = dir().appendingPathComponent("b.zip")
        let m = try LibraryBackup.export(snapshot: snap, history: history.records, musicDirectory: store.musicDirectory,
                                         artworkDirectory: store.artworkDirectory, includeAudio: false, appVersion: "1.2.1", to: zip)
        let r = try StreamingZip.Reader(url: zip)
        let lib = try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: try r.data("data/library.json"))
        XCTAssertEqual(lib.folders.first?.bookmark, Data(), "bookmarks are device-only and not exported")
        let text = String(decoding: try r.data("data/library.json"), as: UTF8.self).lowercased()
        for word in ["password", "sessionkey", "session_key", "token", "secret"] { XCTAssertFalse(text.contains(word), word) }
        XCTAssertTrue(m.excluded.contains { $0.contains("sign-ins") })
        XCTAssertFalse(r.entries.keys.contains { $0.hasPrefix("audio/") })
    }

    func testZip64WhenThereAreMoreThan65535Entries() throws {
        let zip = dir().appendingPathComponent("many.zip")
        let w = try StreamingZip.Writer(url: zip)
        for i in 0..<65_600 { try w.add("e/\(i)", data: Data([UInt8(i & 0xFF)])) }
        try w.finish()
        let r = try StreamingZip.Reader(url: zip)
        XCTAssertEqual(r.entries.count, 65_600)
        XCTAssertEqual(try r.data("e/65599"), Data([UInt8(65_599 & 0xFF)]))
    }

    func testEstimateSeparatesAudio() throws {
        let src = dir()
        let (store, _) = try makeLibrary(5, in: src)
        let e = LibraryBackup.estimate(store.snapshot, musicDirectory: store.musicDirectory, artworkDirectory: store.artworkDirectory, historyBytes: 0)
        XCTAssertEqual(e.audioFiles, 5)
        XCTAssertEqual(e.audio, UInt64((0..<5).reduce(0) { $0 + 512 + $1 }))
        XCTAssertGreaterThan(e.withoutAudio, 0)
    }

    /// Playlist favourites survive a restart, a full backup and restore, and a merge in either direction.
    func testPlaylistFavoritesPersistAndRestore() throws {
        let src = dir()
        let (store, history) = try makeLibrary(5, in: src)
        let reloaded = try LibraryStore(directory: src)
        XCTAssertEqual(reloaded.snapshot.playlists.filter(\.favorite).map(\.name), ["Mix"], "kept across a restart")
        let updatedBefore = reloaded.snapshot.playlists.first { $0.name == "Mix" }!.updatedAt
        reloaded.setPlaylistFavorite(reloaded.snapshot.playlists.first { $0.name == "Mix" }!.id, true)
        XCTAssertEqual(reloaded.snapshot.playlists.first { $0.name == "Mix" }!.updatedAt, updatedBefore, "favouriting is not an edit of the songs")

        let zip = dir().appendingPathComponent("p.zip")
        try LibraryBackup.export(snapshot: store.snapshot, history: history.records, musicDirectory: store.musicDirectory,
                                 artworkDirectory: store.artworkDirectory, includeAudio: false, appVersion: "1.2.2", to: zip)
        let s = try LibraryBackup.inspect(zip)
        let replaced = LibraryBackup.plan(current: LibrarySnapshot(), currentHistory: [], backup: s, mode: .replace, restoreSettings: true, musicFileExists: { _ in true })
        XCTAssertEqual(replaced.snapshot.playlists.filter(\.favorite).map(\.name), ["Mix"])
        // merge: the same playlist here, not a favourite but edited later → stays a favourite (from the backup)
        var here = LibrarySnapshot()
        var mine = s.snapshot.playlists.first { $0.name == "Mix" }!
        mine.favoritedAt = nil; mine.updatedAt = mine.updatedAt.addingTimeInterval(3600); mine.trackIds = []
        here.playlists = [mine]
        let merged = LibraryBackup.plan(current: here, currentHistory: [], backup: s, mode: .merge, restoreSettings: false, musicFileExists: { _ in true })
        let m = merged.snapshot.playlists.first { $0.id == mine.id }!
        XCTAssertTrue(m.favorite); XCTAssertEqual(m.trackIds, [], "the newer contents here are kept")
        // older backups (no favourite field) decode as not favourite
        let old = #"{"id":"6F1E2B3C-0000-4000-8000-000000000009","name":"Old","trackIds":[],"createdAt":"2025-01-01T00:00:00Z","updatedAt":"2025-01-01T00:00:00Z"}"#
        XCTAssertFalse(try JSONDecoder.seemless.decode(Playlist.self, from: Data(old.utf8)).favorite)
    }

    func testProfileExportHoldsPictureStatisticsAndMilestoneProgress() throws {
        let (store, history) = try makeLibrary(40, in: dir())
        let photo = dir().appendingPathComponent("photo.jpg"); try Data([1, 2, 3]).write(to: photo)
        let states = Milestones.evaluate(MilestoneInputs(records: history.records), stored: [:])
        let summary = ProfileSummary(history: history.records, milestones: states, today: LocalDate(2026, 1, 5))
        XCTAssertEqual(summary.allTime.minutes, 40); XCTAssertEqual(summary.artists.count, 13); XCTAssertEqual(summary.months.map(\.period), ["2025-12"]); XCTAssertEqual(summary.years.map(\.period), ["2025"])
        XCTAssertEqual(summary.milestones.first { $0.id == "trk-250" }?.progress, 40); XCTAssertEqual(summary.allTime.numbers.first?.value, "40 min")
        let zip = dir().appendingPathComponent("p.zip")
        let m = try LibraryBackup.export(snapshot: store.snapshot, history: history.records, musicDirectory: store.musicDirectory, artworkDirectory: store.artworkDirectory,
                                         includeAudio: false, appVersion: "1.3", to: zip, profilePhoto: photo, summary: summary)
        XCTAssertTrue(m.sections.contains("profilePhoto")); XCTAssertTrue(m.files.contains { $0.path == "data/statistics.json" })
        let read = try LibraryBackup.inspect(zip)
        XCTAssertTrue(read.hasPhoto)
        func plan(_ mode: LibraryBackup.Mode, _ has: Bool) -> LibraryBackup.Plan {
            LibraryBackup.plan(current: LibrarySnapshot(), currentHistory: [], backup: read, mode: mode, restoreSettings: false, hasPhoto: has, musicFileExists: { _ in false })
        }
        XCTAssertFalse(plan(.merge, true).photo, "a picture here is not replaced by merging"); XCTAssertTrue(plan(.merge, false).photo); XCTAssertTrue(plan(.replace, true).photo)
        let staging = dir().appendingPathComponent("s")
        try LibraryBackup.stage(zip, plan: plan(.merge, false), manifest: read.manifest, staging: staging)
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("photo.jpg")), Data([1, 2, 3]))
    }

    func testMergeRecognisesASongByItsTagsWhenTheFilesDiffer() throws {
        func track(_ album: String, _ hash: String?) -> Track {
            var t = Track(fileName: "\(album).x", title: "Song", artist: "Band", album: album, durationMs: 200_000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: Int64(album.count)); t.contentHash = hash; return t
        }
        var here = LibrarySnapshot(); here.tracks = [track("LP", "a")]
        var there = LibrarySnapshot(); there.tracks = [track("LP", nil), track("Live", nil)]; there.tracks[0].favorite = true
        there.playlists = [Playlist(name: "P", trackIds: there.tracks.map(\.id))]
        let zip = dir().appendingPathComponent("t.zip")
        try LibraryBackup.export(snapshot: there, history: [], musicDirectory: dir(), artworkDirectory: dir(), includeAudio: false, appVersion: "1", to: zip)
        let p = LibraryBackup.plan(current: here, currentHistory: [], backup: try LibraryBackup.inspect(zip), mode: .merge, restoreSettings: false, musicFileExists: { $0 == here.tracks[0].fileName })
        XCTAssertEqual(p.snapshot.tracks.map(\.album), ["LP", "Live"]); XCTAssertTrue(p.snapshot.tracks[0].favorite); XCTAssertEqual(p.withoutAudio, 1)
        XCTAssertEqual(p.snapshot.playlists.first?.trackIds, p.snapshot.tracks.map(\.id))
    }
}
