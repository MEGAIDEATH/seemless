import XCTest
import UIKit
import SeemlessCore
@testable import Seemless

private func fixture(_ name: String) -> URL { Bundle(for: ZipImportAppTests.self).url(forResource: name, withExtension: nil, subdirectory: "Fixtures")! }

/// Songs from ZIP files, opened on the iPhone and sent from a computer.
final class ZipImportAppTests: XCTestCase {
    private var dir: URL!
    private var lib: LibraryModel!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID())")
        lib = try LibraryModel(directory: dir)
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
        for t in lib.tracks { XCTAssertTrue(lib.isAvailable(t)); XCTAssertTrue(MusicFileImporter.playsThrough(lib.fileURL(t)), t.title) }
        let wav = try XCTUnwrap(lib.tracks.first { $0.format.hasPrefix("WAV") || $0.fileName.hasSuffix(".wav") })
        XCTAssertEqual(wav.title, "1 Über", "a song without tags is called what its file was")
        XCTAssertTrue(wav.hasArtwork, "cover.png beside it")
        XCTAssertNotNil(UIImage(contentsOfFile: lib.store.artworkURL(for: wav.id).path))
        XCTAssertEqual(lib.tracks.first { $0.format == "FLAC" }?.lyrics, "[00:01.00]Hello")

        let again = try add(copy)
        XCTAssertEqual(again.added, 0); XCTAssertEqual(again.known, 3)
        XCTAssertEqual(lib.tracks.count, 3, "opening it twice adds nothing twice")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: lib.store.musicDirectory.path).count, 3)
    }

    func testRefusedZipsSayWhy() throws {
        XCTAssertThrowsError(try add(fixture("song_locked.zip"))) { XCTAssertTrue($0.localizedDescription.contains("password")) }
        XCTAssertThrowsError(try add(fixture("android_export.zip")))
        let broken = dir.appendingPathComponent("broken.zip")
        try Data("not a zip at all, but long enough to look at".utf8).write(to: broken)
        XCTAssertThrowsError(try add(broken)) { XCTAssertTrue($0.localizedDescription.contains("damaged")) }
        XCTAssertTrue(lib.tracks.isEmpty)
    }

    /// The whole way over a real connection: code, ZIP, question how far it is, songs in the library.
    func testReceivingFromAComputer() throws {
        let r = ComputerReceiver(importer: lib.archives)
        r.start()
        defer { r.stop() }
        let ready = expectation(for: NSPredicate { _, _ in r.localPort != 0 }, evaluatedWith: nil)
        wait(for: [ready], timeout: 20)
        let base = "http://localhost:\(r.localPort)"
        func call(_ method: String, _ path: String, code: String?, body: Data? = nil) throws -> (Int, Data) {
            var q = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
            q.httpMethod = method
            if let code { q.setValue(code, forHTTPHeaderField: "X-Seemless-Code") }
            let exp = expectation(description: path)
            var out: (Int, Data) = (0, Data())
            let done: (Data?, URLResponse?, Error?) -> Void = { d, h, _ in out = ((h as? HTTPURLResponse)?.statusCode ?? 0, d ?? Data()); exp.fulfill() }
            if let body { URLSession.shared.uploadTask(with: q, from: body, completionHandler: done).resume() } else { URLSession.shared.dataTask(with: q, completionHandler: done).resume() }
            wait(for: [exp], timeout: 60)
            return out
        }
        XCTAssertEqual(try call("GET", "/", code: nil).0, 200)
        XCTAssertEqual(try call("POST", "/hello", code: r.code == "000000" ? "000001" : "000000").0, 403)
        XCTAssertEqual(try call("POST", "/hello", code: r.code).0, 200)
        let sent = try call("PUT", "/upload?name=album.zip", code: r.code, body: Data(contentsOf: fixture("song_album.zip")))
        XCTAssertEqual(sent.0, 200)
        let id = try XCTUnwrap(JSONDecoder().decode([String: String].self, from: sent.1)["id"])
        var last: ReceiverConnection.Status?
        for _ in 0..<120 {
            last = try JSONDecoder().decode(ReceiverConnection.Status.self, from: call("GET", "/status?id=\(id)", code: r.code).1)
            if last?.state == .done || last?.state == .failed { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertEqual(last?.state, .done, last?.text ?? "")
        XCTAssertEqual(lib.tracks.count, 3)
        XCTAssertEqual(r.items.first?.name, "album.zip")
    }
}
