import XCTest
@testable import Seemless
@testable import SeemlessCore

private final class FakeWeb: HTTPFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private let answer: (String) -> (Any?, Int)
    init(_ a: @escaping (String) -> (Any?, Int)) { answer = a }
    var asked: [String] { lock.lock(); defer { lock.unlock() }; return log }
    private func note(_ s: String) { lock.lock(); log.append(s); lock.unlock() }
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        note(url.absoluteString)
        let (o, code) = answer(url.absoluteString)
        return (try o.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data(), code)
    }
}
/// Artist pages, release monitoring, similar artists, Apple Music links and playlist suggestions: the logic behind the
/// screens, with answers made up by the tests. No service on the internet is asked.
@MainActor final class DiscoveryAppTests: XCTestCase {
    private var dir: URL!
    private var lib: LibraryModel!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("discovery-\(UUID().uuidString)")
        lib = try LibraryModel(directory: dir)
        lib.settings.onlineDiscovery = true
        UserDefaults.standard.removeObject(forKey: "appleMusic.way")
    }
    override func tearDown() async throws {
        lib = nil
        UserDefaults.standard.removeObject(forKey: "appleMusic.way")
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult private func add(_ title: String, _ artist: String, _ genre: String, file: Bool = true) throws -> Track {
        let name = "\(UUID().uuidString).wav"
        try FileManager.default.createDirectory(at: lib.store.musicDirectory, withIntermediateDirectories: true)
        if file { try UITestSeed.tone(seconds: 0.2, frequency: 300).write(to: lib.store.musicDirectory.appendingPathComponent(name)) }
        let t = Track(fileName: name, title: title, artist: artist, album: "\(artist) Album", albumArtist: artist, genre: genre, durationMs: 200_000, format: "WAV", sampleRate: 44_100, channels: 1, fileSize: 1, addedAt: Date(timeIntervalSince1970: 1_000))
        lib.store.add(t); lib.refresh()
        return t
    }
    private func release(_ id: Int, _ name: String, days: Int, artistId: Int = 42, single: Bool = false) -> CatalogueItem {
        var i = CatalogueItem(kind: .album, name: single ? name + " - Single" : name)
        i.albumId = id; i.artistId = artistId; i.artist = "Ada"; i.collectionType = single ? "Single" : "Album"; i.trackCount = single ? 1 : 10
        i.releaseDate = ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double(days) * 86_400))
        return i
    }
    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertTrue(done(), "timed out: \(what)")
    }

    // MARK: which artist page

    func testWhereAnArtistComesFromDecidesWhichPageOpens() throws {
        try add("Tide", "Ada", "Ambient")
        let ada = OnlineArtist(name: "Ada", catalogueId: 42), bo = OnlineArtist(name: "Bo", catalogueId: 7)
        XCTAssertEqual(PageRoute.catalogue(ada), .artistsProfile(ada), "the profile, also for an artist of the library")
        XCTAssertEqual(PageRoute.catalogue(bo), .artistsProfile(bo))
        let local = try XCTUnwrap(lib.index.localArtist(ada), "the profile links to the user's own songs")
        XCTAssertEqual(lib.index.artists[local]?.name, "Ada")
        XCTAssertNil(lib.index.localArtist(bo), "and offers no such link without any")
        XCTAssertEqual(PageRoute.listened("Ada", in: lib.index), .artist(local))
        XCTAssertEqual(PageRoute.listened("Bo", in: lib.index), .artistsProfile(OnlineArtist(name: "Bo")))
    }

    // MARK: release monitoring

    private final class Outside {
        var releases: [CatalogueItem] = [], broken = false, active = false
        var asked = 0, added: [Int] = [], notices: [ReleaseMonitor.Notice] = []
    }
    private func monitor(_ o: Outside) -> ReleaseMonitorService {
        ReleaseMonitorService(library: lib, sources: .init(
            releases: { ids in o.asked += 1; if o.broken { throw URLError(.notConnectedToInternet) }; return Dictionary(uniqueKeysWithValues: ids.map { ($0, o.releases) }) },
            identifier: { _ in 42 }, addToAppleMusic: { o.added.append($0) },
            notify: { o.notices.append($0); return true }, active: { o.active }))
    }

    func testNewReleasesAreFoundOnceAndToldOnlyWhenWanted() async throws {
        lib.setFollowing("Ada", true)
        let o = Outside(); o.releases = [release(1, "Old", days: -400)]
        let m = monitor(o)
        await m.check()
        XCTAssertTrue(m.monitor.found.isEmpty, "what was there before is not new"); XCTAssertNotNil(m.monitor.lastChecked("ada"))
        await m.check()
        XCTAssertEqual(o.asked, 1, "nobody is asked about again so soon")

        o.releases.append(release(2, "Sea", days: 0)); await m.check(all: true); await m.check(all: true)
        XCTAssertEqual(m.monitor.found.map(\.item.name), ["Sea"], "once"); XCTAssertTrue(o.notices.isEmpty, "notices are off")
        XCTAssertTrue(o.added.isEmpty, "nothing is acquired unless it was switched on")

        lib.settings.notifyReleases = true
        o.releases += [release(3, "Wave", days: 0, single: true), release(4, "Sky", days: 0)]
        await m.check(all: true); await m.check(all: true)
        XCTAssertEqual(o.notices.count, 1, "several releases are one notice, told once"); XCTAssertEqual(o.notices.first?.ids.count, 2)
        o.active = true; o.releases.append(release(5, "Dew", days: 0)); await m.check(all: true)
        XCTAssertEqual(o.notices.count, 1, "no notice while the app is open")

        let again = monitor(o)
        XCTAssertEqual(again.monitor, m.monitor, "remembered between starts")
    }

    func testReleasesAreAddedToAppleMusicWhenSwitchedOn() async throws {
        lib.setFollowing("Ada", true)
        let o = Outside(), m = monitor(o)
        await m.check()
        lib.settings.autoAddToAppleMusic = true
        o.releases = [release(2, "Sea", days: 0), release(3, "Wave", days: 0, single: true)]
        await m.check(all: true)
        XCTAssertEqual(Set(o.added), [2, 3])
        XCTAssertTrue(lib.tracks.isEmpty, "a catalogue entry never becomes a song of the library")
        await m.check(all: true)
        XCTAssertEqual(o.added.count, 2, "added once")
    }

    func testAFailedCheckKeepsWhatWasKnownAndSwitchedOffAsksNobody() async throws {
        lib.setFollowing("Ada", true)
        let o = Outside(); o.releases = [release(1, "Old", days: -400)]
        let m = monitor(o); await m.check()
        o.broken = true; await m.check(all: true)
        XCTAssertNotNil(m.problem); XCTAssertNotNil(m.monitor.lastChecked("ada")); XCTAssertFalse(m.checking)
        o.broken = false; o.releases.append(release(2, "Sea", days: 0)); await m.check(all: true)
        XCTAssertEqual(m.monitor.found.count, 1); XCTAssertNil(m.problem)
        lib.settings.monitorReleases = false
        let n = o.asked; await m.check(all: true); XCTAssertEqual(o.asked, n)
    }

    // MARK: similar artists

    private func similarWeb(apple: Bool) -> FakeWeb {
        FakeWeb { u in
            if u.contains("listenbrainz") { return ([["name": "Listener Pick", "artist_mbid": "11111111-1111-4111-8111-111111111111", "score": 9]], 200) }
            if u.contains("similar-artists") {
                guard apple else { return (["data": [Any]()], 200) }
                func row(_ id: Int, _ n: String) -> [String: Any] { ["id": "\(id)", "type": "artists", "attributes": ["name": n, "genreNames": ["Ambient"]] as [String: Any]] }
                return (["data": [row(42, "Ada"), row(7, "Bo"), row(8, "Cy"), row(7, "Bo")]], 200)
            }
            return (nil, 404)
        }
    }
    private func pages(_ w: FakeWeb, connected: Bool, id: String? = nil) -> ArtistPageService {
        if connected { UserDefaults.standard.set("musicKit", forKey: "appleMusic.way") }
        let access = AppleMusicAccess(cache: ResponseCache(directory: dir.appendingPathComponent("cache")), http: { _ in w })
        return ArtistPageService(library: lib, access: access, http: w, musicBrainzId: { _ in id })
    }

    func testSimilarArtistsComeFromAppleFirst() async throws {
        lib.settings.onlineMetadata = true
        let w = similarWeb(apple: true), p = pages(w, connected: true, id: "22222222-2222-4222-8222-222222222222"), ada = OnlineArtist(name: "Ada", catalogueId: 42)
        await p.loadSimilar(ada)
        XCTAssertEqual(p.pages["ada"]?.similar.map(\.name), ["Bo", "Cy"], "nobody twice, never the artist"); XCTAssertEqual(p.pages["ada"]?.similar.first?.basis, .appleMusic)
        XCTAssertFalse(w.asked.contains { $0.contains("listenbrainz") })
        let n = w.asked.count; await p.loadSimilar(ada); XCTAssertEqual(w.asked.count, n, "kept")
    }

    func testSimilarArtistsWithoutApple() async throws {
        lib.settings.onlineMetadata = true
        let ada = OnlineArtist(name: "Ada", catalogueId: 42)
        let p = pages(similarWeb(apple: false), connected: false, id: "22222222-2222-4222-8222-222222222222")
        await p.loadSimilar(ada)
        XCTAssertEqual(p.pages["ada"]?.similar.map(\.name), ["Listener Pick"]); XCTAssertEqual(p.pages["ada"]?.similar.first?.basis, .listeners)

        try add("One", "Ada", "Ambient"); try add("Two", "Bo", "Ambient"); try add("Three", "MC", "Hip-Hop/Rap")
        let q = pages(similarWeb(apple: false), connected: false)
        await q.loadSimilar(OnlineArtist(name: "Ada", catalogueId: 42))
        let known = q.pages["ada"]?.similar ?? []
        XCTAssertFalse(known.contains { $0.name == "MC" || $0.name == "Ada" }, "nobody unrelated is offered")
        XCTAssertTrue(known.allSatisfy { $0.basis == .genre }); XCTAssertEqual(q.pages["ada"]?.similarState, .done)
    }

    // MARK: what New found is on the profile

    func testTheProfileHasWhatNewFoundAndIsNotKeptForever() async throws {
        let day = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-86_400))
        let w = FakeWeb { u in
            func album(_ id: Int, _ n: String) -> [String: Any] { ["wrapperType": "collection", "collectionType": "Album", "collectionId": id, "artistId": 42, "artistName": "Ada", "collectionName": n, "releaseDate": "2024-01-01T07:00:00Z", "trackCount": 9] }
            if u.contains("entity=album") { return (["results": [album(1, "Sea")]], 200) }
            if u.contains("entity=song") { return (["results": [Any]()], 200) }
            return (nil, 404)
        }
        let p = pages(w, connected: false), ada = OnlineArtist(name: "Ada", catalogueId: 42)
        await p.load(ada)
        XCTAssertEqual(p.discography(of: ada).map(\.name), ["Sea"]); XCTAssertNotNil(p.pages["ada"]?.loadedAt)

        var song = CatalogueItem(kind: .track, name: "Dew"); song.trackId = 9; song.artist = "Ada"; song.artistId = 42; song.releaseDate = day
        p.learned(CatalogueNews(releases: [release(2, "Dew", days: -1, single: true)], songs: [song]))
        XCTAssertEqual(p.discography(of: ada).map(\.name), ["Sea", "Dew - Single"], "at once, without asking again")
        XCTAssertEqual(p.latestSongs(of: ada).map(\.name), ["Dew"]); XCTAssertTrue(p.popularSongs(of: ada).isEmpty)
        XCTAssertEqual(p.discography(of: OnlineArtist(name: "Ada")).map(\.name), ["Sea", "Dew - Single"], "opened by name only")

        let n = w.asked.filter { $0.contains("entity=album") }.count
        await p.load(ada)
        XCTAssertEqual(w.asked.filter { $0.contains("entity=album") }.count, n, "not asked again right away")
    }

    func testTheVersionIsShownAsOne() {
        XCTAssertEqual(OnlineSources.version, "1.00")
    }

    // MARK: Apple Music links and sharing an artist

    func testLinksKnowWhatIsInTheLibrary() throws {
        try add("Tide", "Ada", "Ambient")
        let album = try XCTUnwrap(lib.index.albums.values.first), owned = OwnedCatalogue(lib.index)
        var i = CatalogueItem(kind: .album, name: "Ada Album"); i.artist = "Ada"; i.trackCount = 3
        XCTAssertEqual(AppleMusicLinkList.Presence(have: owned.songCount(i), total: i.trackCount), .part(1), "an incomplete album still counts as missing")
        i.trackCount = 1; XCTAssertEqual(AppleMusicLinkList.Presence(have: owned.songCount(i), total: i.trackCount), .whole)
        i.name = "Other"; XCTAssertEqual(owned.songCount(i), 0)
        var known = CatalogueItem(kind: .track, name: "Tide"); known.trackId = 5; known.albumId = 9
        lib.update(album.trackIds[0]) { $0.catalogue = CatalogueInfo(known) }
        XCTAssertEqual(AppleMusicLinks.item(try XCTUnwrap(lib.index.albums.values.first), lib).albumId, 9)
    }

    func testCopyingALinkThatIsKnownAsksNobody() throws {
        lib.settings.onlineDiscovery = false
        var i = CatalogueItem(kind: .album, name: "Sea"); i.albumURL = "https://music.apple.com/us/album/sea/9?uo=4"
        AppleMusicLinks.copy(i, library: lib)
        XCTAssertNil(lib.notice)
        i.albumURL = nil; AppleMusicLinks.copy(i, library: lib)
        XCTAssertNotNil(lib.notice, "without permission it says what to turn on")
    }

    func testAllMusicOfAnArtistIsShared() throws {
        try add("One", "Ada", "Ambient"); try add("Two", "Ada", "Ambient"); try add("Other", "Bo", "Ambient")
        let id = try XCTUnwrap(lib.index.artists.values.first { $0.name == "Ada" }?.id)
        let c = try XCTUnwrap(lib.shareContent(.artistMusic(id), collections: PersonalCollections(library: lib), profile: { _ in nil }))
        XCTAssertEqual(Set(c.sources.map(\.track.title)), ["One", "Two"]); XCTAssertTrue(c.sources.allSatisfy { $0.audio != nil }, "with the music")
        XCTAssertEqual(c.manifest.title, "Ada"); XCTAssertTrue(c.kind.holdsSongs)
    }

    // MARK: an earlier version's downloads

    func testTheOldDownloadQueueIsClearedAndTheMusicStays() throws {
        let t = try add("One", "Ada", "Ambient"), old = dir.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old.appendingPathComponent("queue.json"))
        OldDownloads.clear(library: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path)); XCTAssertTrue(lib.isAvailable(t))
    }

    // MARK: You Might Also Like

    func testSuggestionsAreTheUsersOwnPlayableSongsAndIgnoredOnesStayAway() async throws {
        lib.settings.onlineDiscovery = false
        let one = try add("One", "Ada", "Ambient"), two = try add("Two", "Ada", "Ambient")
        let three = try add("Three", "Ada", "Ambient"); try add("Rap", "MC", "Hip-Hop/Rap"); let gone = try add("Gone", "Ada", "Ambient", file: false)
        lib.createPlaylist("Calm", trackIds: [one.id, two.id])
        let p = try XCTUnwrap(lib.playlists.first { $0.name == "Calm" })
        let s = PlaylistSuggestionService(library: lib, pages: nil, info: nil)
        s.update(p.id)
        await until("suggestions") { s.results[p.id] != nil }
        XCTAssertEqual(s.results[p.id]?.local.map(\.trackId), [three.id]); XCTAssertFalse(s.results[p.id]?.local.contains { $0.trackId == gone.id } ?? true)
        XCTAssertEqual(s.results[p.id]?.catalogue, [], "nothing of the catalogue without permission")
        s.ignore(three, for: p.id)
        XCTAssertEqual(s.results[p.id]?.local, [])
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(s.results[p.id]?.local, [], "it does not come back")
        XCTAssertEqual(PlaylistSuggestionService(library: lib, pages: nil, info: nil).feedback, s.feedback, "remembered")
        XCTAssertEqual(lib.playlists.first { $0.id == p.id }?.trackIds, [one.id, two.id], "nothing was added by itself")
    }

    // MARK: song lists

    func testAPlaylistGoesOutAsASongListAndComesBack() throws {
        let one = try add("One", "Ada", "Ambient"), two = try add("Two", "Bo", "Ambient")
        lib.createPlaylist("Calm/Night", trackIds: [two.id, one.id])
        let p = try XCTUnwrap(lib.playlists.first)
        for f in SongList.Format.allCases {
            let u = try FilesExporter.songList(p, as: f, library: lib)
            defer { try? FileManager.default.removeItem(at: u) }
            XCTAssertEqual(SongListImportView.reads(u), f != .txt)
            guard f != .txt else { continue }
            XCTAssertEqual(try SongList.read(Data(contentsOf: u), fileName: u.lastPathComponent).matches(in: lib.tracks), [two.id, one.id], f.rawValue)
        }
        XCTAssertEqual(SongListImportView.types.count, SongList.fileExtensions.count)
    }

    // MARK: playlist editor

    func testThePlaylistMenuOpensTheEditorAtTheRightPlace() throws {
        lib.createPlaylist("Calm", trackIds: [])
        let id = try XCTUnwrap(lib.playlists.first?.id)
        lib.openPlaylistEditor(id, .details)
        XCTAssertEqual(lib.pendingPlaylistEdit, id); XCTAssertEqual(lib.playlistEditFocus, .details)
        lib.openPlaylistEditor(id); XCTAssertEqual(lib.playlistEditFocus, .all)
    }
}
