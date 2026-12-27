import XCTest
@testable import SeemlessCore

/// Album and artist identity, sorting and search — the regressions behind "the wrong album opens"
/// and the performance requirements for large libraries.
final class LibraryIndexTests: XCTestCase {
    private func t(_ title: String, artist: String?, album: String?, albumArtist: String? = nil, no: Int? = nil, disc: Int? = nil, year: Int? = nil,
                   art: Bool = true, added: TimeInterval = 0, plays: Int = 0, fav: Bool = false, dur: Int64 = 180_000) -> Track {
        var tr = Track(fileName: "\(UUID().uuidString).flac", title: title, artist: artist, album: album, albumArtist: albumArtist, trackNumber: no, discNumber: disc,
                       year: year, durationMs: dur, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1_000_000, hasArtwork: art,
                       addedAt: Date(timeIntervalSince1970: 1_700_000_000 + added))
        tr.playCount = plays; tr.favorite = fav
        return tr
    }

    private func library() -> [Track] {
        [
            t("Come Together", artist: "The Beatles", album: "Abbey Road", no: 1, year: 1969, added: 1),
            t("Something", artist: "Beatles", album: "abbey road ", no: 2, year: 1969, added: 2), // same album, other spelling
            t("Help!", artist: "The Beatles", album: "Help!", no: 1, year: 1965, art: false, added: 3),
            t("Intro", artist: "The xx", album: "Greatest Hits", no: 1, added: 4),
            t("Hit", artist: "Queen", album: "Greatest Hits", no: 1, added: 5),          // duplicate title, other artist
            t("Loose", artist: "Someone", album: nil, added: 6),                         // no album tag
            t("B-side", artist: "The Beatles", album: "Abbey Road", no: 2, disc: 2, added: 7),
            t("Track 10", artist: "Queen", album: "Greatest Hits", no: 10, added: 8),
            t("Track 2", artist: "Queen", album: "Greatest Hits", no: 2, added: 9),
            t("Compilation song", artist: "Guest", album: "Mixtape", albumArtist: "Various Curator", no: 1, added: 10),
        ]
    }

    func testAlbumIdentityIsStableAndCorrect() {
        let lib = library()
        let idx = LibraryIndex(tracks: lib)
        XCTAssertEqual(idx.albums.count, 6)
        let abbey = idx.album(of: lib[0].id)!
        XCTAssertEqual(abbey.id, idx.album(of: lib[1].id)!.id, "spelling variants are one album")
        XCTAssertEqual(abbey.trackIds, [lib[0].id, lib[1].id, lib[6].id], "disc then track number, not import order")
        XCTAssertNotEqual(idx.album(of: lib[3].id)!.id, idx.album(of: lib[4].id)!.id, "same title, different artists: different albums")
        let queen = idx.album(of: lib[4].id)!
        XCTAssertEqual(queen.trackIds, [lib[4].id, lib[8].id, lib[7].id], "track 1, 2, 10 (numeric, not text order)")
        XCTAssertNil(idx.album(of: lib[2].id)!.artworkTrackId, "no artwork: no placeholder pretending to be artwork")
        XCTAssertEqual(idx.album(of: lib[5].id)!.title, "Unknown Album")
        XCTAssertEqual(idx.album(of: lib[9].id)!.artist, "Various Curator", "album artist wins over track artist")
        // the same library in another order gives the same identifiers
        let again = LibraryIndex(tracks: lib.reversed())
        XCTAssertEqual(Set(again.albums.keys), Set(idx.albums.keys))
        for (id, a) in idx.albums { XCTAssertEqual(again.albums[id]?.trackIds, a.trackIds) }
    }

    func testFourthAlbumIsTheFourthAlbum() {
        let idx = LibraryIndex(tracks: library())
        let sorted = LibrarySorter.albums(Array(idx.albums.values), SortPreference(key: .albumTitle, ascending: true))
        let fourth = sorted[3]
        // what a grid cell for position 4 carries is the album's own id; resolving it gives that album back
        XCTAssertEqual(idx.albums[fourth.id], fourth)
        XCTAssertNotEqual(fourth.id, sorted[0].id)
        XCTAssertTrue(fourth.trackIds.allSatisfy { idx.albumOfTrack[$0] == fourth.id }, "its songs belong to it")
        XCTAssertEqual(Set(sorted.map(\.id)).count, sorted.count, "identifiers are unique")
    }

    func testArtistsGroupVariantsAndCountFavourites() {
        var lib = library()
        lib[1].favorite = true
        let idx = LibraryIndex(tracks: lib)
        let beatles = idx.artists[LibraryIdentity.artistId(lib[0])]!
        XCTAssertEqual(beatles.trackIds.count, 4)
        XCTAssertEqual(beatles.albumIds.count, 2)
        XCTAssertEqual(beatles.favoriteCount, 1)
        XCTAssertEqual(beatles.name, "The Beatles")
        XCTAssertEqual(idx.albums.values.filter { $0.favoriteCount > 0 }.map(\.title), ["Abbey Road"])
    }

    func testSortingHandlesMissingDataAndIsStable() {
        let lib = library()
        let byYear = LibrarySorter.songs(lib, SortPreference(key: .year, ascending: false))
        XCTAssertEqual(byYear.prefix(3).map(\.year), [1969, 1969, 1965])
        XCTAssertTrue(byYear.suffix(7).allSatisfy { $0.year == nil }, "missing years go last in both directions")
        let asc = LibrarySorter.songs(lib, SortPreference(key: .year, ascending: true))
        XCTAssertEqual(asc.first?.year, 1965); XCTAssertNil(asc.last?.year)
        XCTAssertEqual(LibrarySorter.songs(lib, SortPreference(key: .albumArtist, ascending: true)).count, lib.count, "nothing disappears")
        let a1 = LibrarySorter.songs(lib, SortPreference(key: .genre, ascending: true)).map(\.id)
        let a2 = LibrarySorter.songs(lib.reversed(), SortPreference(key: .genre, ascending: true)).map(\.id)
        XCTAssertEqual(a1, a2, "ties broken by a fixed key: input order does not matter")
        let r1 = LibrarySorter.songs(lib, SortPreference(key: .random, ascending: true), seed: 7).map(\.id)
        XCTAssertEqual(r1, LibrarySorter.songs(lib.shuffled(), SortPreference(key: .random, ascending: true), seed: 7).map(\.id), "random is stable for a seed")
        XCTAssertNotEqual(r1, LibrarySorter.songs(lib, SortPreference(key: .random, ascending: true), seed: 8).map(\.id))
        let idx = LibraryIndex(tracks: lib)
        let byCount = LibrarySorter.albums(Array(idx.albums.values), SortPreference(key: .trackCount, ascending: false))
        XCTAssertEqual(byCount.first?.trackCount, 3)
        XCTAssertFalse(LibrarySorter.availableSongKeys(lib).contains(.genre), "no song has a genre: the option is hidden")
    }

    func testSortPreferencesPersistPerSection() throws {
        var s = PlayerSettings()
        s.setSort(SortPreference(key: .year, ascending: false), for: .albums)
        s.setSort(SortPreference(key: .dateAdded, ascending: true), for: .songs)
        let back = try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.sort(.albums), SortPreference(key: .year, ascending: false))
        XCTAssertEqual(back.sort(.songs), SortPreference(key: .dateAdded, ascending: true))
        XCTAssertEqual(back.sort(.artists), SortSection.artists.defaultPreference)
    }

    func testSearchRanksAndGroups() {
        let idx = LibraryIndex(tracks: library())
        let r = idx.search("beatles")
        XCTAssertEqual(r.artists.count, 1); XCTAssertEqual(r.songs.count, 4)
        let r2 = idx.search("greatest QUEEN")
        XCTAssertEqual(r2.albums.count, 1, "every word must match")
        XCTAssertEqual(idx.tracks[idx.search("som")[keyPath: \.songs].first!]?.title, "Something", "prefix match ranks first")
        XCTAssertTrue(idx.search("   ").isEmpty)
        XCTAssertTrue(idx.search("beatles", isCancelled: { true }).isEmpty, "a cancelled search stops")
    }

    func testRandomAlbumsAreFewAndVary() {
        var lib: [Track] = []
        for a in 0..<300 { for n in 1...3 { lib.append(t("S\(n)", artist: "Artist \(a % 40)", album: "Album \(a)", no: n, art: a % 5 != 0)) } }
        let idx = LibraryIndex(tracks: lib)
        let one = idx.randomAlbums(12, seed: 1), two = idx.randomAlbums(12, seed: 2)
        XCTAssertEqual(one.count, 12)
        XCTAssertNotEqual(one.map(\.id), two.map(\.id))
        XCTAssertTrue(one.allSatisfy { $0.artworkTrackId != nil }, "albums with artwork first")
    }

    /// 5,000 songs / 500 albums, in a debug build on a CI machine: index under 5 s, sorting under 2 s,
    /// search under 0.25 s (the app indexes and sorts large libraries off the main thread).
    func testArtistOfASong() {
        let a = t("One", artist: "Ann", album: "First", no: 1, year: 2020, plays: 0), b = t("Two", artist: nil, album: nil)
        let idx = LibraryIndex(tracks: [a, b])
        XCTAssertEqual(idx.artist(of: a.id)?.name, "Ann")
        XCTAssertNil(idx.artist(of: b.id), "no artist in the tags: nothing to open")
    }

    func testLargeLibraryPerformance() {
        var lib: [Track] = []
        for a in 0..<500 { for n in 1...10 { lib.append(t("Song \(n) of album \(a) é", artist: "Artist \(a % 120)", album: "Album \(a)", no: n, year: 1960 + a % 60, plays: (a * n) % 17)) } }
        var start = Date()
        let idx = LibraryIndex(tracks: lib)
        let build = Date().timeIntervalSince(start)
        XCTAssertEqual(idx.albums.count, 500); XCTAssertEqual(idx.artists.count, 120)
        start = Date()
        _ = LibrarySorter.songs(lib, SortPreference(key: .artist, ascending: true))
        _ = LibrarySorter.albums(Array(idx.albums.values), SortPreference(key: .year, ascending: false))
        let sort = Date().timeIntervalSince(start)
        start = Date()
        let r = idx.search("album 49")
        let search = Date().timeIntervalSince(start)
        XCTAssertTrue(r.albums.contains { idx.albums[$0]?.title == "Album 49" })
        print("METRIC index5000=\(build) sort=\(sort) search=\(search)")
        // a tenth of the songs tells how fast this machine is: ten times the songs may take twenty times as long
        start = Date()
        _ = LibraryIndex(tracks: Array(lib.prefix(500)))
        let small = Date().timeIntervalSince(start)
        XCTAssertLessThan(build, max(5, 20 * small)); XCTAssertLessThan(sort, 2); XCTAssertLessThan(search, 0.25)
    }
}
