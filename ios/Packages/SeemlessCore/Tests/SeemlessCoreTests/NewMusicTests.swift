import XCTest
@testable import SeemlessCore

final class NewMusicTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_798_000_000)   // 2026-12-22

    private func track(_ title: String, _ artist: String, album: String, genre: String = "Electronic", fav: Bool = false, plays: Int = 0) -> Track {
        var t = Track(fileName: title, title: title, artist: artist, album: album, genre: genre, durationMs: 200_000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        t.favorite = fav; t.playCount = plays
        return t
    }
    private func listen(_ t: Track, daysAgo: Double, n: Int) -> [ListenRecord] {
        (0..<n).map { i in ListenRecord(trackKey: t.title, title: t.title, artist: t.artist, album: t.album, albumArtist: nil, genre: t.genre,
                                         startedAt: Int64((now.timeIntervalSince1970 - daysAgo * 86_400) * 1000) - Int64(i) * 600_000, utcOffsetSeconds: 0,
                                         listenedMs: 200_000, durationMs: 200_000, completed: true, skipped: false, localTrackId: t.id) }
    }
    private func iso(_ daysAgo: Double) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * 86_400)) }
    private func item(_ kind: CatalogueItem.Kind, _ name: String, _ artist: String, album: String? = nil, daysAgo: Double, genre: String = "Electronic", count: Int? = nil, albumId: Int? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: kind, name: name)
        i.artist = artist; i.album = album ?? name; i.releaseDate = iso(daysAgo); i.genre = genre; i.trackCount = count; i.albumId = albumId
        return i
    }

    func testSeedsFollowListeningAndFollows() {
        let air = track("Sexy Boy", "Air", album: "Moon Safari"), moby = track("Porcelain", "Moby", album: "Play"), quiet = track("x", "Quiet", album: "Q")
        let seeds = NewMusic.seeds(tracks: [air, moby, quiet], history: listen(air, daysAgo: 3, n: 10) + listen(moby, daysAgo: 200, n: 10),
                                   followed: [FollowedArtist(name: "Bonobo")], now: now)
        XCTAssertEqual(seeds.first?.name, "Air", "recent listening counts most")
        XCTAssertTrue(seeds.contains { $0.name == "Bonobo" && $0.followed && !$0.inLibrary }, "a followed artist is a seed without songs here")
        XCTAssertGreaterThan(seeds.first { $0.name == "Moby" }!.weight, seeds.first { $0.name == "Quiet" }!.weight)
        // following makes an artist count more
        let followed = NewMusic.seeds(tracks: [air, moby, quiet], history: listen(air, daysAgo: 3, n: 10), followed: [FollowedArtist(name: "Quiet")], now: now)
        XCTAssertGreaterThan(followed.first { $0.name == "Quiet" }!.weight, 2)
    }

    func testOnlyRecentReleasesNotInTheLibraryAreShownAndNewIsReallyNew() {
        let lib = [track("Sexy Boy", "Air", album: "Moon Safari")]
        let seeds = NewMusic.seeds(tracks: lib, history: [], followed: [], now: now)
        let albums = [item(.album, "Fresh - Single", "Air", daysAgo: 10, count: 1), item(.album, "Spring", "Air", daysAgo: 200, count: 11),
                      item(.album, "Moon Safari (Deluxe)", "Air", daysAgo: 30, count: 20), item(.album, "Old", "Air", daysAgo: 800, count: 9),
                      item(.album, "Soon", "Air", daysAgo: -20), item(.album, "Other", "Somebody Else", daysAgo: 5)]
        let r = NewMusic.releases(albums, seeds: seeds, library: lib, now: now)
        XCTAssertEqual(r.new.map(\.album.name), ["Fresh - Single"], "deluxe of an album here, pre-orders and other artists are left out")
        XCTAssertEqual(r.new.first?.format, "Single")
        XCTAssertEqual(r.earlier.map(\.album.name), ["Spring"], "older than 120 days is not called new; older than a year is not shown")
    }

    func testSongsAreRankedVariedAndNeverAlreadyOwned() {
        let air = track("Sexy Boy", "Air", album: "Moon Safari"), moby = track("Porcelain", "Moby", album: "Play", genre: "Rock")
        let seeds = NewMusic.seeds(tracks: [air, moby], history: listen(air, daysAgo: 2, n: 20) + listen(moby, daysAgo: 2, n: 2), followed: [], now: now)
        let genres = NewMusic.genres(tracks: [air, moby], history: listen(air, daysAgo: 2, n: 20))
        var items = [item(.track, "Sexy Boy", "Air", album: "Moon Safari", daysAgo: 9000, albumId: 1),
                     item(.track, "Sexy Boy (Live)", "Air", album: "Live", daysAgo: 3000, albumId: 2)]
        for i in 0..<6 { items.append(item(.track, "Air song \(i)", "Air", album: "A\(i)", daysAgo: 100, albumId: 10 + i)) }
        items.append(item(.track, "Air twin", "Air", album: "A0", daysAgo: 100, albumId: 10))
        items.append(item(.track, "Moby song", "Moby", album: "M", daysAgo: 100, genre: "Rock", albumId: 99))
        let picks = NewMusic.songs(items, seeds: seeds, library: [air, moby], genres: genres, now: now)
        XCTAssertFalse(picks.contains { NewMusic.base($0.song.name) == "sexy boy" }, "a song already here (or a version of it) is not recommended")
        XCTAssertEqual(picks.filter { $0.song.artist == "Air" }.count, 3, "at most three songs per artist")
        XCTAssertEqual(picks.first?.song.artist, "Air", "the most listened artist leads")
        XCTAssertTrue(picks.contains { $0.song.artist == "Moby" })
        XCTAssertFalse(picks.contains { $0.song.name == "Air twin" }, "one song per album")
    }

    func testTheCatalogueClientBatchesArtistsAndSendsOnlyNames() async throws {
        let http = FakeHTTP()
        http.on("entity=musicArtist", #"{"results":[{"wrapperType":"artist","artistName":"Air","artistId":42}]}"#)
        http.on("lookup?id=42", #"{"results":[{"wrapperType":"artist","artistName":"Air","artistId":42},{"wrapperType":"collection","collectionName":"Fresh - Single","artistName":"Air","artistId":42,"collectionId":7,"releaseDate":"2026-12-12T08:00:00Z","trackCount":1,"collectionViewUrl":"https://music.apple.com/album/7"}]}"#)
        let c = ITunesDiscoveryClient(getter: PoliteGetter(name: "Apple iTunes Search", http: http, cache: nil, limiter: nil, headers: [:]))
        let id = try await c.artistId("Air")
        XCTAssertEqual(id, 42)
        let albums = try await c.albums(artistIds: [42])
        XCTAssertEqual(albums.map(\.name), ["Fresh - Single"]); XCTAssertEqual(albums.first?.albumURL, "https://music.apple.com/album/7")
        XCTAssertTrue(http.requests[0].absoluteString.contains("term=Air"))
        XCTAssertTrue(http.requests[1].absoluteString.contains("entity=album"))
    }

    func testFollowsAreStoredAndKeptByBackupsAndOlderLibrariesOpen() throws {
        var snap = LibrarySnapshot()
        snap.followedArtists = [FollowedArtist(name: "Air")]
        let back = try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: JSONEncoder.seemless.encode(snap))
        XCTAssertEqual(back.followedArtists.map(\.key), ["air"])
        let old = try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: Data(#"{"schemaVersion":4,"tracks":[]}"#.utf8))
        XCTAssertTrue(old.followedArtists.isEmpty)
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let store = try LibraryStore(directory: d)
        store.follow("Air"); store.follow(" air "); store.follow("Moby", catalogueId: 5)
        XCTAssertEqual(store.followedArtists.map(\.name), ["Air", "Moby"])
        XCTAssertTrue(store.isFollowing("AIR"))
        store.unfollow("Air")
        XCTAssertFalse(store.isFollowing("Air")); XCTAssertEqual(store.followedArtists.first?.catalogueId, 5)
    }
}
