import XCTest
@testable import SeemlessCore

final class FileTagsTests: XCTestCase {
    private func file(_ b: [UInt8], _ name: String = "x.mp3") throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + name)
        try Data(b).write(to: u); addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }
    private func be(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] }
    private func le(_ n: Int) -> [UInt8] { be(n).reversed() }
    private func safe(_ n: Int) -> [UInt8] { [UInt8(n >> 21 & 127), UInt8(n >> 14 & 127), UInt8(n >> 7 & 127), UInt8(n & 127)] }
    private func id3(_ v: Int, _ frames: [(String, [UInt8])]) -> [UInt8] {
        var b: [UInt8] = []
        for (id, f) in frames {
            b += Array(id.utf8)
            b += v == 2 ? Array(be(f.count).dropFirst()) : (v == 4 ? safe(f.count) : be(f.count)) + [0, 0]
            b += f
        }
        return Array("ID3".utf8) + [UInt8(v), 0, 0] + safe(b.count + 20) + b + [UInt8](repeating: 0, count: 20)
    }
    private func u8(_ s: String) -> [UInt8] { [3] + Array(s.utf8) }
    private func u16(_ s: String) -> [UInt8] { [1] + s.components(separatedBy: "\0").map { [0xFF, 0xFE] + $0.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] } }.joined(separator: [0, 0]) }

    func testID3v24KeepsTheOriginalDateApart() throws {
        let t = try XCTUnwrap(FileTags.read(url: file(id3(4, [("TIT2", u8("Time")), ("TPE1", u8("Pink Floyd")), ("TPE2", u8("Pink Floyd")), ("TRCK", u8("4/10")), ("TPOS", u8("1/2")),
            ("TCON", u8("Progressive Rock\0(17)\0 52")), ("TDRC", u8("2011-09-26")), ("TDOR", u8("1973-03-01")), ("TCOM", u8("Mason"))]) + [0xFF, 0xFB, 0, 0])))
        XCTAssertEqual(t.trackNumber, 4); XCTAssertEqual(t.trackTotal, 10); XCTAssertEqual(t.discNumber, 1); XCTAssertEqual(t.discTotal, 2)
        XCTAssertEqual(t.genres, ["Progressive Rock", "Rock", "Electronic"]); XCTAssertEqual(t.genre, "Progressive Rock")
        XCTAssertEqual(t.dates, SongDates(original: "1973-03-01", release: "2011-09-26")); XCTAssertEqual(t.year, 2011)
        XCTAssertTrue(t.dates.isLaterEdition); XCTAssertEqual(t.dates.originalYear, 1973); XCTAssertEqual(t.composer, "Mason"); XCTAssertEqual(t.albumArtist, "Pink Floyd")
    }
    func testID3v23AndItsWordyFrames() throws {
        let t = try XCTUnwrap(FileTags.read(url: file(id3(3, [("TIT2", u16("Café")), ("TRCK", [0] + Array("07".utf8)), ("TYER", u16("1999")), ("TDAT", u16("2403")), ("TORY", u16("1987")),
            ("TXXX", u16("originaldate\01987-08-31")), ("TXXX", u16("REMASTER DATE\02001")), ("TCON", u16("(17)Indie Rock"))]))))
        XCTAssertEqual(t.title, "Café"); XCTAssertEqual(t.trackNumber, 7); XCTAssertNil(t.trackTotal)
        XCTAssertEqual(t.dates, SongDates(original: "1987-08-31", release: "1999-03-24", reissue: "2001")); XCTAssertEqual(t.genres, ["Indie Rock"])
    }
    func testID3v22RecordingTimeAndV1() throws {
        let t = try XCTUnwrap(FileTags.read(url: file(id3(2, [("TT2", [0] + Array("Old".utf8)), ("TRK", [0] + Array("3/9".utf8)), ("TCO", [0] + Array("(8)".utf8)), ("TYE", [0] + Array("1959".utf8))]))))
        XCTAssertEqual(t.trackNumber, 3); XCTAssertEqual(t.genres, ["Jazz"]); XCTAssertEqual(t.dates.release, "1959")
        let r = try XCTUnwrap(FileTags.read(url: file(id3(4, [("TDRC", u8("1970")), ("TDRL", u8("1995-05"))]))))
        XCTAssertEqual(r.dates, SongDates(release: "1995-05", recorded: "1970")); XCTAssertNil(r.dates.original, "a recording date is not guessed to be the original release")
        var v1 = [UInt8](repeating: 0, count: 128)
        v1.replaceSubrange(0..<3, with: Array("TAG".utf8)); v1.replaceSubrange(3..<7, with: Array("Song".utf8)); v1.replaceSubrange(93..<97, with: Array("1984".utf8)); v1[126] = 5; v1[127] = 17
        let o = try XCTUnwrap(FileTags.read(url: file([0xFF, 0xFB, 0x90, 0] + [UInt8](repeating: 0, count: 300) + v1)))
        XCTAssertEqual(o.title, "Song"); XCTAssertEqual(o.trackNumber, 5); XCTAssertEqual(o.genres, ["Rock"]); XCTAssertEqual(o.year, 1984)
    }
    func testDamagedTagsDoNotCrash() throws {
        let good = id3(4, [("TIT2", u8("Time")), ("TRCK", u8("4/10")), ("TXXX", u16("a\0b"))])
        for n in stride(from: 0, to: good.count, by: 3) { _ = FileTags.read(url: try file(Array(good.prefix(n)))) }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 { var b = good; for _ in 0..<4 { b[Int.random(in: 3..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }; _ = FileTags.read(url: try file(b)) }
        let m = mp4()
        for _ in 0..<300 { var b = m; for _ in 0..<3 { b[Int.random(in: 8..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }; _ = FileTags.read(url: try file(b)) }
    }

    private func atom(_ id: String, _ b: [UInt8]) -> [UInt8] { be(b.count + 8) + id.unicodeScalars.map { UInt8($0.value) } + b }
    private func data(_ b: [UInt8]) -> [UInt8] { atom("data", be(1) + be(0) + b) }
    private func mp4() -> [UInt8] {
        let free = atom("----", atom("mean", be(0) + Array("com.apple.iTunes".utf8)) + atom("name", be(0) + Array("ORIGINALDATE".utf8)) + data(Array("1977-02-04".utf8)))
        let ilst = atom("ilst", atom("\u{A9}nam", data(Array("Dreams".utf8))) + atom("trkn", data([0, 0, 0, 2, 0, 11, 0, 0])) + atom("disk", data([0, 0, 0, 1, 0, 3])) +
                        atom("\u{A9}gen", data(Array("Rock".utf8)) + data(Array("Pop".utf8))) + atom("\u{A9}day", data(Array("2004-03-23T08:00:00Z".utf8))) + atom("aART", data(Array("Fleetwood Mac".utf8))) + free)
        return atom("ftyp", Array("M4A ".utf8) + be(0)) + atom("mdat", [UInt8](repeating: 7, count: 100)) + atom("moov", atom("mvhd", be(0)) + atom("udta", atom("meta", be(0) + atom("hdlr", be(0)) + ilst)))
    }
    func testMP4() throws {
        let t = try XCTUnwrap(FileTags.read(url: file(mp4(), "x.m4a")))
        XCTAssertEqual(t.title, "Dreams"); XCTAssertEqual(t.trackNumber, 2); XCTAssertEqual(t.trackTotal, 11); XCTAssertEqual(t.discNumber, 1); XCTAssertEqual(t.discTotal, 3)
        XCTAssertEqual(t.genres, ["Rock", "Pop"]); XCTAssertEqual(t.dates, SongDates(original: "1977-02-04", release: "2004-03-23")); XCTAssertEqual(t.albumArtist, "Fleetwood Mac")
    }
    func testWavChunks() throws {
        func chunk(_ id: String, _ b: [UInt8]) -> [UInt8] { Array(id.utf8) + le(b.count) + b + (b.count % 2 == 1 ? [0] : []) }
        let list = chunk("LIST", Array("INFO".utf8) + chunk("INAM", Array("Tone\0".utf8)) + chunk("ITRK", Array("6".utf8)) + chunk("IGNR", Array("Drone".utf8)))
        let body = chunk("fmt ", [UInt8](repeating: 0, count: 16)) + chunk("data", [UInt8](repeating: 1, count: 33)) + list + chunk("id3 ", id3(4, [("TDOR", u8("1980"))]))
        let t = try XCTUnwrap(FileTags.read(url: file(Array("RIFF".utf8) + le(body.count + 4) + Array("WAVE".utf8) + body, "x.wav")))
        XCTAssertEqual(t.title, "Tone"); XCTAssertEqual(t.trackNumber, 6); XCTAssertEqual(t.genres, ["Drone"]); XCTAssertEqual(t.dates.original, "1980")
    }
    func testVorbisDatesAndGenres() {
        var t = TrackTags()
        t.apply(vorbisComments: ["GENRE=Jazz", "GENRE=Fusion; Funk", "DATE=1997", "ORIGINALYEAR=1970", "ORIGINALDATE=1970-03-30", "TRACKNUMBER=02", "TRACKTOTAL=6", "DISCNUMBER=1/2", "COMPOSER=Miles"])
        XCTAssertEqual(t.genres, ["Jazz", "Fusion", "Funk"]); XCTAssertEqual(t.dates, SongDates(original: "1970-03-30", release: "1997")); XCTAssertEqual(t.trackTotal, 6); XCTAssertEqual(t.discTotal, 2)
    }
    func testDates() {
        for (a, b) in [("19730301", "1973-03-01"), ("1973/3/1", "1973-03-01"), ("1973-03", "1973-03"), ("1973-00-00", "1973"), ("1973-03-01T08:00:00Z", "1973-03-01"), ("1973", "1973")] { XCTAssertEqual(SongDates.normalize(a), b) }
        for bad in ["", "soon", "73", "0", "12-03-1973"] { XCTAssertNil(SongDates.normalize(bad), bad) }
        XCTAssertEqual(SongDates.display("1973-03-01", locale: Locale(identifier: "en_GB")), "1 March 1973")
    }

    // MARK: priority

    private func track() -> Track { Track(fileName: "a", title: "T", artist: "A", album: "L", durationMs: 1, format: "MP3", sampleRate: 44100, channels: 2, fileSize: 1, addedAt: Date(timeIntervalSince1970: 5)) }
    func testRefreshFillsOnlyWhatIsMissing() {
        var file = TrackTags(); file.trackNumber = 9; file.discNumber = 2; file.add(genres: ["Rock", "Pop"]); file.year = 1999; file.dates.original = "1990"; file.albumArtist = "AA"
        var t = track(); t.genre = "Rock"; t.trackNumber = 3
        XCTAssertEqual(TagRefresh.pending([t]), [t.id])
        XCTAssertTrue(t.fill(from: file))
        XCTAssertEqual(t.trackNumber, 3, "the library's value stays"); XCTAssertEqual(t.discNumber, 2); XCTAssertEqual(t.allGenres, ["Rock", "Pop"]); XCTAssertEqual(t.dates.originalYear, 1990)
        XCTAssertEqual(TagRefresh.pending([t]), []); XCTAssertFalse(t.fill(from: file))

        // the user emptied the genre and the track number, and typed their own original date
        var u = track(); u.genre = "Rock"; u.trackNumber = 4; u.originalTags = u.tagSnapshot; u.genre = nil; u.trackNumber = nil; u.setOriginalDate("1985")
        u.fill(from: file)
        XCTAssertNil(u.genre); XCTAssertNil(u.trackNumber); XCTAssertEqual(u.dates.original, "1985"); XCTAssertEqual(u.discNumber, 2)
        XCTAssertTrue(u.editedByUser(.genre)); XCTAssertFalse(u.editedByUser(.disc))
    }
    func testCatalogueIsOnlyAFallback() {
        var i = CatalogueItem(kind: .track, name: "T"); i.artist = "A"; i.album = "L"; i.genre = "Alternative"; i.trackNumber = 5; i.releaseDate = "2011-01-01T00:00:00Z"
        var t = track(); t.genre = "Other"
        XCTAssertTrue(t.fill(from: i)); XCTAssertEqual(t.genre, "Alternative"); XCTAssertEqual(t.provenance["genre"], "Apple iTunes catalogue"); XCTAssertEqual(t.trackNumber, 5)
        XCTAssertEqual(t.dates, SongDates(release: "2011-01-01")); XCTAssertNil(t.dates.original)
        var own = track(); own.genre = "Shoegaze"; own.album = "Best Of"
        XCTAssertFalse(own.fill(from: i), "the file's genre stays, and another album's numbers are not taken")
    }
    func testGenresSurviveEditingAndSaving() throws {
        var t = track(); t.setGenres(["Rock", "Pop"]); t.dates = SongDates(original: "1970", release: "2000"); t.trackTotal = 12
        var s = t.tagSnapshot; XCTAssertEqual(s.genre, "Rock; Pop"); s.title = "New"; t.apply(s); XCTAssertEqual(t.allGenres, ["Rock", "Pop"])
        let back = try JSONDecoder.seemless.decode(Track.self, from: JSONEncoder.seemless.encode(t)); XCTAssertEqual(back, t)
        s.genre = "Folk"; t.apply(s); XCTAssertEqual(t.allGenres, ["Folk"])
    }
    func testAlbumYearIsTheOriginalOne() {
        var a = track(), b = track(); a.id = UUID(); b.id = UUID(); a.year = 2011; b.year = 2011; a.dates.original = "1973"; b.dates.original = "1973-03-01"
        var al = LibraryIndex(tracks: [a, b]).albums.values.first!; XCTAssertEqual(al.year, 1973); XCTAssertEqual(al.editionYear, 2011)
        b.dates.original = nil; al = LibraryIndex(tracks: [a, b]).albums.values.first!; XCTAssertEqual(al.year, 2011); XCTAssertNil(al.editionYear)
    }
}
