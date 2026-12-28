import XCTest
@testable import SeemlessCore

private final class FakeWeb: HTTPFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    var answer: (String) -> (Any?, Int)
    init(_ a: @escaping (String) -> (Any?, Int)) { answer = a }
    var asked: [String] { lock.lock(); defer { lock.unlock() }; return log }
    private func note(_ s: String) { lock.lock(); log.append(s); lock.unlock() }
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        note(url.absoluteString)
        let (o, code) = answer(url.absoluteString)
        return (try o.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data(), code)
    }
}
private let now = Date(timeIntervalSince1970: 1_790_000_000)   // 2026-09-21
private func day(_ d: Int) -> String { let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; return f.string(from: now.addingTimeInterval(Double(d) * 86_400)) }
private func artistRow(_ id: Int, _ name: String, art: Bool = true) -> [String: Any] {
    var a: [String: Any] = ["name": name, "genreNames": ["Ambient", "Music"], "url": "https://music.apple.com/us/artist/x/\(id)"]
    if art { a["artwork"] = ["url": "https://is1-ssl.mzstatic.com/a\(id)/{w}x{h}bb.jpg", "width": 1000, "height": 1000] }
    return ["id": String(id), "type": "artists", "attributes": a]
}
private func albumRow(_ id: Int, _ name: String, _ date: String, single: Bool = false) -> [String: Any] {
    ["id": String(id), "type": "albums", "attributes": ["name": name, "artistName": "Ada", "releaseDate": date, "genreNames": ["Music", "Ambient"], "trackCount": single ? 1 : 9, "isSingle": single,
        "isCompilation": false, "url": "https://music.apple.com/us/album/x/\(id)", "contentRating": "explicit", "artwork": ["url": "https://is1-ssl.mzstatic.com/\(id)/{w}x{h}bb.jpg"]] as [String: Any]]
}

final class AppleMusicAPITests: XCTestCase {
    private func api(_ w: FakeWeb, cache: ResponseCache? = nil) -> AppleMusicAPI {
        AppleMusicAPI(getter: PoliteGetter(name: "Apple Music", http: w, cache: cache, limiter: nil, headers: [:], retries: 0), storefront: "DE")
    }

    func testReleasesAndSongsAreRead() async throws {
        let w = FakeWeb { u in
            if u.contains("top-songs") {
                return (["data": [["id": "7", "type": "songs", "attributes": ["name": "Tide", "artistName": "Ada", "albumName": "Sea", "durationInMillis": 201_000, "trackNumber": 2, "discNumber": 1,
                    "url": "https://music.apple.com/de/album/tide/55?i=7", "genreNames": ["Ambient"]]], ["id": "x", "type": "songs"], ["id": "9", "type": "music-videos", "attributes": ["name": "V"]]]], 200)
            }
            return (["data": [albumRow(1, "Sea", "2026-09-01"), albumRow(2, "Wave", "2026-08-01", single: true), albumRow(3, "Foam - EP", "2026-07-01")]], 200)
        }
        let a = try await api(w).releases(.fullAlbums, artistId: 42).items
        XCTAssertEqual(a.map(\.name), ["Sea", "Wave", "Foam - EP"]); XCTAssertEqual(a.map(\.releaseType), [.album, .single, .ep])
        XCTAssertEqual(a[0].artistId, 42); XCTAssertEqual(a[0].genre, "Ambient"); XCTAssertEqual(a[0].explicit, true)
        XCTAssertEqual(a[0].artwork(pixels: 600), "https://is1-ssl.mzstatic.com/1/600x600bb.jpg")
        let s = try await api(w).topSongs(artistId: 42).items
        XCTAssertEqual(s.count, 1, "rows that cannot be read or are something else are left out")
        XCTAssertEqual(s[0].trackId, 7); XCTAssertEqual(s[0].albumId, 55); XCTAssertEqual(s[0].durationMs, 201_000)
        XCTAssertTrue(w.asked[0].hasPrefix("https://api.music.apple.com/v1/catalog/de/artists/42/view/full-albums?limit="), w.asked[0])
    }

    func testSimilarArtistsPagesDuplicatesAndPictures() async throws {
        let w = FakeWeb { u in
            u.contains("offset=2") ? (["data": [artistRow(2, "Two"), artistRow(4, "Four", art: false)]], 200)
                : (["data": [artistRow(1, "Self"), artistRow(2, "Two"), artistRow(3, "Three"), artistRow(3, "Three")], "next": "/v1/catalog/de/artists/1/view/similar-artists?offset=2"], 200)
        }
        let one = try await api(w).similarArtists(artistId: 1)
        XCTAssertEqual(one.items.map(\.id), [2, 3], "never the artist themself, nobody twice"); XCTAssertNotNil(one.next)
        let two = try await api(w).similarArtists(artistId: 1, next: one.next, after: one.items)
        XCTAssertEqual(two.items.map(\.id), [4]); XCTAssertNil(two.next); XCTAssertNil(two.items[0].artwork)
        let s = SimilarArtist(one.items[0])
        XCTAssertEqual(s.basis, .appleMusic); XCTAssertEqual(s.catalogueId, 2); XCTAssertEqual(s.artwork, "https://is1-ssl.mzstatic.com/a2/{w}x{h}bb.jpg")
    }

    func testSimilarArtistsAreCachedAndSurviveAnOutage() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), cache = ResponseCache(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = FakeWeb { _ in (["data": [artistRow(2, "Two")]], 200) }
        _ = try await api(w, cache: cache).similarArtists(artistId: 1)
        w.answer = { _ in (nil, 500) }
        let again = try await api(w, cache: cache).similarArtists(artistId: 1).items
        XCTAssertEqual(again.map(\.name), ["Two"]); XCTAssertEqual(w.asked.count, 1, "the second time comes from the device")
    }

    func testWithoutATokenItSaysSoAndForeignPagesAreNotFollowed() async throws {
        let w = FakeWeb { _ in (nil, 401) }
        do { _ = try await api(w).similarArtists(artistId: 1); XCTFail("an answer without a token") } catch { XCTAssertEqual(error as? OnlineError, .unavailable("Apple Music", 401)) }
        w.answer = { _ in (["data": [Any](), "next": "https://elsewhere.example/x"], 200) }
        let p = try await api(w).similarArtists(artistId: 1)
        XCTAssertNil(p.next)
        _ = try await api(w).similarArtists(artistId: 1, next: "https://elsewhere.example/x")
        XCTAssertTrue(w.asked.allSatisfy { $0.hasPrefix("https://api.music.apple.com/v1/catalog/") })
    }

    func testRecentReleasesJoinTheViews() async throws {
        let w = FakeWeb { u in
            if u.contains("latest-release") { return (["data": [albumRow(1, "Sea", "2026-09-01")]], 200) }
            if u.contains("singles") { return (nil, 404) }   // this artist has none
            return (["data": [albumRow(1, "Sea", "2026-09-01"), albumRow(2, "Old", "2020-01-01")]], 200)
        }
        let r = try await api(w).recentReleases(artistId: 42)
        XCTAssertEqual(r.map(\.albumId), [1, 2])
    }

    func testFallbackByGenreIsMarkedAndNeverUnrelated() {
        let known = [SimilarArtist.Known(name: "Ada", genres: ["Ambient"]), .init(name: "Bo", genres: ["Dark Ambient"]), .init(name: "Cy", genres: ["Ambient"], catalogueId: 5),
                     .init(name: "Superstar", genres: ["Pop"]), .init(name: "MC", genres: ["Rap"]), .init(name: "Vague", genres: ["Electronic"]), .init(name: "cy", genres: ["Ambient"])]
        let l = SimilarArtist.byGenre(of: "Ada", genres: ["Ambient"], among: known)
        XCTAssertEqual(l.map(\.name), ["Cy", "Bo"]); XCTAssertTrue(l.allSatisfy { $0.basis == .genre }); XCTAssertEqual(l[0].catalogueId, 5)
        XCTAssertTrue(SimilarArtist.byGenre(of: "Ada", genres: ["Electronic"], among: known).isEmpty, "a broad genre proves nothing")
        XCTAssertTrue(SimilarArtist.byGenre(of: "Ada", genres: [], among: known).isEmpty)
    }

    func testLinks() {
        XCTAssertEqual(AppleMusicLink("https://music.apple.com/us/album/sea/55?i=7")?.target, .song(7, album: 55))
        XCTAssertEqual(AppleMusicLink(" https://music.apple.com/de/album/sea/55 ")?.target, .album(55))
        XCTAssertEqual(AppleMusicLink("https://music.apple.com/us/artist/ada/42")?.target, .artist(42))
        XCTAssertEqual(AppleMusicLink("https://itunes.apple.com/us/album/sea/id55")?.target, .album(55))
        XCTAssertEqual(AppleMusicLink("https://music.apple.com/gb/song/tide/7")?.country, "gb")
        for s in ["https://music.apple.com/us/playlist/x/pl.123", "https://music.apple.com.evil.example/us/album/a/1", "https://example.com/album/a/1", "ada", ""] { XCTAssertNil(AppleMusicLink(s), s) }
    }
}

final class ReleaseMonitorTests: XCTestCase {
    private let ada = FollowedArtist(name: "Ada", catalogueId: 42, followedAt: now.addingTimeInterval(-10 * 86_400))
    private func album(_ id: Int, _ name: String, _ d: Int, artistId: Int? = 42) -> CatalogueItem {
        var i = CatalogueItem(kind: .album, name: name); i.albumId = id; i.artist = "Ada"; i.artistId = artistId; i.releaseDate = day(d); return i
    }

    func testTheFirstLookOnlyTakesStock() {
        var m = ReleaseMonitor()
        let new = m.record(ada, catalogueId: 42, releases: [album(1, "Old", -400), album(2, "Before following", -20), album(3, "Since following", -3)], now: now)
        XCTAssertEqual(new.map(\.item.name), ["Since following"])
        XCTAssertTrue(m.record(ada, catalogueId: 42, releases: [album(1, "Old", -400), album(2, "Before following", -20), album(3, "Since following", -3)], now: now).isEmpty)
    }

    func testNewReleasesOnceWhateverTheEdition() {
        var m = ReleaseMonitor()
        m.record(ada, catalogueId: 42, releases: [album(1, "Old", -400)], now: now)
        let later = now.addingTimeInterval(86_400)
        let new = m.record(ada, catalogueId: 42, releases: [album(1, "Old", -400), album(5, "Sea (Explicit)", 0), album(6, "Sea", 0), album(7, "Wave - Single", 1), album(8, "Not out", 9),
                                                            album(9, "Reissue of 1999", -9_000), album(10, "Someone else’s", 0, artistId: 77)], now: later)
        XCTAssertEqual(new.map(\.item.name), ["Wave - Single", "Sea (Explicit)"])
        XCTAssertEqual(m.record(ada, catalogueId: 42, releases: [album(8, "Not out", 9)], now: now.addingTimeInterval(9.5 * 86_400)).map(\.item.albumId), [8], "an announced release is new on its day")
        XCTAssertEqual(m.found.count, 3)
        m.keep(only: []); XCTAssertTrue(m.found.isEmpty); XCTAssertNil(m.lastChecked(ada.key))
    }

    func testOnlyDueArtistsAreAskedAndFailuresWaitLonger() {
        let bo = FollowedArtist(name: "Bo", followedAt: now), all = [ada, bo]
        var m = ReleaseMonitor()
        XCTAssertEqual(m.due(all, now: now).count, 2); XCTAssertEqual(m.due(all, now: now, limit: 1).count, 1)
        m.record(ada, catalogueId: 42, releases: [album(1, "Recent", -30)], now: now)
        m.failed(bo, now: now)
        XCTAssertTrue(m.due(all, now: now.addingTimeInterval(1_800)).isEmpty)
        XCTAssertEqual(m.due(all, now: now.addingTimeInterval(3_700)).map(\.name), ["Bo"])
        m.failed(bo, now: now.addingTimeInterval(3_700))
        XCTAssertTrue(m.due(all, now: now.addingTimeInterval(3_700 + 3_700)).isEmpty, "the second wait is longer")
        XCTAssertEqual(m.due([ada], now: now.addingTimeInterval(13 * 3_600)).count, 1)
        // nothing in two years: once a day is enough
        m.record(ada, catalogueId: 42, releases: [album(1, "Ancient", -3_000)], now: now)
        var quiet = ReleaseMonitor(); quiet.record(ada, catalogueId: 42, releases: [album(1, "Ancient", -3_000)], now: now)
        XCTAssertTrue(quiet.due([ada], now: now.addingTimeInterval(13 * 3_600)).isEmpty)
        XCTAssertEqual(quiet.due([ada], now: now.addingTimeInterval(-3_600)).count, 1, "a clock set back does not stop the checks")
    }

    func testBackgroundRuns() {
        var m = ReleaseMonitor()
        XCTAssertNil(m.nextBackgroundRun([], now: now))
        XCTAssertEqual(m.nextBackgroundRun([ada], now: now), now.addingTimeInterval(4 * 3_600))
        m.record(ada, catalogueId: 42, releases: [album(1, "Recent", -30)], now: now)
        XCTAssertEqual(m.nextBackgroundRun([ada], now: now), now.addingTimeInterval(12 * 3_600))
    }

    func testNoticesAreGroupedAndToldOnce() throws {
        var m = ReleaseMonitor()
        m.record(ada, catalogueId: 42, releases: [], now: now)
        XCTAssertNil(m.notice())
        m.record(ada, catalogueId: 42, releases: [album(5, "Sea", 0)], now: now)
        XCTAssertEqual(m.notice()?.title, "New album from an artist you follow."); XCTAssertEqual(m.notice()?.body, "Ada: Sea")
        m.told(m.notice()!.ids); XCTAssertNil(m.notice())
        m.record(ada, catalogueId: 42, releases: [album(6, "Wave - Single", 0)], now: now)
        XCTAssertEqual(m.notice()?.title, "New single from an artist you follow."); XCTAssertEqual(m.notice()?.body, "Ada: Wave")
        m.record(ada, catalogueId: 42, releases: (10..<14).map { album($0, "Album \($0)", 0) }, now: now)
        XCTAssertEqual(m.notice()?.title, "5 new releases from Ada."); XCTAssertTrue(m.notice()!.body.hasSuffix("and 2 more"))
        XCTAssertEqual(try JSONDecoder.seemless.decode(ReleaseMonitor.self, from: JSONEncoder.seemless.encode(m)), m)
    }

    func testAutomaticAcquisitionKeepsToThePermissions() {
        var m = ReleaseMonitor()
        m.record(ada, catalogueId: 42, releases: [album(5, "Sea", 0), album(6, "Wave - Single", 0)], now: now)
        XCTAssertTrue(m.toAdd(.init()).isEmpty); XCTAssertTrue(m.toDownload(.init(), now: now).isEmpty, "nothing without permission")
        XCTAssertEqual(m.toDownload(.init(download: true, singles: false), now: now).map(\.type), [.album])
        XCTAssertEqual(m.toDownload(.init(download: true, albums: false), now: now).map(\.type), [.single])
        XCTAssertEqual(m.toAdd(.init(appleMusic: true)).count, 2)
        let id = m.found.first { $0.type == .album }!.id
        m.update(id) { $0.download = .unavailable; $0.attempts = 1; $0.lastAttempt = now }
        XCTAssertEqual(m.toDownload(.init(download: true), now: now).count, 1)
        XCTAssertEqual(m.toDownload(.init(download: true), now: now.addingTimeInterval(4 * 86_400)).count, 2, "asked again after some days")
        m.update(id) { $0.download = .queued }
        XCTAssertEqual(m.toDownload(.init(download: true), now: now.addingTimeInterval(4 * 86_400)).count, 1)
    }
}

final class PlaylistSuggestionTests: XCTestCase {
    private func song(_ title: String, _ artist: String, _ genre: String?, plays: Int = 0) -> Track {
        var t = Track(fileName: title, title: title, artist: artist, album: "\(artist) album", albumArtist: artist, durationMs: 200_000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1, addedAt: now)
        t.genre = genre; t.playCount = plays; return t
    }
    private lazy var seeds = [song("One", "Ada", "Ambient"), song("Two", "Ada", "Ambient")]
    private lazy var others = [song("Three", "Ada", "Ambient"), song("Four", "Bo", "Drone"), song("Rap", "MC", "Hip-Hop/Rap", plays: 500), song("Loud", "Ada", "Metal"),
                               song("Untagged", "Nobody", nil), song("Close", "Cy", "Dark Ambient")]
    private func input(_ f: SuggestionFeedback = .init()) -> PlaylistSuggestions.Input {
        let lib = seeds + others
        return .init(seeds: seeds, taken: Set(seeds.map(\.id)), library: lib, available: Set(lib.map(\.id)), similar: ["ada": ["cy", "dee"]], feedback: f, now: now)
    }
    private func titles(_ l: [PlaylistSuggestions.Local]) -> Set<String> { Set(l.compactMap { s in others.first { $0.id == s.trackId }?.title }) }

    func testOnlyWhatGoesWithThePlaylist() {
        let l = PlaylistSuggestions.local(input())
        XCTAssertEqual(titles(l), ["Three", "Four", "Close"], "no rap however often it is played, no metal by the same artist, nothing unknown")
        XCTAssertEqual(l.first { $0.trackId == others[5].id }?.reason, "Similar to Ada")
        XCTAssertTrue(PlaylistSuggestions.local(.init(seeds: [], taken: [], library: others, available: Set(others.map(\.id)))).isEmpty)
        var i = input(); i.available.remove(others[0].id); i.preferences.excludedArtistKeys = ["bo"]
        XCTAssertEqual(titles(PlaylistSuggestions.local(i)), ["Close"], "missing files and excluded artists stay out")
    }

    func testIgnoredSongsStayAwayAndTasteIsLearned() throws {
        var f = SuggestionFeedback()
        f.ignore(artist: "Bo", title: "Four", genre: "Drone")
        XCTAssertEqual(titles(PlaylistSuggestions.local(input(f))), ["Three", "Close"])
        var g = SuggestionFeedback()
        for n in 0..<6 { g.added(artist: "Bo", title: "x\(n)", genre: "Drone") }
        func score(_ f: SuggestionFeedback) -> Double { PlaylistSuggestions.local(input(f)).first { $0.trackId == others[1].id }!.score }
        XCTAssertGreaterThan(score(g), score(.init()))
        XCTAssertEqual(try JSONDecoder.seemless.decode(SuggestionFeedback.self, from: JSONEncoder.seemless.encode(f)), f)
    }

    func testCatalogueSongsAreFilteredByTheSameRules() {
        func item(_ id: Int, _ name: String, _ artist: String, _ genre: String) -> CatalogueItem {
            var i = CatalogueItem(kind: .track, name: name); i.trackId = id; i.artist = artist; i.genre = genre; i.durationMs = 200_000; return i
        }
        let l = PlaylistSuggestions.catalogue([item(1, "One", "Ada", "Ambient"), item(2, "New", "Ada", "Ambient"), item(3, "Party", "Ada", "Dance"), item(4, "Hit", "Superstar", "Ambient"),
                                               item(5, "Far", "Dee", "Drone"), item(6, "New", "Ada", "Ambient")], input())
        XCTAssertEqual(l.map(\.item.trackId), [2, 5], "nothing owned, of another genre, by unrelated artists, or twice")
        XCTAssertEqual(l.map(\.reason), ["More by Ada", "Similar to Ada"])
    }
}

final class FreeMusicTests: XCTestCase {
    func testPopularSongsAreOnlyThoseThatCanBeDownloaded() async throws {
        func row(_ id: String, _ title: String, downloadable: Bool = true, verified: Bool = true, seconds: Int = 200) -> [String: Any] {
            ["id": id, "title": title, "duration": seconds, "genre": "Electronic", "is_downloadable": downloadable, "user": ["name": "Ada", "is_verified": verified]]
        }
        let w = FakeWeb { u in u.contains("allTime") ? (["data": [row("1", "Song"), row("5", "Older")]], 200) : (["data": [row("1", "Song"), row("2", "Stream", downloadable: false), row("3", "Fake", verified: false), row("4", "Jingle", seconds: 9)]], 200) }
        let g = PoliteGetter(name: "Audius", http: w, cache: nil, limiter: nil, headers: [:], retries: 0)
        let s = try await FreeMusicService(audius: AudiusSource(getter: g), archive: InternetArchiveSource(getter: g)).popularSongs()
        XCTAssertEqual(s.map(\.item.name), ["Song", "Older"])
        let plan = DownloadPlan(scope: .song, title: "Song", entries: [s[0].entry], unreachable: [])
        XCTAssertEqual(plan.available.count, 1); XCTAssertEqual(s[0].candidate.source, "audius")
    }

    func testAReleaseWithSeveralFilesOfASong() async throws {
        let meta: [String: Any] = ["identifier": "rel", "title": "Sea", "creator": "Ada", "licenseurl": "https://creativecommons.org/licenses/by/4.0/", "collection": ["netlabels"], "subject": "ambient; my cat; drone", "year": "2012"]
        let files: [[String: Any]] = [["name": "01.flac", "source": "original", "format": "Flac", "title": "Tide", "length": "200", "size": "9000000"],
                                      ["name": "01.mp3", "source": "derivative", "original": "01.flac", "format": "VBR MP3", "length": "200", "size": "4000000"],
                                      ["name": "02.flac", "source": "original", "format": "Flac", "title": "Foam", "length": "100", "size": "5000000"]]
        let w = FakeWeb { u in u.contains("/metadata/") ? (["metadata": meta, "files": files], 200) : (["response": ["docs": [meta, ["identifier": "no", "title": "X", "creator": "Y", "collection": ["netlabels"]]]]], 200) }
        let g = PoliteGetter(name: "Archive", http: w, cache: nil, limiter: nil, headers: [:], retries: 0), f = FreeMusicService(audius: AudiusSource(getter: g), archive: InternetArchiveSource(getter: g))
        let r = try await f.releases(matching: "ambient")
        XCTAssertEqual(r.map(\.id), ["rel"], "without a free licence it is not listed"); XCTAssertEqual(r[0].genres, ["Ambient", "Drone"])
        let s = try await f.songs(of: r[0])
        XCTAssertEqual(s.map(\.item.name), ["Tide", "Foam"]); XCTAssertEqual(s.map(\.item.trackNumber), [1, 2]); XCTAssertEqual(s[0].candidate.kind, .flac); XCTAssertEqual(s[0].item.album, "Sea")
    }
}

final class CatalogueProfileTests: XCTestCase {
    private func album(_ id: Int, _ name: String, _ date: String, genre: String? = nil, art: String? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: .album, name: name); i.albumId = id; i.artist = "Ada"; i.artistId = 1; i.releaseDate = date; i.collectionType = "Album"; i.trackCount = 9; i.genre = genre; i.artworkURL = art
        return i
    }
    private func song(_ id: Int, _ name: String, genre: String? = nil, art: String? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: name); i.trackId = id; i.artist = "Ada"; i.artistId = 1; i.durationMs = 200_000; i.genre = genre; i.artworkURL = art
        return i
    }
    private func track(_ title: String, _ album: String) -> Track {
        Track(fileName: title, title: title, artist: "Ada", album: album, albumArtist: "Ada", durationMs: 200_000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1, addedAt: now)
    }

    /// The two artist pages do not mix: the profile holds the catalogue's entries only, in the catalogue's order.
    func testTheProfileShowsOnlyTheCatalogue() {
        let mine = [track("Tide", "Sea"), track("Demo", "Home Tapes")]
        let index = LibraryIndex(tracks: mine)
        let p = ArtistCatalogue.profile(albums: Array(index.albums.values), tracks: mine, discography: [album(10, "Sea", "2024-01-01"), album(11, "Sky", "2026-08-01")],
                                        popular: [song(1, "Fresh"), song(2, "Tide"), song(3, "Third")], now: now, songLimit: 2)
        XCTAssertEqual(p.albums.map(\.title), ["Sky", "Sea"], "an album that only the library has is on the Artist Page")
        XCTAssertEqual(p.topSongs.map(\.title), ["Fresh", "Tide"], "in the order of the catalogue, not the user's own first")
        XCTAssertEqual(p.topSongs.map { $0.local != nil }, [false, true]); XCTAssertEqual(p.newest?.title, "Sky")
    }

    func testReleaseChecksDoNotReadOldAnswers() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at: dir) }
        let w = FakeWeb { _ in (["resultCount": 1, "results": [["wrapperType": "collection", "collectionType": "Album", "collectionId": 5, "artistId": 1, "artistName": "Ada", "collectionName": "Sea", "releaseDate": "2026-09-01T07:00:00Z"]]], 200) }
        let c = ITunesDiscoveryClient(http: w, cache: ResponseCache(directory: dir), country: "US")
        let first = try await c.albums(artistIds: [1], maxAge: 3_600), again = try await c.albums(artistIds: [1], maxAge: 3_600)
        XCTAssertEqual(first.map(\.name), ["Sea"]); XCTAssertEqual(again, first); XCTAssertEqual(w.asked.count, 1, "a fresh answer is used again")
        _ = try await c.albums(artistIds: [1], maxAge: -1)
        XCTAssertEqual(w.asked.count, 2, "one that is too old is not")
    }

    func testCatalogueTilesUseTheirOwnPictures() {
        let t = CatalogueGenreTiles.tiles(songs: [song(1, "a", genre: "Pop", art: "p1"), song(2, "b", genre: "Pop", art: "p2"), song(3, "c", genre: "Rock", art: "p1"), song(4, "d"), song(5, "e", genre: "Jazz")],
                                          albums: [album(9, "x", "2026-01-01", genre: "Rock", art: "p1"), album(8, "y", "2026-01-01", genre: "Rock", art: "r2")])
        XCTAssertEqual(t.map(\.name), ["Rock", "Pop"], "the largest first; without a picture or a genre there is no tile")
        XCTAssertEqual(t.map(\.artworkItem.artworkURL), ["p1", "p2"], "a picture of the genre itself, each used once")
        XCTAssertEqual(t[0].songs.count + t[0].albums.count, 3)
        XCTAssertEqual(CatalogueGenreTiles.tiles(songs: [], albums: []), [])
    }
}
