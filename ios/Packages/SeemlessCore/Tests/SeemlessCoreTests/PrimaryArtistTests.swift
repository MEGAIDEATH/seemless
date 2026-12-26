import XCTest
@testable import SeemlessCore

/// Albums credited to several artists are listed under the primary artist, once.
final class PrimaryArtistTests: XCTestCase {
    private func t(_ title: String, artist: String?, albumArtist: String? = nil, album: String, primary: String? = nil) -> Track {
        var x = Track(fileName: "\(UUID()).flac", title: title, artist: artist, album: album, albumArtist: albumArtist,
                      durationMs: 1, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        x.primaryArtist = primary
        return x
    }

    func testTwoCreditedArtistsGoUnderTheFirst() {
        let lib = [t("Solo", artist: "Artist A", album: "Solo Album"),
                   t("Duet 1", artist: "Artist A & Artist B", albumArtist: "Artist A & Artist B", album: "Together"),
                   t("Duet 2", artist: "Artist A & Artist B", albumArtist: "Artist A & Artist B", album: "Together")]
        let idx = LibraryIndex(tracks: lib)
        XCTAssertEqual(idx.albums.count, 2)
        let together = idx.albums.values.first { $0.title == "Together" }!
        XCTAssertEqual(together.artist, "Artist A & Artist B", "the full credit is kept for display")
        XCTAssertEqual(idx.artists.count, 1, "no separate “Artist A & Artist B” or “Artist B” entry")
        let a = idx.artists.values.first!
        XCTAssertEqual(a.name, "Artist A")
        XCTAssertEqual(Set(a.albumIds), Set(idx.albums.keys))
        XCTAssertEqual(together.trackCount, 2, "not duplicated")
    }

    func testBandNamesWithPunctuationStayWhole() {
        let lib = [t("1", artist: "Simon & Garfunkel", album: "Bookends"),
                   t("2", artist: "Earth, Wind & Fire", album: "September"),
                   t("3", artist: "AC/DC", album: "Back in Black"),
                   t("4", artist: "Crosby, Stills, Nash & Young", album: "Déjà Vu")]
        let names = Set(LibraryIndex(tracks: lib).artists.values.map(\.name))
        XCTAssertEqual(names, ["Simon & Garfunkel", "Earth, Wind & Fire", "AC/DC", "Crosby, Stills, Nash & Young"])
    }

    func testFeaturedArtistsAndCollaborations() {
        let lib = [t("Hit", artist: "Main feat. Guest", album: "Single"),
                   t("Other", artist: "Main (ft. Someone)", album: "Single"),
                   t("Collab", artist: "Main x Producer", album: "Collab EP"),
                   t("Vs", artist: "Main vs. Rival", album: "Battle")]
        let idx = LibraryIndex(tracks: lib)
        XCTAssertEqual(idx.artists.values.map(\.name), ["Main"])
        XCTAssertEqual(idx.albums.values.first { $0.title == "Single" }?.trackCount, 2)
    }

    func testCompilationsAndExplicitPrimary() {
        let lib = [t("A", artist: "Band One", albumArtist: "Various Artists", album: "Hits 2020"),
                   t("B", artist: "Band Two", albumArtist: "Various Artists", album: "Hits 2020"),
                   t("C", artist: "Band One", album: "Own Album"),
                   // the user says this joint album belongs to Band Two, though Band One is credited first
                   t("D", artist: "Band One & Band Two", albumArtist: "Band One & Band Two", album: "Split", primary: "Band Two")]
        let idx = LibraryIndex(tracks: lib)
        let hits = idx.albums.values.first { $0.title == "Hits 2020" }!
        XCTAssertEqual(hits.trackCount, 2); XCTAssertEqual(hits.artist, "Various Artists")
        XCTAssertEqual(idx.artists[hits.artistId]?.name, "Various Artists")
        let split = idx.albums.values.first { $0.title == "Split" }!
        XCTAssertEqual(idx.artists[split.artistId]?.name, "Band Two")
        XCTAssertEqual(split.artist, "Band One & Band Two")
    }

    func testMultiValueTagUsesTheFirstValue() {
        let r = PrimaryArtist(tracks: [])
        XCTAssertEqual(r.resolve("Artist A; Artist B"), "Artist A")
        XCTAssertEqual(r.resolve("Artist A\u{0}Artist B"), "Artist A")
        XCTAssertEqual(r.resolve("Unknown Duo & Friend"), "Unknown Duo & Friend", "first name not known alone: the credit stays whole")
    }

    func testExplicitAlbumArtistWinsOverTrackArtists() {
        let lib = [t("1", artist: "Guest Singer", albumArtist: "Main Artist", album: "LP"),
                   t("2", artist: "Main Artist", albumArtist: "Main Artist", album: "LP")]
        let idx = LibraryIndex(tracks: lib)
        XCTAssertEqual(idx.albums.count, 1)
        XCTAssertEqual(idx.artists.values.map(\.name), ["Main Artist"])
    }
}
