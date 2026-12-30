import AVFoundation
import XCTest
import UIKit
import SeemlessCore
@testable import Seemless

private func fixture(_ name: String) -> URL { Bundle(for: ZipImportAppTests.self).url(forResource: name, withExtension: nil, subdirectory: "Fixtures")! }

/// Decodes a little in the middle and just before the end: a cut-off file opens fine but has no sound there.
private func playsThrough(_ url: URL) -> Bool {
    guard let src = try? Decoders.open(url) else { return false }
    defer { src.close() }
    let total = src.totalFrames, rate = Int64(max(src.sampleRate, 1))
    guard total > 0 else { return true }   // counted by decoding all of it already
    var buffer = [Float](repeating: 0, count: 1024 * max(src.channels, 1))
    for at in [total / 2, max(0, total - rate * 2)] {
        guard (try? src.seek(to: at)) != nil,
              let n = try? buffer.withUnsafeMutableBufferPointer({ try src.read(into: $0.baseAddress!, maxFrames: 1024) }), n > 0 else { return false }
    }
    return true
}

/// Songs from ZIP files, opened on the iPhone and sent from a computer.
final class ZipImportAppTests: XCTestCase {
    private var dir: URL!
    private var files: URL!
    private var lib: LibraryModel!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID())")
        files = dir.appendingPathComponent("Files/Music")
        lib = try LibraryModel(directory: dir, files: files)
    }
    override func tearDown() { lib = nil; try? FileManager.default.removeItem(at: dir) }

    private func add(_ url: URL, removeAfter: Bool = false) throws -> ArchiveImportService.Outcome {
        let exp = expectation(description: "import")
        var r: Result<ArchiveImportService.Outcome, Error>?
        lib.archives.add(url, named: url.lastPathComponent, removeAfter: removeAfter) { r = $0; exp.fulfill() }
        wait(for: [exp], timeout: 120)
        return try XCTUnwrap(r).get()
    }

    func testCompressedZipBecomesSongs() throws {
        let copy = dir.appendingPathComponent("copy.zip")
        try FileManager.default.copyItem(at: fixture("song_album.zip"), to: copy)
        let o = try add(copy, removeAfter: true)
        XCTAssertEqual(o.added, 3, "\(o.problems)")
        XCTAssertEqual(o.problems.count, 1, "the WMA file is named")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "kept, because not everything in it was added")
        XCTAssertEqual(lib.tracks.count, 3)
        for t in lib.tracks { XCTAssertTrue(lib.isAvailable(t)); XCTAssertTrue(playsThrough(lib.fileURL(t)), t.title) }
        let wav = try XCTUnwrap(lib.tracks.first { $0.format.hasPrefix("WAV") || $0.fileName.hasSuffix(".wav") })
        XCTAssertEqual(wav.title, "1 Über", "a song without tags is called what its file was")
        XCTAssertTrue(wav.hasArtwork, "cover.png beside it")
        XCTAssertNotNil(UIImage(contentsOfFile: lib.store.artworkURL(for: wav.id).path))
        XCTAssertEqual(lib.tracks.first { $0.format == "FLAC" }?.lyrics, "[00:01.00]Hello")

        let again = try add(copy)
        XCTAssertEqual(again.added, 0); XCTAssertEqual(again.known, 3)
        XCTAssertEqual(lib.tracks.count, 3, "opening it twice adds nothing twice")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: lib.store.musicDirectory.path), [], "every song is in Files, once")
        XCTAssertEqual(songFiles().count, 3)
    }

    private func songFiles() -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: files.path)) ?? []).filter { !($0 as NSString).pathExtension.isEmpty }.sorted() }

    /// Artist/Album/Title in Files, for new songs, for those of earlier versions, and through a backup.
    func testSongsAreInFiles() throws {
        // a library as earlier versions left it
        let old = dir.appendingPathComponent("old"), before = try LibraryModel(directory: old)
        let exp = expectation(description: "import")
        before.archives.add(fixture("song_album.zip"), named: "a.zip", removeAfter: false) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 120)
        let t = try XCTUnwrap(before.tracks.first { $0.format == "FLAC" })
        before.update(t.id) { $0.artist = "AC/DC"; $0.albumArtist = nil; $0.album = "Live?"; $0.title = "Groove"; $0.trackNumber = 2; $0.discNumber = nil; $0.discTotal = nil }
        before.saveNow()
        let bytes = try Data(contentsOf: before.fileURL(t))

        let now = try LibraryModel(directory: old, files: files)
        XCTAssertEqual(now.track(t.id)?.fileName, "AC-DC/Live/02 Groove.flac")
        XCTAssertEqual(try Data(contentsOf: files.appendingPathComponent("AC-DC/Live/02 Groove.flac")), bytes)
        for x in now.tracks { XCTAssertTrue(now.isAvailable(x)); XCTAssertTrue(playsThrough(now.fileURL(x)), x.fileName) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: now.store.musicDirectory.path), [])
        XCTAssertEqual(try LibraryModel(directory: old, files: files).tracks, now.tracks, "saved, and nothing moves twice")

        // renamed in Files: found again
        try FileManager.default.moveItem(at: files.appendingPathComponent("AC-DC"), to: files.appendingPathComponent("Mine"))
        let again = try LibraryModel(directory: old, files: files)
        XCTAssertTrue(again.isAvailable(try XCTUnwrap(again.track(t.id))))

        again.remove(again.tracks.map(\.id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.path), [], "no empty folders stay")
    }

    func testRefusedZipsSayWhy() throws {
        XCTAssertThrowsError(try add(fixture("song_locked.zip"))) { XCTAssertTrue($0.localizedDescription.contains("password")) }
        XCTAssertThrowsError(try add(fixture("android_export.zip")))
        let broken = dir.appendingPathComponent("broken.zip")
        try Data("not a zip at all, but long enough to look at".utf8).write(to: broken)
        XCTAssertThrowsError(try add(broken)) { XCTAssertTrue($0.localizedDescription.contains("damaged")) }
        XCTAssertTrue(lib.tracks.isEmpty)
    }

    /// The whole way over a real connection: ZIP, question how far it is, songs in the library.
    func testReceivingFromAComputer() throws {
        let r = ComputerReceiver(importer: lib.archives)
        r.start()
        defer { r.stop() }
        let ready = expectation(for: NSPredicate { _, _ in r.localPort != 0 }, evaluatedWith: nil)
        wait(for: [ready], timeout: 20)
        let base = "http://localhost:\(r.localPort)"
        func call(_ method: String, _ path: String, fromPage: Bool = true, body: Data? = nil) throws -> (Int, Data) {
            var q = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
            q.httpMethod = method
            if fromPage { q.setValue("1", forHTTPHeaderField: "X-Seemless") }
            let exp = expectation(description: path)
            var out: (Int, Data) = (0, Data())
            let done: (Data?, URLResponse?, Error?) -> Void = { d, h, _ in out = ((h as? HTTPURLResponse)?.statusCode ?? 0, d ?? Data()); exp.fulfill() }
            if let body { URLSession.shared.uploadTask(with: q, from: body, completionHandler: done).resume() } else { URLSession.shared.dataTask(with: q, completionHandler: done).resume() }
            wait(for: [exp], timeout: 60)
            return out
        }
        XCTAssertEqual(try call("GET", "/", fromPage: false).0, 200)
        XCTAssertEqual(try call("GET", "/check?name=a.zip&size=9", fromPage: false).0, 403)
        let sent = try call("PUT", "/upload?name=album.zip", body: Data(contentsOf: fixture("song_album.zip")))
        XCTAssertEqual(sent.0, 200)
        let id = try XCTUnwrap(JSONDecoder().decode([String: String].self, from: sent.1)["id"])
        var last: ReceiverConnection.Status?
        for _ in 0..<120 {
            last = try JSONDecoder().decode(ReceiverConnection.Status.self, from: call("GET", "/status?id=\(id)").1)
            if last?.state == .done || last?.state == .failed { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertEqual(last?.state, .done, last?.text ?? "")
        XCTAssertEqual(lib.tracks.count, 3)
        XCTAssertEqual(r.items.first?.name, "album.zip")
        XCTAssertFalse(r.isBusy)
        if #available(iOS 16.1, *) {
            // what the lock screen says at the end
            let shown = r.activityState()
            XCTAssertEqual(shown.step, .done); XCTAssertEqual(shown.name, "album.zip"); XCTAssertTrue(shown.detail.contains("3 songs added"), shown.detail)
        }
        r.pageClosed()
        let closed = expectation(for: NSPredicate { _, _ in r.address == nil }, evaluatedWith: nil)
        wait(for: [closed], timeout: 20)
    }

    /// The silence that keeps Seemless running while songs arrive is a file iOS can play.
    func testSilenceIsPlayable() throws {
        let p = try AVAudioPlayer(data: KeepRunning.wav)
        XCTAssertEqual(p.duration, 2, accuracy: 0.01)
    }
}
