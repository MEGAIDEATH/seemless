import XCTest
@testable import SeemlessCore

final class FavoriteAlbumTests: XCTestCase {
    private func song(_ title: String, _ artist: String = "Air", _ album: String = "Moon Safari") -> Track {
        Track(fileName: title + ".flac", title: title, artist: artist, album: album, durationMs: 200_000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1000)
    }

    func testAFavouriteAlbumIsNotItsSongs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LibraryStore(directory: dir)
        for t in [song("a"), song("b")] { store.add(t) }
        let album = LibraryIndex(tracks: store.tracks).albums.values.first!
        store.setFavorite(album, true); store.setFavorite(album, true)
        XCTAssertEqual(store.favoriteAlbums.map(\.title), ["Moon Safari"])
        XCTAssertFalse(store.tracks.contains(where: \.favorite))
        try store.save()
        let again = try LibraryStore(directory: dir)
        XCTAssertEqual(again.favoriteAlbums, store.favoriteAlbums)
        again.setFavorite(album, false)
        XCTAssertTrue(again.favoriteAlbums.isEmpty)
    }

    func testTheFavouriteGoesWithARenamedAlbum() {
        var l = [song("a"), song("b"), song("c", "Moby", "Play")]
        let old = LibraryIndex(tracks: l), album = old.albums.values.first { $0.title == "Moon Safari" }!
        let fav = [FavoriteAlbum(key: album.id.raw, title: album.title, artist: album.artist)]
        XCTAssertEqual(FavoriteAlbums.following(fav, from: old, to: old), fav)
        l[0].album = "Moon Safari (Deluxe)"; l[1].album = "Moon Safari (Deluxe)"
        let new = LibraryIndex(tracks: l), moved = FavoriteAlbums.following(fav, from: old, to: new)
        XCTAssertEqual(moved.map(\.title), ["Moon Safari (Deluxe)"])
        XCTAssertNotNil(new.albums[AlbumID(moved[0].key)])
        XCTAssertEqual(moved[0].favoritedAt, fav[0].favoritedAt)
        // songs taken out of the library: the favourite waits
        XCTAssertEqual(FavoriteAlbums.following(fav, from: old, to: LibraryIndex(tracks: [l[2]])), fav)
    }

    /// Listening Recap and Milestones left the Library; a saved list with them keeps everything else.
    func testLibrarySectionsWithoutRecapAndMilestones() throws {
        let saved = Data(#"{"homeItems":["songs","recap","achievements","favorites","songs","something new"]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(PlayerSettings.self, from: saved).homeItems, [.songs, .favorites])
        XCTAssertEqual(try JSONDecoder().decode(PlayerSettings.self, from: Data("{}".utf8)).homeItems, HomeItem.defaults)
        XCTAssertFalse(HomeItem.allCases.contains { ["recap", "achievements"].contains($0.rawValue) })
    }

    func testRulesAreChosenNotTyped() {
        XCTAssertEqual(Set(SmartGroup.allCases.flatMap(\.fields)), Set(SmartField.allCases), "every rule has a tile")
        for f in SmartField.allCases {
            let r = SmartRule.start(f)
            XCTAssertTrue(SmartOp.forKind(f.kind).contains(r.op))
            XCTAssertEqual(r.isOpen, f.kind == .text)
            if f.kind == .number { XCTAssertTrue(f.numbers(current: r.value).contains(Int(r.value)!)) }
            if f.kind != .flag { XCTAssertTrue(f.ops().contains(r.op)) }
        }
        XCTAssertEqual(SmartField.playCount.ops(with: .lt), [.gte, .eq, .lte, .lt], "a rule from elsewhere keeps its condition")
        XCTAssertEqual(SmartRule(.playedDaysAgo, .gt, "90").sentence, "Last Played more than 3 months ago")
        XCTAssertEqual(SmartRule(.addedDaysAgo, .lte, "30").sentence, "Date Added in the last month")
        XCTAssertEqual(SmartRule(.favorite, .isNot, "true").sentence, "Not Favourites")
        XCTAssertEqual(SmartField.sampleRate.valueLabel("44100"), "44.1 kHz")
        let p = SmartPlaylist(id: "x", name: "", matchAll: true, rules: [SmartRule.start(.artist), SmartRule.start(.favorite)])
        XCTAssertEqual(p.settled.rules.map(\.field), [.favorite])
        XCTAssertEqual(p.suggestedName, "Favourites")
        XCTAssertEqual(SmartPlaylist(id: "y", name: "", matchAll: false, rules: [SmartRule(.artist, .is, "Air"), SmartRule(.rating, .gte, "4")]).suggestedName, "Air or Rating at least 4 stars")
    }

    func testChoicesComeFromTheLibrary() {
        var a = song("a"), b = song("b", "AIR"), c = song("c", "Moby", "Play"), d = song("d")
        a.albumArtist = "Air"; b.hasArtwork = true; c.genre = "House"; d.artist = nil; d.album = nil
        let artists = SmartChoices.of(.artist, in: [a, b, c, d])
        XCTAssertEqual(artists.map(\.value), ["Air", "Moby"])
        XCTAssertEqual(artists.map(\.songs), [2, 1])
        XCTAssertEqual(artists[0].trackId, b.id, "a song with a cover shows it")
        XCTAssertEqual(SmartChoices.of(.genre, in: [a, b, c, d]).map(\.value), ["House"])
        XCTAssertEqual(SmartChoices.numbers(.sampleRate, in: [a, c]), [44100])
    }
}
