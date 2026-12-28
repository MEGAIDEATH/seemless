import XCTest
@testable import SeemlessCore

final class MP4Tests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func fixture(_ n: String) -> URL { Bundle.module.url(forResource: n, withExtension: "m4a", subdirectory: "Fixtures")! }
    private func boxes(_ u: URL) throws -> [MP4Boxes.Box] { let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }; return try MP4Boxes.topLevel(h) }

    /// Every piece of audio, found through the file's own tables.
    private func chunks(_ u: URL) throws -> [Data] {
        let d = try Data(contentsOf: u), b = [UInt8](d), h = try FileHandle(forReadingFrom: u); defer { try? h.close() }
        let m = try MP4Boxes.topLevel(h).first { $0.id == "moov" }!
        func find(_ id: String, _ r: Range<Int>) -> Range<Int> { MP4Boxes.children(b, r).first { $0.id == id }!.body }
        let stbl = find("stbl", find("minf", find("mdia", find("trak", m.start + 8..<m.start + m.size))))
        let co = find("stco", stbl)
        return (0..<MP4Boxes.be(b, co.lowerBound + 4, 4)).map { n in let at = MP4Boxes.be(b, co.lowerBound + 8 + n * 4, 4); return d.subdata(in: at..<min(at + 64, d.count)) }
    }
    /// The same file with its index in front of the audio, as streaming servers prefer it.
    private func indexFirst(_ u: URL) throws -> URL {
        let d = try Data(contentsOf: u), t = try boxes(u)
        func part(_ id: String) -> Data { let x = t.first { $0.id == id }!; return d.subdata(in: x.start..<x.start + x.size) }
        let mdat = t.first { $0.id == "mdat" }!, moov = part("moov"), ftyp = part("ftyp")
        var m = [UInt8](moov)
        // where the audio goes, seen from where it was
        func shift(_ r: Range<Int>) {
            for c in MP4Boxes.children(m, r) {
                if ["trak", "mdia", "minf", "stbl"].contains(c.id) { shift(c.body) }
                if c.id == "stco" { for i in 0..<MP4Boxes.be(m, c.body.lowerBound + 4, 4) { let p = c.body.lowerBound + 8 + i * 4; m.replaceSubrange(p..<p + 4, with: MP4Boxes.number(MP4Boxes.be(m, p, 4) - mdat.start + ftyp.count + moov.count, 4)) } }
            }
        }
        shift(8..<m.count)
        let out = dir.appendingPathComponent("front.m4a")
        try (ftyp + Data(m) + part("mdat")).write(to: out)
        return out
    }

    func testWhatAFileReallyContains() throws {
        let a = try XCTUnwrap(MP4AudioInfo.read(fixture("groove_aac")))
        XCTAssertEqual(a.codec, .aacLC); XCTAssertEqual(a.sampleRate, 22_050); XCTAssertEqual(a.channels, 2)
        XCTAssertEqual(Double(a.durationMs), 32_000, accuracy: 150); XCTAssertEqual(Double(a.bitrate), 150_000, accuracy: 30_000)
        XCTAssertEqual(try MP4AudioInfo.read(fixture("groove_alac"))?.codec, .alac)
        let mp3 = Bundle.module.url(forResource: "tagged", withExtension: "mp3", subdirectory: "Fixtures")!
        XCTAssertThrowsError(try MP4AudioInfo.read(mp3)) { XCTAssertEqual($0 as? MP4Error, .notMP4) }
        // the same file with the name of an encrypted entry
        var d = try Data(contentsOf: fixture("groove_aac"))
        let r = try XCTUnwrap(d.range(of: Data("mp4a".utf8), options: .backwards))
        d.replaceSubrange(r, with: Data("drms".utf8))
        let u = dir.appendingPathComponent("p.m4a"); try d.write(to: u)
        XCTAssertEqual(try MP4AudioInfo.read(u)?.codec, .protected)
        try d.prefix(d.count / 2).write(to: u)
        XCTAssertThrowsError(try MP4AudioInfo.read(u))
    }

    private func tagged() -> Track {
        var t = Track(fileName: "a", title: "Blau ☁︎", artist: "Ada feat. Ben", album: "First", albumArtist: "Ada", genre: "Pop", trackNumber: 3, discNumber: 1, durationMs: 1, format: "AAC", sampleRate: 1, channels: 2, fileSize: 1)
        t.trackTotal = 12; t.discTotal = 2; t.moreGenres = ["Rock"]; t.dates = SongDates(original: "1973-02-10", release: "2011-09-26"); t.composer = "Ben"
        var i = CatalogueItem(kind: .track, name: "x"); i.trackId = 1_440_857_781; i.albumId = 6_440_857_000; i.artistId = 5; i.explicit = true; i.copyright = "℗ 2011 Ada"
        var k = SongCredits(source: "MusicBrainz"); k.isrcs = ["GBAAA0000001"]; k.label = "Ada Records"; k.upc = "5012345678900"; k.artists = ["Ada", "Ben"]; k.producers = ["Pia"]
        t.catalogue = CatalogueInfo(i); t.catalogue?.credits = k
        return t
    }

    func testTagsAreWrittenAndTheAudioStaysTheSame() throws {
        let cover = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 7, count: 70_000))
        for source in [fixture("groove_aac"), try indexFirst(fixture("groove_aac")), fixture("groove_alac")] {
            let out = dir.appendingPathComponent("out.m4a"), before = try MP4AudioInfo.read(source)
            try MP4TagWriter.write(MP4Tags(tagged(), artwork: cover), from: source, to: out)
            XCTAssertEqual(try MP4AudioInfo.read(out), before)
            XCTAssertEqual(try chunks(out), try chunks(source), "the tables still lead to the audio")
            let t = try XCTUnwrap(FileTags.read(url: out))
            XCTAssertEqual([t.title, t.artist, t.album, t.albumArtist, t.composer], ["Blau ☁︎", "Ada feat. Ben", "First", "Ada", "Ben"])
            XCTAssertEqual([t.trackNumber, t.trackTotal, t.discNumber, t.discTotal], [3, 12, 1, 2]); XCTAssertEqual(t.genre, "Pop")
            XCTAssertEqual(t.dates.original, "1973-02-10"); XCTAssertEqual(t.dates.release, "2011-09-26")
            let d = try Data(contentsOf: out)
            for s in ["ISRC", "GBAAA0000001", "Ada Records", "5012345678900", "Pia", "℗ 2011 Ada"] { XCTAssertNotNil(d.range(of: Data(s.utf8)), s) }
            XCTAssertNotNil(d.range(of: cover))
            // once more: nothing is doubled
            let again = dir.appendingPathComponent("again.m4a")
            try MP4TagWriter.write(MP4Tags(tagged(), artwork: cover), from: out, to: again)
            XCTAssertEqual(try Data(contentsOf: again).count, d.count)
        }
    }
    func testOtherTagsAreKept() throws {
        var first = MP4Tags(); first.named("iTunSMPB", " 00000000 00000840 000001CA 00000000001587F6"); first.text("\u{A9}cmt", "mine"); first.text("\u{A9}nam", "the old title")
        let a = dir.appendingPathComponent("a.m4a"), b = dir.appendingPathComponent("b.m4a")
        try MP4TagWriter.write(first, from: fixture("groove_aac"), to: a)
        var next = MP4Tags(); next.text("\u{A9}nam", "new")
        try MP4TagWriter.write(next, from: a, to: b)
        let d = try Data(contentsOf: b)
        XCTAssertNotNil(d.range(of: Data("00000840".utf8))); XCTAssertNotNil(d.range(of: Data("mine".utf8))); XCTAssertNil(d.range(of: Data("the old title".utf8)))
        XCTAssertEqual(FileTags.read(url: b)?.title, "new")
    }
    func testFilesThatCannotBeWrittenAreRefused() throws {
        let u = dir.appendingPathComponent("f.m4a"), out = dir.appendingPathComponent("o.m4a")
        try (try Data(contentsOf: fixture("groove_aac")) + Data(MP4Boxes.box("moof", [1, 2, 3, 4]))).write(to: u)
        XCTAssertThrowsError(try MP4TagWriter.write(MP4Tags(tagged()), from: u, to: out)) { XCTAssertEqual($0 as? MP4Error, .fragmented) }
        try Data("<html>not music at all</html>".utf8).write(to: u)
        XCTAssertThrowsError(try MP4TagWriter.write(MP4Tags(tagged()), from: u, to: out)) { XCTAssertEqual($0 as? MP4Error, .notMP4) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }
}
