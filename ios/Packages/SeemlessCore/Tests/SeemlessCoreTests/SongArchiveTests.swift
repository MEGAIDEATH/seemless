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
    private func connection(_ g: ReceiverGate, free: Int64 = 1 << 40) -> ReceiverConnection { ReceiverConnection(gate: g, folder: dir, freeSpace: { free }) }
    private func ask(_ g: ReceiverGate, _ s: String, free: Int64 = 1 << 40) -> String {
        guard case .answer(let d) = connection(g, free: free).receive(Data(s.utf8)) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    private func leftovers() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).count }

    func testFileArrivesInPieces() throws {
        let g = ReceiverGate(code: "123456"), c = connection(g), body = Data((0..<5000).map { UInt8($0 & 0xFF) })
        let all = Data("PUT /upload?name=..%2FM%C3%BC%20%26.zip HTTP/1.1\r\nHost: x\r\nX-Seemless-Code: 123456\r\nContent-Length: 5000\r\n\r\n".utf8) + body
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

    func testTheCodeIsNeeded() {
        let g = ReceiverGate(code: "123456")
        XCTAssertTrue(ask(g, "GET / HTTP/1.1\r\n\r\n").contains("Send music to Seemless"))
        XCTAssertTrue(ask(g, "PUT /upload?name=a.mp3 HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc").hasPrefix("HTTP/1.1 403"))
        XCTAssertTrue(ask(g, "GET /status?id=1 HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 403"))
        XCTAssertEqual(g.wrongTries, 0, "no code is not a guess")
        XCTAssertTrue(ask(g, "POST /hello HTTP/1.1\r\nX-Seemless-Code: 123456\r\n\r\n").hasPrefix("HTTP/1.1 200"))
        for _ in 0..<10 { _ = ask(g, "POST /hello HTTP/1.1\r\nX-Seemless-Code: 000000\r\n\r\n") }
        XCTAssertTrue(ask(g, "POST /hello HTTP/1.1\r\nX-Seemless-Code: 123456\r\n\r\n").hasPrefix("HTTP/1.1 423"), "guessing ends it")
        XCTAssertEqual(leftovers(), 0)
    }

    func testRefusals() {
        let g = ReceiverGate(code: "123456")
        func put(_ name: String, _ length: String, free: Int64 = 1 << 40) -> String { String(ask(g, "PUT /upload?name=\(name) HTTP/1.1\r\nX-Seemless-Code: 123456\r\n\(length)\r\n\r\n", free: free).prefix(12)) }
        XCTAssertEqual(put("a.exe", "Content-Length: 3"), "HTTP/1.1 415")
        XCTAssertEqual(put("a.mp3", "Transfer-Encoding: chunked"), "HTTP/1.1 411")
        XCTAssertEqual(put("a.mp3", "Content-Length: -5"), "HTTP/1.1 411")
        XCTAssertEqual(put("a.zip", "Content-Length: 9223372036854775807"), "HTTP/1.1 507")
        XCTAssertEqual(put("a.mp3", "Content-Length: 1000", free: 100), "HTTP/1.1 507")
        XCTAssertTrue(ask(g, "GET /check?name=a.zip&size=0 HTTP/1.1\r\nX-Seemless-Code: 123456\r\n\r\n").contains("empty"))
        XCTAssertTrue(ask(g, "GET /check?name=a.zip&size=9 HTTP/1.1\r\nX-Seemless-Code: 123456\r\n\r\n").hasPrefix("HTTP/1.1 200"))
        XCTAssertTrue(ask(g, String(repeating: "x", count: 40_000)).hasPrefix("HTTP/1.1 431"))
        XCTAssertTrue(ask(g, "GET /../etc HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 404"))
        XCTAssertEqual(leftovers(), 0)
    }

    func testABrokenConnectionLeavesNothing() {
        let c = connection(ReceiverGate(code: "123456"))
        XCTAssertEqual(c.receive(Data("PUT /upload?name=a.mp3 HTTP/1.1\r\nX-Seemless-Code: 123456\r\nContent-Length: 10\r\n\r\nabc".utf8)), .more)
        XCTAssertEqual(c.arriving, "a.mp3"); XCTAssertEqual(c.received, 3); XCTAssertEqual(leftovers(), 1)
        c.abandon()
        XCTAssertEqual(leftovers(), 0)
    }
}
