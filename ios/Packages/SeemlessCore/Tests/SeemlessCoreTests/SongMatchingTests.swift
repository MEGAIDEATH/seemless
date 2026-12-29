import XCTest
@testable import SeemlessCore

final class SongMatchingTests: XCTestCase {
    private func song(_ name: String, _ artist: String = "Ada", album: String? = "First", ms: Int64? = 200_000, id: Int? = nil, albumId: Int? = nil, count: Int? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: name)
        i.artist = artist; i.album = album; i.durationMs = ms; i.trackId = id; i.albumId = albumId; i.trackCount = count
        return i
    }

    func testAlbumBatches() {
        func album(_ id: Int, _ n: Int?) -> CatalogueItem { var a = CatalogueItem(kind: .album, name: "A"); a.albumId = id; a.trackCount = n; return a }
        XCTAssertEqual(ITunesDiscoveryClient.batches([album(1, 100), album(2, 70), album(3, 30), album(4, 250), album(5, 1)]), [[1, 2], [3], [4], [5]])
        XCTAssertEqual(ITunesDiscoveryClient.batches((1...45).map { album($0, 1) }).map(\.count), [20, 20, 5])
    }

    func testOwnedSongs() {
        var t = Track(fileName: "a", title: "Blue Sky", artist: "Ada feat. Ben", durationMs: 199_000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1)
        XCTAssertEqual(OwnedSongs([t]).find(song("Blue Sky")), t.id)
        XCTAssertNil(OwnedSongs([t]).find(song("Blue Sky (Live)")))
        XCTAssertNil(OwnedSongs([t]).find(song("Blue Sky", ms: 260_000)))
        t.title = "Renamed by me"; t.catalogue = CatalogueInfo(song("Blue Sky", id: 7))
        XCTAssertEqual(OwnedSongs([t]).find(song("Blue Sky", id: 7)), t.id)
    }

    func testOwnedByISRC() {
        var t = Track(fileName: "a", title: "Renamed", artist: "Ada", durationMs: 200_000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1)
        t.catalogue = CatalogueInfo(song("Blue Sky"))
        t.catalogue?.credits = { var k = SongCredits(source: "MusicBrainz"); k.isrcs = ["US-ABC-12-34567"]; return k }()
        XCTAssertEqual(OwnedSongs([t]).find(isrcs: ["usabc1234567"]), t.id)
        XCTAssertNil(OwnedSongs([t]).find(isrcs: ["USABC1234568", "short"]))
    }

    func testTitlesTakenApart() {
        XCTAssertEqual(SongTitle("Song (feat. Guest) - 2011 Remaster"), SongTitle("Song"))
        XCTAssertNotEqual(SongTitle("Song (Live)"), SongTitle("Song"))
        XCTAssertEqual(SongTitle("Ada - Song", artist: "Ada"), SongTitle("Song"))
        XCTAssertTrue(RemasterMark.same(RemasterMark(title: "S (2011 Remaster)", album: nil), RemasterMark(title: "S", album: "A [Remastered]")))
        XCTAssertFalse(RemasterMark.same(RemasterMark(title: "S (2011 Remaster)", album: nil), nil))
    }

    /// Songs that an earlier version downloaded keep saying where they came from.
    func testTheOriginOfAnOldDownloadIsStillRead() throws {
        let j = #"{"source":"Audius","itemId":"1","license":"CC BY","downloadedAt":"2026-12-28T10:00:00Z"}"#
        let o = try JSONDecoder.seemless.decode(DownloadOrigin.self, from: Data(j.utf8))
        XCTAssertEqual(o.source, "Audius"); XCTAssertEqual(try JSONDecoder.seemless.decode(DownloadOrigin.self, from: JSONEncoder.seemless.encode(o)), o)
    }
}
