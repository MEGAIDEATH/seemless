import XCTest
@testable import SeemlessCore

/// Following, Featured, Latest Songs and the catalogue half of the artist page.
final class DiscoveryFeedTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_798_000_000)   // 2026-12-22

    private func iso(_ daysAgo: Double) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * 86_400)) }
    private func item(_ kind: CatalogueItem.Kind, _ name: String, _ artist: String, artistId: Int? = nil, album: String? = nil, daysAgo: Double, count: Int? = nil, id: Int, albumId: Int? = nil,
                      explicit: Bool? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: kind, name: name)
        i.artist = artist; i.artistId = artistId; i.album = album ?? name; i.releaseDate = iso(daysAgo); i.trackCount = count; i.explicit = explicit
        if kind == .track { i.trackId = id; i.albumId = albumId } else { i.albumId = id }
        return i
    }
    private func track(_ title: String, _ artist: String, album: String, plays: Int = 0) -> Track {
        var t = Track(fileName: title, title: title, artist: artist, album: album, durationMs: 200_000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
        t.playCount = plays
        return t
    }

    // MARK: Following

    func testFollowingShowsOnlyFollowedArtists() {
        let f = [FollowedArtist(name: "Air", catalogueId: 7), FollowedArtist(name: "Moby"), FollowedArtist(name: "Nobody Known")]
        let feed = FollowingFeed.build(followed: f, ids: ["moby": 9], albums: [
            item(.album, "Fresh", "Air", artistId: 7, daysAgo: 5, count: 11, id: 1), item(.album, "One - Single", "Air", artistId: 7, daysAgo: 40, count: 1, id: 2),
            item(.album, "Announced", "Air", artistId: 7, daysAgo: -9, count: 9, id: 3), item(.album, "Fresh", "Air", artistId: 7, daysAgo: 5, count: 11, id: 4),
            item(.album, "Reprise", "Moby", artistId: 9, daysAgo: 900, count: 14, id: 5),
            item(.album, "Other Air", "Air", artistId: 1234, daysAgo: 1, count: 10, id: 6), item(.album, "Stranger", "Somebody Else", artistId: 55, daysAgo: 1, count: 10, id: 7),
        ], songs: [
            item(.track, "Single Song", "Air", artistId: 7, daysAgo: 40, id: 100, albumId: 2), item(.track, "On Fresh", "Air", artistId: 7, daysAgo: 5, id: 101, albumId: 1),
            item(.track, "Stranger Song", "Somebody Else", artistId: 55, daysAgo: 2, id: 102, albumId: 7), item(.track, "Ancient", "Moby", artistId: 9, daysAgo: 900, id: 103, albumId: 5),
        ], log: FollowingLog(), now: now)
        XCTAssertEqual(feed.updates.map(\.artist.name), ["Air", "Moby"], "the newest release first; nobody who is not followed")
        XCTAssertEqual(feed.quiet.map(\.name), ["Nobody Known"], "said openly instead of filling in something else")
        XCTAssertEqual(feed.updates[0].releases.map(\.item.name), ["Fresh", "One - Single"], "no pre-order, no second edition, no other artist of the same name")
        XCTAssertEqual(feed.updates[0].latestAlbum?.item.name, "Fresh")
        XCTAssertEqual(feed.updates[0].latestSingle?.item.name, "One - Single")
        XCTAssertEqual(feed.updates[0].songs.map(\.name), ["Single Song"], "songs of the newest release are behind it")
        XCTAssertEqual(feed.updates[1].songs, [])
        XCTAssertEqual(feed.recent(now: now).map(\.item.name), ["Fresh", "One - Single"], "an old album is no recent release")
    }

    func testNewMeansNotSeenOnAnEarlierVisit() {
        let f = [FollowedArtist(name: "Air", catalogueId: 7)]
        var albums = [item(.album, "Two Weeks", "Air", artistId: 7, daysAgo: 10, count: 11, id: 1), item(.album, "Spring", "Air", artistId: 7, daysAgo: 100, count: 11, id: 2)]
        var log = FollowingLog()
        func feed() -> FollowingFeed { FollowingFeed.build(followed: f, ids: [:], albums: albums, songs: [], log: log, now: now) }
        XCTAssertEqual(feed().updates[0].releases.map(\.isNew), [true, false], "on the first visit only what is really recent")
        log.visited(feed())
        XCTAssertFalse(feed().updates[0].hasNew, "seen last time")
        albums.append(item(.album, "Late Find", "Air", artistId: 7, daysAgo: 30, count: 3, id: 3))
        XCTAssertEqual(feed().recent(now: now).map(\.item.name), ["Late Find", "Two Weeks", "Spring"], "what is new since the last visit comes first")
        XCTAssertEqual(try JSONDecoder.seemless.decode(FollowingLog.self, from: JSONEncoder.seemless.encode(log)), log)
        log.keep(only: [])
        XCTAssertEqual(log.artists, [])
    }

    // MARK: New

    func testLatestSongsAreRecentAndNotOwned() {
        let lib = [track("Owned", "Air", album: "A")]
        let seeds = NewMusic.seeds(tracks: lib, history: [], followed: [FollowedArtist(name: "Moby")], now: now)
        var items = [item(.track, "Owned", "Air", daysAgo: 3, id: 1, albumId: 1), item(.track, "Old", "Air", daysAgo: 400, id: 2, albumId: 2), item(.track, "Soon", "Air", daysAgo: -3, id: 3, albumId: 3),
                     item(.track, "Stranger", "Somebody Else", daysAgo: 1, id: 4, albumId: 4), item(.track, "Moby New", "Moby", daysAgo: 1, id: 5, albumId: 5)]
        for i in 0..<5 { items.append(item(.track, "Air \(i)", "Air", daysAgo: Double(10 + i), id: 10 + i, albumId: 20)) }
        let list = NewMusic.latestSongs(items, seeds: seeds, library: OwnedSongs(lib), now: now)
        XCTAssertEqual(list.map(\.song.name), ["Moby New", "Air 0", "Air 1"], "newest first, at most two of one release")
    }

    func testFeaturedChangesFromDayToDayButNotDuringTheDay() {
        let artists = (0..<9).map { "Artist \($0)" }
        let seeds = artists.enumerated().map { NewMusic.Seed(name: $1, key: TextKey.fold($1), weight: Double(20 - $0), followed: false, inLibrary: true) }
        let releases = artists.enumerated().map { NewMusic.Release(album: item(.album, "Album \($0)", $1, daysAgo: 20, count: 10, id: $0 + 1), date: now.addingTimeInterval(-20 * 86_400), isNew: true, reason: "") }
        var log = NewMusic.FeatureLog()
        let first = NewMusic.featured(releases: releases, songs: [], seeds: seeds, log: &log, now: now, limit: 4)
        XCTAssertEqual(first.map(\.item.artist), ["Artist 0", "Artist 1", "Artist 2", "Artist 3"], "the artists listened to most")
        XCTAssertEqual(first[0].label, "New Album")
        XCTAssertEqual(NewMusic.featured(releases: releases, songs: [], seeds: seeds, log: &log, now: now.addingTimeInterval(3600), limit: 4), first, "the same all day")
        XCTAssertEqual(log.days["album:1"], 1, "a second look on the same day does not count")
        let next = NewMusic.featured(releases: releases, songs: [], seeds: seeds, log: &log, now: now.addingTimeInterval(86_400), limit: 4)
        XCTAssertTrue(Set(next.map(\.id)).isDisjoint(with: first.map(\.id)), "the next day shows others")
    }

    func testFinishedAlbumsCountForAnArtist() {
        let songs = (0..<5).map { track("S\($0)", "Air", album: "Moon Safari") }, one = track("M", "Moby", album: "Play")
        func listen(_ t: Track, _ n: Int) -> ListenRecord {
            ListenRecord(trackKey: t.title, title: t.title, artist: t.artist, album: t.album, albumArtist: nil, genre: nil, startedAt: Int64(now.timeIntervalSince1970 - Double(n) * 600) * 1000,
                         utcOffsetSeconds: 0, listenedMs: 200_000, durationMs: 200_000, completed: true, skipped: false, localTrackId: t.id)
        }
        let h = songs.enumerated().map { listen($1, $0) } + (0..<5).map { listen(one, $0 + 10) }
        let seeds = NewMusic.seeds(tracks: songs + [one], history: h, followed: [], now: now)
        XCTAssertGreaterThan(seeds.first { $0.name == "Air" }!.weight, seeds.first { $0.name == "Moby" }!.weight + 1.5, "a whole album counts more than one song on repeat")
    }

    // MARK: artist page

    func testArtistPageJoinsTheLibraryAndTheCatalogue() {
        let mine = [track("Sexy Boy", "Air", album: "Moon Safari", plays: 2), track("La Femme d'Argent", "Air", album: "Moon Safari", plays: 9), track("Rarity", "Air", album: "Bootleg")]
        let idx = LibraryIndex(tracks: mine)
        let c = ArtistCatalogue.make(albums: Array(idx.albums.values), tracks: mine, discography: [
            item(.album, "Moon Safari (Remastered)", "Air", daysAgo: 9000, count: 10, id: 1), item(.album, "Late - Single", "Air", daysAgo: 5, count: 1, id: 2),
            item(.album, "Pocket Symphony", "Air", daysAgo: 300, count: 12, id: 3, explicit: false), item(.album, "Pocket Symphony", "Air", daysAgo: 300, count: 12, id: 4, explicit: true),
            item(.album, "Next Year", "Air", daysAgo: -40, count: 12, id: 5),
        ], popular: [
            item(.track, "Kelly Watch the Stars", "Air", album: "Moon Safari", daysAgo: 9000, id: 10), item(.track, "Sexy Boy", "Air", album: "Moon Safari", daysAgo: 9000, id: 11),
        ], now: now)
        XCTAssertEqual(c.newest?.title, "Pocket Symphony", "the newest album: not a single, not a pre-order")
        XCTAssertEqual(c.newest?.item?.albumId, 4, "the explicit edition stands for both")
        XCTAssertEqual(c.albums.map(\.title), ["Late - Single", "Pocket Symphony", "Moon Safari", "Bootleg"], "newest first, undated last, each once")
        XCTAssertNotNil(c.albums[2].local, "the edition in the library is found")
        XCTAssertNil(c.albums[1].local)
        XCTAssertEqual(c.topSongs.map(\.title), ["Sexy Boy", "La Femme d'Argent", "Rarity", "Kelly Watch the Stars"], "songs that can be played first")
        XCTAssertEqual(c.topSongs.map { $0.local != nil }, [true, true, true, false])

        let offline = ArtistCatalogue.make(albums: Array(idx.albums.values), tracks: mine, discography: [], popular: [], now: now)
        XCTAssertEqual(offline.topSongs.first?.title, "La Femme d'Argent")
        XCTAssertEqual(offline.albums.count, 2)
    }

    func testArtistPictureComesFromTheLinkPreviewAndIsNeverACover() async throws {
        let photo = "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages126/v4/aa/bb/x.png/1200x630cw.png"
        XCTAssertEqual(AppleArtistPictures.parse("<html><meta property=\"og:image\" content=\"\(photo)\"></html>"), "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages126/v4/aa/bb/x.png/{w}x{h}cc.jpg")
        XCTAssertNil(AppleArtistPictures.parse("<meta property=\"og:image\" content=\"https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/aa/cover.jpg/1200x630bf-60.jpg\">"), "an album cover is no picture of the artist")
        XCTAssertNil(AppleArtistPictures.parse("<meta property=\"og:image\" content=\"https://music.apple.com/assets/meta/apple-music.png\">"))
        XCTAssertNil(AppleArtistPictures.parse("<meta property=\"og:image\" content=\"https://example.com/AMCArtistImages/1x1.jpg\">"))
        let http = FakeHTTP(); http.on("music.apple.com/de/artist/7", "<meta content=\"\(photo)\" property=\"og:image\">")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = AppleArtistPictures(http: http, cache: ResponseCache(directory: dir), country: "DE", interval: 0)
        let found = try await p.picture(artistId: 7)
        XCTAssertEqual(AppleArtistPictures.url(found!, width: 1500, height: 1500)?.lastPathComponent, "1500x1500cc.jpg")
        _ = try await p.picture(artistId: 7)
        XCTAssertEqual(http.requests.count, 1, "asked once")
    }

    func testSimilarArtists() async throws {
        let http = FakeHTTP()
        http.on("labs.api.listenbrainz.org", #"[{"artist_mbid":"cc197bad-dc9c-440d-a5b5-d52ba2e14234","name":"Coldplay","score":10,"reference_mbid":"x"},{"artist_mbid":"a74b1b7f-71a5-4011-9441-d0b5e4122711","name":"Radiohead","score":90}]"#)
        let c = ListenBrainzSimilar(getter: PoliteGetter(name: "ListenBrainz", http: http, cache: nil, limiter: nil, headers: [:]))
        let list = try await c.similar(to: "8f6bd1e4-fbe1-4f50-aa9b-94c450ec0f11")
        XCTAssertEqual(list.map(\.name), ["Radiohead", "Coldplay"], "the closest first")
        let none = try await c.similar(to: "not an id")
        XCTAssertEqual(none, [])
        let merged = SimilarArtist.merge([list, [SimilarArtist(name: "radiohead", source: "Last.fm"), SimilarArtist(name: "The Smile", source: "Last.fm")]], of: "Coldplay")
        XCTAssertEqual(merged.map(\.name), ["Radiohead", "The Smile"])
    }
}
