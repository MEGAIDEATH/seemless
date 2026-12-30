import XCTest
@testable import SeemlessCore

final class AppleMusicLinkListTests: XCTestCase {
    private func item(_ kind: CatalogueItem.Kind, _ name: String, _ id: Int, url: String? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: kind, name: name); i.artist = "Ada, Ben"; i.releaseDate = "2024-05-01T07:00:00Z"
        switch kind {
        case .track: i.trackId = id; i.trackURL = url; i.album = "Sea"; i.trackNumber = 3
        case .album: i.albumId = id; i.albumURL = url; i.trackCount = 10
        case .artist: i.artistId = id; i.artistURL = url
        }
        return i
    }

    func testAddresses() {
        XCTAssertEqual(item(.track, "Tide", 5, url: "https://music.apple.com/us/album/tide/9?i=5&uo=4").appleMusicLink, "https://music.apple.com/us/album/tide/9?i=5")
        XCTAssertEqual(item(.album, "Sea", 9, url: "https://music.apple.com/us/album/sea/9?uo=4").appleMusicLink, "https://music.apple.com/us/album/sea/9")
        var a = item(.artist, "Ada", 1); a.country = "DE"
        XCTAssertEqual(a.appleMusicLink, "https://music.apple.com/de/artist/1", "made from the number when the catalogue gave no address")
        XCTAssertNil(CatalogueItem(kind: .album, name: "Unknown").appleMusicLink)
        // what is copied is understood when it is pasted
        for i in [item(.track, "Tide", 5), item(.album, "Sea", 9), a] { XCTAssertNotNil(i.appleMusicLink.flatMap { AppleMusicLink($0) }) }
    }

    func testTheTableAndTheText() throws {
        let sea = item(.album, "Sea, \"Deep\"", 9), sky = item(.album, "Sky", 10)
        let l = [sea, sky, sea, CatalogueItem(kind: .album, name: "No address")]
        XCTAssertEqual(AppleMusicLinkList.text(l), "https://music.apple.com/us/album/9\nhttps://music.apple.com/us/album/10")
        let t = String(decoding: AppleMusicLinkList.csv(l) { $0.albumId == 9 ? .init(have: 3, total: 10) : .none }, as: UTF8.self)
        let rows = SongList.table(String(t.dropFirst()))
        XCTAssertEqual(rows.count, 3, "each address once, and none without one")
        XCTAssertEqual(rows[1], ["Album", "Sea, \"Deep\"", "Ada, Ben", "", "", "2024-05-01", "3 songs", "https://music.apple.com/us/album/9"])
        XCTAssertEqual(rows[2][6], "No")
    }

    func testSongsMissingFromAFollowedArtist() {
        func song(_ n: String, _ id: Int, by: String, of total: Int) -> CatalogueItem { var i = item(.track, n, id); i.artist = by; i.trackCount = total; return i }
        let l = [song("Tide", 1, by: "Ada", of: 1), song("Tide", 2, by: "Ada", of: 10), song("Owned", 3, by: "Ada", of: 10),
                 song("Guest", 4, by: "Ada feat. Ben", of: 10), song("Stranger", 5, by: "Cleo", of: 10), song("Duet", 6, by: "Ben & Ada", of: 2)]
        let m = AppleMusicLinkList.missing(l, by: "Ada") { $0.name == "Owned" }
        XCTAssertEqual(m.map(\.trackId), [2, 4, 6], "once, from the album; not what is here, and not another artist's song on a shared album")
    }

    func testHowMuchIsThere() {
        XCTAssertEqual(AppleMusicLinkList.Presence(have: 0, total: 10), .none)
        XCTAssertEqual(AppleMusicLinkList.Presence(have: 4, total: 10), .part(4))
        XCTAssertEqual(AppleMusicLinkList.Presence(have: 10, total: 10), .whole)
        XCTAssertEqual(AppleMusicLinkList.Presence(have: 1, total: nil), .whole)
    }
}
