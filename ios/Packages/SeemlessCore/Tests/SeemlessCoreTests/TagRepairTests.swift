import XCTest
@testable import SeemlessCore

final class TagRepairTests: XCTestCase {
    private func track(_ title: String, _ artist: String?, _ album: String? = nil, ms: Int64 = 200_000) -> Track {
        Track(fileName: title, title: title, artist: artist, album: album, durationMs: ms, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1)
    }
    private func song(_ id: Int, _ name: String, _ artist: String, _ album: String, ms: Int64 = 201_000, by: String? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: name); i.trackId = id; i.artist = artist; i.album = album; i.albumId = id * 10; i.albumArtist = by; i.durationMs = ms
        i.trackNumber = 3; i.discNumber = 1; i.trackCount = 12; i.genre = "Pop"; i.releaseDate = "2020-03-20T07:00:00Z"
        return i
    }

    func testClutterIsLeftOutOfTheQuestion() {
        func q(_ t: String, _ a: String?) -> [String?] { let x = TagRepair.question(track(t, a)); return [x.title, x.artist] }
        XCTAssertEqual(q("Ada - Tide (Official Music Video) [HD]", nil), ["Tide", "Ada"])
        XCTAssertEqual(q("Ada - Tide", "Ada"), ["Tide", "Ada"])
        XCTAssertEqual(q("03 - Tide.mp3", "Unknown Artist"), ["Tide", nil])
        XCTAssertEqual(q("01_Tide_and_Time.mp3", "Ada"), ["01 Tide and Time", "Ada"])
        XCTAssertEqual(q("Tide (Live)", "Ada"), ["Tide (Live)", "Ada"], "a version is not clutter")
        XCTAssertEqual(q("7 Years", "Ada"), ["7 Years", "Ada"]); XCTAssertEqual(q("1-800-273", "Ada"), ["1-800-273", "Ada"])
        XCTAssertEqual(q("Video Games", "Ada"), ["Video Games", "Ada"]); XCTAssertEqual(q("Tide (Lyrics)", "mp3site.com"), ["Tide", nil])
    }

    func testOnlyTheSameRecordingCounts() {
        let t = track("tide (Lyrics)", "ada", "Sea")
        let live = song(1, "Tide (Live)", "Ada", "Sea"), long = song(2, "Tide", "Ada", "Sea", ms: 260_000), other = song(3, "Tide", "Bo", "Sea")
        XCTAssertNil(TagRepair.match(t, among: [live, long, other]))
        let hits = song(4, "Tide", "Ada", "Summer Hits", by: "Various Artists"), single = song(5, "Tide", "Ada", "Tide - Single"), album = song(6, "Tide (feat. Cy)", "Ada", "Sea")
        XCTAssertEqual(TagRepair.match(t, among: [hits, single, album])?.trackId, 6, "the song's own album first")
        XCTAssertEqual(TagRepair.match(track("Tide", "Ada"), among: [hits, single])?.trackId, 5, "a compilation last")
        XCTAssertNil(TagRepair.match(track("Tide", nil), among: [album]), "no guess without an artist")
    }

    func testMissingTagsAreAddedAndTheUsersOwnStay() {
        var t = track("ada - tide (official video)", nil); t.genre = "Unknown"
        let x = TagRepair.fixed(t, with: song(6, "Tide", "Ada", "Sea"))
        XCTAssertEqual([x.title, x.artist, x.album, x.albumArtist, x.genre], ["Tide", "Ada", "Sea", "Ada", "Pop"])
        XCTAssertEqual([x.trackNumber, x.discNumber, x.year, x.trackTotal], [3, 1, 2020, 12]); XCTAssertEqual(x.catalogue?.trackId, 6)
        XCTAssertFalse(x.editedByUser(.title), "not taken for the user's own words")

        var mine = track("My Tide", "ADA", "sea (Deluxe)"); mine.provenance["title"] = Track.manual; mine.genre = "Rock"; mine.year = 1999; mine.trackNumber = 8
        let y = TagRepair.fixed(mine, with: song(6, "Tide", "Ada", "Sea"))
        XCTAssertEqual([y.title, y.artist, y.album, y.genre], ["My Tide", "Ada", "sea (Deluxe)", "Rock"], "spelling is corrected, another edition's name and the genre stay")
        XCTAssertEqual([y.year, y.trackNumber, y.trackTotal], [1999, 8, nil])
        let z = TagRepair.fixed(track("Tide", "Ada", "Party Mix"), with: song(6, "Tide", "Ada", "Sea"))
        XCTAssertEqual(z.album, "Party Mix", "a song stays on its album"); XCTAssertNil(z.trackNumber); XCTAssertNil(z.albumArtist)
    }

    func testFixedSongsAreNotAskedForAgain() throws {
        var a = track("A", "Ada", "Sea"), b = track("B", "Ada", "sea"), c = track("C", "Bo", "Sky"), d = track("D", "Ada", "Sea"), e = track("E", "Ada", "Sea"), f = track("F", nil)
        d.tagsFixedAt = Date(timeIntervalSince1970: 5); e.tagsUnknownAt = Date(); f.brokenAt = Date(); c.year = 1
        let all = [a, b, c, d, e, f]
        XCTAssertEqual(TagRepair.open(all).map(\.title), ["A", "B", "C"]); XCTAssertEqual(TagRepair.open(all, again: true).map(\.title), ["A", "B", "C", "E"])
        let p = TagRepair.plan(TagRepair.open(all))
        XCTAssertEqual(p.albums.map(\.trackIds), [[a.id, b.id]]); XCTAssertEqual(p.single, [c.id]); XCTAssertEqual(p.count, 3)
        a.catalogue = CatalogueInfo(song(9, "A", "Ada", "Sea")); b.catalogue = nil
        XCTAssertEqual(TagRepair.plan([a, b]).known.map(\.catalogue), [9])
        let back = try JSONDecoder.seemless.decode(Track.self, from: JSONEncoder.seemless.encode(d))
        XCTAssertEqual(back.tagsFixedAt, d.tagsFixedAt)
        var same = d; same.tagsFixedAt = nil
        XCTAssertEqual(SyncValues.identity(d), SyncValues.identity(same), "the mark is this iPhone's own")
    }
}
