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

    func testAFavouriteArtistIsNotTheirSongsAndFollowsARename() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LibraryStore(directory: dir)
        for t in [song("a"), song("b"), song("c", "Moby", "Play")] { store.add(t) }
        let old = LibraryIndex(tracks: store.tracks), air = old.artists.values.first { $0.name == "Air" }!
        store.setFavorite(air, true); store.setFavorite(air, true)
        XCTAssertEqual(store.favoriteArtists.map(\.name), ["Air"]); XCTAssertFalse(store.tracks.contains(where: \.favorite))
        XCTAssertFalse(store.followRenames(from: old, to: old))
        for t in store.tracks where t.artist == "Air" { store.update(t.id) { $0.artist = "AIR (French Band)" } }
        let new = LibraryIndex(tracks: store.tracks)
        XCTAssertTrue(store.followRenames(from: old, to: new))
        XCTAssertEqual(store.favoriteArtists.map(\.name), ["AIR (French Band)"])
        try store.save()
        XCTAssertEqual(try LibraryStore(directory: dir).favoriteArtists, store.favoriteArtists)
        store.setFavorite(new.artists[ArtistID(store.favoriteArtists[0].key)]!, false)
        XCTAssertTrue(store.favoriteArtists.isEmpty)
    }

    /// Listening Recap and Milestones left the Library; a saved list with them keeps everything else.
    func testLibrarySectionsWithoutRecapAndMilestones() throws {
        let saved = Data(#"{"homeItems":["songs","recap","achievements","favorites","songs","something new"]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(PlayerSettings.self, from: saved).homeItems, [.songs, .favorites])
        XCTAssertEqual(try JSONDecoder().decode(PlayerSettings.self, from: Data("{}".utf8)).homeItems, HomeItem.defaults)
        // an older library that kept the first sections gets the new arrangement once; a list of one's own stays
        func read(_ s: String) throws -> PlayerSettings { try JSONDecoder().decode(PlayerSettings.self, from: Data(s.utf8)) }
        XCTAssertEqual(try read(#"{"homeItems":["songs"]}"#).homeItems, [.songs])
        var s = try read(#"{"homeItems":["playlists","artists","albums","songs","favorites"]}"#)
        XCTAssertEqual(s.homeItems, [.playlists, .albums, .artists, .songs])
        s.homeItems = [.playlists, .artists, .albums, .songs]
        XCTAssertEqual(try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(s)).homeItems, s.homeItems)
        XCTAssertFalse(HomeItem.allCases.contains { ["recap", "achievements"].contains($0.rawValue) })
    }

    func testLibraryTiles() throws {
        var s = PlayerSettings()
        XCTAssertTrue(s.tile(.playlists).wide); XCTAssertFalse(s.tile(.albums).wide)
        s.changeTile(.albums) { $0.wide = true; $0.picture = .planet; $0.color = 0x2F9A63 }
        s.moveSection(.songs, to: .playlists)
        XCTAssertEqual(s.homeItems, [.songs, .playlists, .albums, .artists])
        s.moveSection(.songs, to: .albums)
        XCTAssertEqual(s.homeItems, [.playlists, .albums, .songs, .artists])
        let back = try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.homeItems, s.homeItems)
        XCTAssertEqual(back.tile(.albums), LibraryTile(picture: .planet, color: 0x2F9A63, wide: true))
        XCTAssertEqual(back.tile(.songs), HomeItem.songs.firstTile)
    }

    func testRulesAreChosenNotTyped() {
        XCTAssertEqual(Set(SmartGroup.allCases.flatMap(\.fields)), Set(SmartField.allCases), "every rule has a tile")
        for f in SmartField.allCases {
            let r = SmartRule.start(f)
            XCTAssertTrue(SmartOp.forKind(f.kind).contains(r.op))
            XCTAssertEqual(r.isOpen, f.kind == .text)
            if f.kind == .number { XCTAssertTrue(f.numbers(current: r.values.compactMap(Int.init)).contains(Int(r.value)!)) }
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

    func testFavouriteAlbumsAreSortedAsChosen() {
        let all = Array(LibraryIndex(tracks: [song("a", "Air", "Moon"), song("b", "Moby", "Play"), song("c", "Beck", "Zoo")]).albums.values)
        func id(_ t: String) -> String { all.first { $0.title == t }!.id.raw }
        let dates = [id("Moon"): Date(timeIntervalSince1970: 2), id("Play"): Date(timeIntervalSince1970: 3), id("Zoo"): Date(timeIntervalSince1970: 1)]
        XCTAssertEqual(LibrarySorter.albums(all, SortSection.favoriteAlbums.defaultPreference, favorited: dates).map(\.title), ["Play", "Moon", "Zoo"])
        XCTAssertEqual(LibrarySorter.albums(all, SortPreference(key: .albumTitle, ascending: true), favorited: dates).map(\.title), ["Moon", "Play", "Zoo"])
    }

    func testOneRuleCanHoldSeveralArtists() throws {
        func facts(_ artist: String) -> TrackFacts {
            TrackFacts(id: UUID(), title: "t", artist: artist, album: nil, albumArtist: nil, genre: nil, format: nil, sampleRate: nil, bitDepth: nil, rating: 0, favorite: false, disliked: false,
                       playCount: 0, skipCount: 0, dateAdded: 0, lastPlayedAt: nil, loopStatus: .awaiting, hasLyrics: nil, hasArtwork: false)
        }
        let all = ["Air", "Moby", "Bonobo"].map(facts)
        func hits(_ r: SmartRule) -> [String?] { SmartPlaylists.evaluate(SmartPlaylist(id: "x", name: "", matchAll: true, rules: [r]), all, now: 0).map(\.artist) }
        var r = SmartRule(.artist, .is, "Air", more: ["moby"])
        XCTAssertEqual(hits(r), ["Air", "Moby"])
        XCTAssertEqual(r.valueText, "Air or moby")
        let p = SmartPlaylist(id: "x", name: "n", matchAll: true, rules: [r, SmartRule(.genre, .is, "House")])
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(SmartPlaylist.self, from: data), p)
        XCTAssertEqual(String(decoding: data, as: UTF8.self).components(separatedBy: "more").count, 2, "a rule with one value is written as before")
        r.op = .isNot
        XCTAssertEqual(hits(r), ["Bonobo"])
        r.values = ["Air", "Moby", "Bonobo", "X"]; r.op = .is
        XCTAssertEqual(r.valueText, "Air, Moby or 2 more")
    }

    /// Not only names: ratings, sample rates and loops too. Ranges have one value.
    func testOtherRulesHoldSeveralValuesToo() {
        XCTAssertEqual(SmartField.allCases.filter { SmartRule($0, SmartRule.start($0).op, "1").takesSeveral }, [.artist, .album, .genre, .title, .format, .rating, .sampleRate, .bitDepth, .loopStatus])
        func facts(_ rating: Int, _ loop: LoopState) -> TrackFacts {
            TrackFacts(id: UUID(), title: "\(rating)", artist: nil, album: nil, albumArtist: nil, genre: nil, format: nil, sampleRate: nil, bitDepth: nil, rating: rating, favorite: false, disliked: false,
                       playCount: 0, skipCount: 0, dateAdded: 0, lastPlayedAt: nil, loopStatus: loop, hasLyrics: nil, hasArtwork: false)
        }
        let all = [facts(1, .loopable), facts(3, .failed), facts(5, .noLoop)]
        func hits(_ r: SmartRule) -> [String] { SmartPlaylists.evaluate(SmartPlaylist(id: "x", name: "", matchAll: true, rules: [r]), all, now: 0).map(\.title) }
        let r = SmartRule(.rating, .eq, "5").toggling("1")
        XCTAssertEqual(r.values, ["1", "5"]); XCTAssertEqual(hits(r), ["1", "5"])
        XCTAssertEqual(r.sentence, "Rating exactly 1 star or 5 stars")
        XCTAssertEqual(r.toggling("5").values, ["1"]); XCTAssertEqual(r.toggling("5").toggling("1").values, ["1"], "one value stays")
        XCTAssertEqual(r.asking(.gte), SmartRule(.rating, .gte, "1")); XCTAssertEqual(r.asking(.lte), SmartRule(.rating, .lte, "5"))
        let loops = SmartRule(.loopStatus, .is, "LOOPABLE").toggling("FAILED")
        XCTAssertEqual(hits(loops), ["1", "3"]); XCTAssertEqual(hits(loops.asking(.isNot)), ["5"])
    }

    func testIdeasAreRulesThePageCanShow() {
        XCTAssertEqual(Set(SmartIdea.all.map(\.name)).count, SmartIdea.all.count)
        for r in SmartIdea.all.flatMap(\.rules) {
            XCTAssertFalse(r.isOpen)
            if r.field.kind != .flag { XCTAssertTrue(r.field.ops().contains(r.op), r.sentence) }
        }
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
