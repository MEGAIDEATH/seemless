import XCTest
@testable import SeemlessCore

/// ZIP files with songs as other programs make them. `song_*.zip` were made by scripts/make_song_zips.py.
final class SongArchiveTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("song-archive-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func fixture(_ n: String) throws -> URL { try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(n)", withExtension: nil)) }
    private func open(_ u: URL) throws -> (StreamingZip.Reader, SongArchive) { let z = try StreamingZip.Reader(url: u, foreign: true); return (z, SongArchive(z)) }
    private func zip(_ entries: [(name: String, data: Data)]) throws -> URL {
        let u = dir.appendingPathComponent("\(UUID()).zip")
        try ZipArchive.write(entries).write(to: u)
        return u
    }

    func testCompressedAlbumWithCoverLyricsAndLeftovers() throws {
        let (z, a) = try open(fixture("song_album.zip"))
        XCTAssertEqual(a.kind, .songs)
        XCTAssertEqual(a.songs.map(\.fileName), ["1 Über.wav", "2 Groove.flac", "10 Tagged.mp3"], "numbers in order, macOS leftovers gone")
        XCTAssertEqual(a.unplayable, ["old.wma"])
        XCTAssertFalse(a.isLocked)
        XCTAssertEqual(a.songs[0].entry.method, 8)
        XCTAssertEqual(a.songs.compactMap(\.cover?.name).count, 3, "the disc folder finds the album's cover")
        XCTAssertNil(a.songs[0].lyrics)
        XCTAssertEqual(String(decoding: try z.unpackedData(XCTUnwrap(a.songs[1].lyrics), limit: 1000), as: UTF8.self), "[00:01.00]Hello")
        for (s, f) in Swift.zip([a.songs[0], a.songs[1], a.songs[2]], ["groove.wav", "groove.flac", "tagged.mp3"]) {
            let out = dir.appendingPathComponent(f)
            try z.unpack(s.entry, to: out)
            XCTAssertEqual(try Data(contentsOf: out), try Data(contentsOf: fixture(f)), f)
        }
    }

    func testOldWindowsNames() throws {
        let (_, a) = try open(fixture("song_cp437.zip"))
        XCTAssertEqual(a.songs.map(\.fileName), ["Café.mp3"], "backslash folder, old PC characters")
        XCTAssertEqual(ZipNames.decode((128...255).map { UInt8($0) }[...], utf8: false).count, 128)
    }

    func testPasswordIsNoticed() throws {
        let (z, a) = try open(fixture("song_locked.zip"))
        XCTAssertTrue(a.isLocked)
        XCTAssertThrowsError(try z.unpack(a.songs[0].entry, to: dir.appendingPathComponent("x")))
    }

    func testDamageIsFound() throws {
        var d = try Data(contentsOf: fixture("song_album.zip"))
        let (z, a) = try open(fixture("song_album.zip"))
        let e = a.songs[0].entry
        _ = z
        d[Int(e.localHeaderOffset) + 30 + 200 + Int(e.packedSize / 2)] ^= 0x55
        let u = dir.appendingPathComponent("bad.zip")
        try d.write(to: u)
        let (y, b) = try open(u)
        XCTAssertThrowsError(try y.unpack(b.songs[0].entry, to: dir.appendingPathComponent("x")))
        XCTAssertNoThrow(try y.unpack(b.songs[1].entry, to: dir.appendingPathComponent("y")), "the others still work")
        try Data(d.prefix(d.count / 2)).write(to: u)
        XCTAssertThrowsError(try open(u))
    }

    func testAnEntryLargerThanItSaysIsStopped() throws {
        var d = try Data(contentsOf: fixture("song_album.zip"))
        let name = Data("Album/CD 1/2 Groove.flac".utf8)
        // the central record comes last: its size field is made small
        let at = try XCTUnwrap(d.range(of: name, options: .backwards)).lowerBound - 46 + 24
        d.replaceSubrange(at..<(at + 4), with: [10, 0, 0, 0])
        let u = dir.appendingPathComponent("bomb.zip")
        try d.write(to: u)
        let (z, a) = try open(u)
        let out = dir.appendingPathComponent("x")
        XCTAssertThrowsError(try z.unpack(XCTUnwrap(a.songs.first { $0.fileName == "2 Groove.flac" }).entry, to: out))
        XCTAssertLessThanOrEqual(try Data(contentsOf: out).count, 10)
    }

    func testUnsafeNamesAreLeftOut() throws {
        let u = try zip([("../evil.mp3", Data([1])), ("/root.mp3", Data([1])), ("ok.mp3", Data([1])), (".hidden.mp3", Data([1])), ("a\\..\\b.mp3", Data([1]))])
        XCTAssertEqual(try open(u).1.songs.map(\.fileName), ["ok.mp3"])
        XCTAssertThrowsError(try StreamingZip.Reader(url: u), "Seemless's own files stay strict")
    }

    func testWhatAZipIs() throws {
        func kind(_ e: [(String, String)]) throws -> SongArchive.Kind { try open(zip(e.map { ($0.0, Data($0.1.utf8)) })).1.kind }
        XCTAssertEqual(try kind([("manifest.json", #"{"format":"seemless-backup"}"#), ("audio/a.mp3", "x")]), .backup)
        XCTAssertEqual(try kind([("manifest.json", #"{"name":"a website"}"#), ("a.mp3", "x")]), .songs)
        XCTAssertEqual(try kind([("seemless-loops.json", "{}")]), .loops)
        XCTAssertEqual(try kind([("share.json", "{}"), ("audio/a.mp3", "x")]), .shared)
        XCTAssertEqual(try kind([("readme.txt", "x")]), .nothing)
        XCTAssertTrue(try open(zip([("a.opus", Data([1])), ("b.wma", Data([1]))])).1.nothingReason.contains("OPUS, WMA"))
        XCTAssertTrue(try open(zip([("a.zip", Data([1]))])).1.nothingReason.contains("other ZIP"))
    }

    func testBadZip64RecordDoesNotCrash() throws {
        var d = ZipArchive.write([("a.mp3", Data([1, 2, 3]))])
        // sizes say "see the ZIP64 record", and the record is two bytes long
        let c = try XCTUnwrap(d.range(of: Data([0x50, 0x4B, 1, 2]))).lowerBound
        d.replaceSubrange((c + 20)..<(c + 28), with: [UInt8](repeating: 0xFF, count: 8))
        d.replaceSubrange((c + 30)..<(c + 32), with: [6, 0])
        d.insert(contentsOf: [1, 0, 2, 0, 9, 9], at: c + 46 + 5)
        let e = try XCTUnwrap(d.range(of: Data([0x50, 0x4B, 5, 6]))).lowerBound
        d[e + 12] += 6
        let u = dir.appendingPathComponent("z.zip")
        try d.write(to: u)
        XCTAssertThrowsError(try StreamingZip.Reader(url: u, foreign: true))
    }
}

final class ReceiverTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("receiver-\(UUID())") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func connection(free: Int64 = 1 << 40) -> ReceiverConnection { ReceiverConnection(folder: dir, freeSpace: { free }) }
    private func ask(_ s: String, free: Int64 = 1 << 40) -> String {
        guard case .answer(let d) = connection(free: free).receive(Data(s.utf8)) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    private func leftovers() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).count }

    func testFileArrivesInPieces() throws {
        let c = connection(), body = Data((0..<5000).map { UInt8($0 & 0xFF) })
        let all = Data("PUT /upload?name=..%2FM%C3%BC%20%26.zip HTTP/1.1\r\nHost: 192.168.1.7:8080\r\nX-Seemless: 1\r\nContent-Length: 5000\r\n\r\n".utf8) + body
        var last = ReceiverConnection.Step.more
        for i in stride(from: 0, to: all.count, by: 77) {
            XCTAssertEqual(last, .more)
            last = c.receive(all.subdata(in: i..<min(i + 77, all.count)))
        }
        guard case .file(let f) = last else { return XCTFail("\(last)") }
        XCTAssertEqual(f.name, "Mü &.zip")
        XCTAssertEqual(f.url.deletingLastPathComponent().lastPathComponent, dir.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: f.url), body)
    }

    func testOnlyItsOwnPageCanSend() {
        XCTAssertTrue(ask("GET / HTTP/1.1\r\n\r\n").contains("Drop a ZIP with songs here"))
        func check(_ fields: String) -> String { String(ask("GET /check?name=a.zip&size=9 HTTP/1.1\r\n\(fields)\r\n\r\n").prefix(12)) }
        XCTAssertEqual(check("Host: 192.168.1.7:8080\r\nX-Seemless: 1"), "HTTP/1.1 200")
        XCTAssertEqual(check("Host: localhost:8090\r\nX-Seemless: 1"), "HTTP/1.1 200")
        XCTAssertEqual(check("Host: 192.168.1.7:8080"), "HTTP/1.1 403", "a form or picture of another website")
        XCTAssertEqual(check("Host: evil.example:8080\r\nX-Seemless: 1"), "HTTP/1.1 403", "a website whose name points here")
        XCTAssertEqual(check("X-Seemless: 1"), "HTTP/1.1 403")
        let question = ask("OPTIONS /upload HTTP/1.1\r\nHost: 192.168.1.7:8080\r\nAccess-Control-Request-Headers: x-seemless\r\n\r\n")
        XCTAssertTrue(question.hasPrefix("HTTP/1.1 403")); XCTAssertFalse(question.contains("Access-Control-Allow"), "browsers then refuse to send")
        XCTAssertEqual(leftovers(), 0)
    }

    func testRefusals() {
        func put(_ name: String, _ length: String, free: Int64 = 1 << 40) -> String { String(ask("PUT /upload?name=\(name) HTTP/1.1\r\nHost: 192.168.1.7:8080\r\nX-Seemless: 1\r\n\(length)\r\n\r\n", free: free).prefix(12)) }
        XCTAssertEqual(put("a.exe", "Content-Length: 3"), "HTTP/1.1 415")
        XCTAssertEqual(put("a.mp3", "Transfer-Encoding: chunked"), "HTTP/1.1 411")
        XCTAssertEqual(put("a.mp3", "Content-Length: -5"), "HTTP/1.1 411")
        XCTAssertEqual(put("a.zip", "Content-Length: 9223372036854775807"), "HTTP/1.1 507")
        XCTAssertEqual(put("a.mp3", "Content-Length: 1000", free: 100), "HTTP/1.1 507")
        XCTAssertTrue(ask("GET /check?name=a.zip&size=0 HTTP/1.1\r\nHost: 192.168.1.7:8080\r\nX-Seemless: 1\r\n\r\n").contains("empty"))
        XCTAssertTrue(ask("GET /check?name=a.zip&size=9 HTTP/1.1\r\nHost: 192.168.1.7:8080\r\nX-Seemless: 1\r\n\r\n").hasPrefix("HTTP/1.1 200"))
        XCTAssertTrue(ask(String(repeating: "x", count: 40_000)).hasPrefix("HTTP/1.1 431"))
        XCTAssertTrue(ask("GET /../etc HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 404"))
        XCTAssertEqual(leftovers(), 0)
    }

    func testABrokenConnectionLeavesNothing() {
        let c = connection()
        XCTAssertEqual(c.receive(Data("PUT /upload?name=a.mp3 HTTP/1.1\r\nHost: 192.168.1.7:8080\r\nX-Seemless: 1\r\nContent-Length: 10\r\n\r\nabc".utf8)), .more)
        XCTAssertEqual(c.arriving, "a.mp3"); XCTAssertEqual(c.received, 3); XCTAssertEqual(leftovers(), 1)
        c.abandon()
        XCTAssertEqual(leftovers(), 0)
    }
}
