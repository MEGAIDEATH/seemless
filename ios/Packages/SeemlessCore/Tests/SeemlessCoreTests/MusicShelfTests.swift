import XCTest
@testable import SeemlessCore

/// Songs as Artist/Album/Title in Files.
final class MusicShelfTests: XCTestCase {
    private var dir: URL!
    private var files: URL { dir.appendingPathComponent("Files") }
    private let fm = FileManager.default
    override func setUp() { dir = fm.temporaryDirectory.appendingPathComponent("shelf-\(UUID())") }
    override func tearDown() { try? fm.removeItem(at: dir) }

    private func open(_ visible: Bool = true) throws -> LibraryStore { try LibraryStore(directory: dir.appendingPathComponent("lib"), filesDirectory: visible ? files : nil) }
    private func tree() -> [String] { ((try? fm.subpathsOfDirectory(atPath: files.path)) ?? []).filter { !($0 as NSString).pathExtension.isEmpty }.sorted() }
    private func song(_ title: String, _ artist: String?, _ album: String?, n: Int? = nil, bytes: String? = nil, in s: LibraryStore) throws -> UUID {
        let id = UUID(), data = Data((bytes ?? title + id.uuidString).utf8), name = "\(id.uuidString).mp3"
        try data.write(to: s.musicDirectory.appendingPathComponent(name))
        var t = Track(id: id, fileName: name, title: title, artist: artist, album: album, durationMs: 1000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: Int64(data.count))
        t.trackNumber = n
        s.add(t)
        return id
    }
    private func path(_ id: UUID, _ s: LibraryStore) -> String { s.track(id)!.fileName }

    func testNames() throws {
        func place(_ change: (inout Track) -> Void) -> String {
            var t = Track(fileName: "x.mp3", title: "Song", artist: "Ann", album: "One", durationMs: 1, format: "MP3", sampleRate: 1, channels: 1, fileSize: 1)
            change(&t)
            let p = MusicShelf.place(for: t); return p.folder + "/" + p.stem
        }
        XCTAssertEqual(place { _ in }, "Ann/One/Song")
        XCTAssertEqual(place { $0.trackNumber = 3 }, "Ann/One/03 Song")
        XCTAssertEqual(place { $0.trackNumber = 3; $0.discNumber = 2 }, "Ann/One/2-03 Song")
        XCTAssertEqual(place { $0.artist = "Ann feat. Bob" }, "Ann/One/Song")
        XCTAssertEqual(place { $0.artist = "Bob"; $0.albumArtist = "Various Artists" }, "Various Artists/One/Song")
        XCTAssertEqual(place { $0.artist = "AC/DC"; $0.album = "../.."; $0.title = "What? \"Now\": \u{7}yes..." }, "AC-DC/-/What 'Now'- yes")
        XCTAssertEqual(place { $0.artist = " "; $0.album = nil; $0.title = "..." }, "Unknown Artist/Unknown Album/Untitled")
        XCTAssertEqual(place { $0.artist = "Björk"; $0.album = "音楽" }, "Björk/音楽/Song")
        XCTAssertLessThanOrEqual(place { $0.title = String(repeating: "音", count: 300) }.utf8.count, 200)
    }

    func testSongsOfEarlierVersionsMove() throws {
        var s = try open(false)
        let a = try song("Hit", "Ann", "One", n: 1, in: s), b = try song("Hit", "Ann", "One", n: 1, in: s), c = try song("Hey", "ANN", "one", in: s)
        let gone = try song("Gone", "Ann", "One", in: s)
        try fm.removeItem(at: s.fileURL(for: s.track(gone)!))
        let bytes = try Data(contentsOf: s.fileURL(for: s.track(b)!))
        XCTAssertEqual(s.shelve(), 0, "no folder in Files, nothing moves")
        try s.save()

        s = try open()
        XCTAssertTrue(s.isAvailable(s.track(a)!), "played from where it is until it moves")
        XCTAssertEqual(s.shelve(), 3)
        XCTAssertEqual(path(a, s), "Ann/One/01 Hit.mp3"); XCTAssertEqual(path(b, s), "Ann/One/01 Hit (2).mp3")
        XCTAssertEqual(path(c, s), "Ann/One/Hey.mp3", "one folder, however it is written")
        XCTAssertEqual(try Data(contentsOf: s.fileURL(for: s.track(b)!)), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: s.musicDirectory.path), [])
        XCTAssertEqual(tree().count, 3)
        XCTAssertEqual(s.shelve(), 0, "nothing moves twice")

        // changed information moves the file, and no empty folder stays
        for id in [a, b, c] { s.update(id) { $0.artist = "Eve" } }
        XCTAssertEqual(s.shelve(), 3)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: files.path), ["Eve"])

        // removing a song: its file goes, others stay
        s.remove(a, deleteLoops: false)
        XCTAssertEqual(tree().count, 2)
        s.remove(b, deleteLoops: false); s.remove(c, deleteLoops: false)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: files.path), [])
    }

    func testEndedBetweenMovingAndSaving() throws {
        var s = try open()
        let a = try song("Hit", "Ann", "One", in: s)
        try s.save()
        s.shelve()                       // moved, never saved
        s = try open()
        XCTAssertFalse(s.isAvailable(s.track(a)!))
        XCTAssertEqual(s.findMoved(), 1)
        XCTAssertEqual(path(a, s), "Ann/One/Hit.mp3")

        // the same for a song that never got into the library, imported once more
        try fm.createDirectory(at: files.appendingPathComponent("Bea/Two"), withIntermediateDirectories: true)
        try Data("same".utf8).write(to: files.appendingPathComponent("Bea/Two/Again.mp3"))
        let b = try song("Again", "Bea", "Two", bytes: "same", in: s)
        s.shelve()
        XCTAssertEqual(path(b, s), "Bea/Two/Again.mp3"); XCTAssertEqual(tree().count, 2)
        // a file of the user with that name is not touched
        try Data("mine".utf8).write(to: files.appendingPathComponent("Bea/Two/Else.mp3"))
        let c = try song("Else", "Bea", "Two", bytes: "song", in: s)
        s.shelve()
        XCTAssertEqual(path(c, s), "Bea/Two/Else (2).mp3")
        XCTAssertEqual(try Data(contentsOf: files.appendingPathComponent("Bea/Two/Else.mp3")), Data("mine".utf8))
    }

    func testMovedInFiles() throws {
        let s = try open()
        let a = try song("Hit", "Ann", "One", in: s), b = try song("Hey", "Ann", "One", in: s)
        s.update(b) { $0.contentHash = try? FileIdentity.quickHash(s.fileURL(for: $0)) }
        s.shelve()
        try fm.moveItem(at: files.appendingPathComponent("Ann"), to: files.appendingPathComponent("My Ann"))
        try fm.moveItem(at: files.appendingPathComponent("My Ann/One/Hey.mp3"), to: files.appendingPathComponent("other.mp3"))
        XCTAssertEqual(s.findMoved(), 2)
        XCTAssertTrue(s.isAvailable(s.track(a)!)); XCTAssertTrue(s.isAvailable(s.track(b)!))
        XCTAssertEqual(s.shelve(), 2)
        XCTAssertEqual(tree(), ["Ann/One/Hey.mp3", "Ann/One/Hit.mp3"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: files.path), ["Ann"])
    }

    func testBackupHasNoFoldersInNames() throws {
        let s = try open()
        let a = try song("Hit", "Ann", "One", in: s), b = try song("Hey", "Ann", "One", in: s)
        s.shelve()
        let zip = dir.appendingPathComponent("b.zip"), bytes = try Data(contentsOf: s.fileURL(for: s.track(a)!))
        let m = try LibraryBackup.export(snapshot: s.snapshot, history: [], music: s.places, artworkDirectory: s.artworkDirectory, includeAudio: true, appVersion: "1", to: zip)
        XCTAssertEqual(Set(m.files.filter { $0.kind == "audio" }.map(\.path)), ["audio/\(a.uuidString).mp3", "audio/\(b.uuidString).mp3"])
        let backup = try LibraryBackup.inspect(zip)
        XCTAssertEqual(backup.audioTrackIds, [a, b])
        func exists(_ n: String) -> Bool { fm.fileExists(atPath: s.places.url(n).path) }

        // one song lost its file: only that one comes from the backup, the other keeps its place
        try fm.removeItem(at: s.fileURL(for: s.track(a)!))
        for mode in [LibraryBackup.Mode.merge, .replace] {
            let p = LibraryBackup.plan(current: s.snapshot, currentHistory: [], backup: backup, mode: mode, restoreSettings: false, musicFileExists: exists)
            XCTAssertEqual(p.audioToRestore, ["\(a.uuidString).mp3"], mode.rawValue)
            XCTAssertEqual(p.snapshot.tracks.first { $0.id == b }?.fileName, "Ann/One/Hey.mp3", mode.rawValue)
            let staging = dir.appendingPathComponent("staging")
            try LibraryBackup.stage(zip, plan: p, manifest: backup.manifest, staging: staging)
            XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("Music/\(a.uuidString).mp3")), bytes)
            if mode == .replace {
                try fm.moveItem(at: staging.appendingPathComponent("Music/\(a.uuidString).mp3"), to: s.musicDirectory.appendingPathComponent("\(a.uuidString).mp3"))
                s.replaceSnapshot(p.snapshot)
                XCTAssertEqual(s.shelve(), 1)
                XCTAssertEqual(tree(), ["Ann/One/Hey.mp3", "Ann/One/Hit.mp3"])
            }
        }
    }

    func testANameInABackupCannotLeaveItsFolder() {
        var t = Track(fileName: "../../library.json", title: "x", artist: nil, album: nil, durationMs: 1, format: "MP3", sampleRate: 1, channels: 1, fileSize: 1)
        XCTAssertEqual(LibraryBackup.flat(t), "\(t.id.uuidString).json")
        t.fileName = Track.placeholderPrefix + "x"; XCTAssertTrue(t.isPlaceholder)
        t.fileName = "unavailable-band/One/x.mp3"; XCTAssertFalse(t.isPlaceholder)
    }
}
