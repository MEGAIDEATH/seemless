import XCTest
@testable import SeemlessCore

final class GenreTilesTests: XCTestCase {
    private func track(_ title: String, album: String, genre: String?, art: Bool = true) -> Track {
        Track(fileName: title, title: title, artist: "A", album: album, genre: genre, durationMs: 1000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1, hasArtwork: art)
    }

    func testOnlyTaggedGenresWithTheirOwnArtwork() {
        let rock = [track("r1", album: "R1", genre: "Rock"), track("r2", album: "R2", genre: "rock"), track("r3", album: "R2", genre: "Rock")]
        let pop = [track("p1", album: "P1", genre: "Pop", art: false)]
        let none = [track("x", album: "X", genre: nil), track("y", album: "Y", genre: "Unknown")]
        let tiles = GenreTiles.tiles(rock + pop + none, seed: 7)
        XCTAssertEqual(tiles.map(\.name), ["Rock", "Pop"], "only real genres, most songs first, the usual spelling")
        XCTAssertEqual(tiles[0].trackIds.count, 3)
        XCTAssertTrue(rock.map(\.id).contains(tiles[0].artworkTrackId!), "a rock tile shows a rock song's artwork")
        XCTAssertNil(tiles[1].artworkTrackId, "no artwork is borrowed from another genre")
    }

    func testStableForASeedAndAvoidsRepeatingAnAlbum() {
        let shared = track("both", album: "Same", genre: "Jazz")
        var lib = [shared, track("j2", album: "J2", genre: "Jazz"), track("j3", album: "J3", genre: "Jazz")]
        lib += [track("b1", album: "Same", genre: "Blues"), track("b2", album: "B2", genre: "Blues")]
        let a = GenreTiles.tiles(lib, seed: 42), b = GenreTiles.tiles(lib, seed: 42)
        XCTAssertEqual(a, b, "the same session shows the same pictures")
        let albums = a.compactMap { t in lib.first { $0.id == t.artworkTrackId }?.album }
        XCTAssertEqual(Set(albums).count, albums.count, "two genres do not show the same album when they need not")
        let seeds = (1...20).map { GenreTiles.tiles(lib, seed: UInt64($0))[0].artworkTrackId }
        XCTAssertGreaterThan(Set(seeds).count, 1, "another session can show another picture")
    }
}
