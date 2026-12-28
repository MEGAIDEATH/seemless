import XCTest
@testable import SeemlessCore

final class AppleMusicTests: XCTestCase {
    private final class Web: HTTPFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        let answer: (String) -> Any?
        init(_ a: @escaping (String) -> Any?) { answer = a }
        var asked: [String] { lock.lock(); defer { lock.unlock() }; return log }
        private func note(_ s: String) { lock.lock(); log.append(s); lock.unlock() }
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
            let s = url.absoluteString
            note(s)
            guard let o = answer(s) else { return (Data(), 404) }
            return (try JSONSerialization.data(withJSONObject: o), 200)
        }
    }
    private func getter(_ w: Web) -> PoliteGetter { PoliteGetter(name: "Test", http: w, cache: nil, limiter: nil, headers: [:], retries: 0) }
    private func service(_ w: Web, country: String = "US") -> AppleMusicCatalogService { AppleMusicCatalogService(client: ITunesDiscoveryClient(getter: getter(w), country: country)) }
    private func track(_ id: Int, _ name: String = "Song", album: Int = 9, n: Int = 1) -> [String: Any] {
        ["wrapperType": "track", "kind": "song", "trackId": id, "trackName": name, "collectionId": album, "collectionName": "First", "artistId": 1, "artistName": "Ada",
         "trackNumber": n, "discNumber": 1, "discCount": 1, "trackCount": 2, "trackTimeMillis": 200_000, "releaseDate": "1973-03-01T08:00:00Z", "trackExplicitness": "explicit"]
    }
    private func album(_ id: Int, _ name: String, count: Int = 10, date: String = "2019-05-01T07:00:00Z", _ more: [String: Any] = [:]) -> [String: Any] {
        ["wrapperType": "collection", "collectionType": "Album", "collectionId": id, "collectionName": name, "artistId": 1, "artistName": "Ada", "trackCount": count, "releaseDate": date,
         "copyright": "℗ 2019 Ada"].merging(more) { $1 }
    }

    // MARK: catalogue

    func testSearchAsksForMoreOnlyWhenThereMayBeMore() async throws {
        let w = Web { u in ["results": (0..<(u.contains("limit=200") ? 120 : 50)).map { self.track($0) }] }
        let s = service(w, country: "DE")
        let p = try await s.search.search("  ada   blue ", kind: .track)
        XCTAssertEqual(p.items.count, 50); XCTAssertTrue(p.mayHaveMore)
        XCTAssertTrue(w.asked[0].contains("term=ada%20blue") && w.asked[0].contains("entity=song") && w.asked[0].contains("country=DE"), w.asked[0])
        let all = try await s.search.search("ada blue", kind: .track, full: true)
        XCTAssertEqual(all.items.count, 120); XCTAssertFalse(all.mayHaveMore)
        let none = try await s.search.search("   ", kind: .album)
        XCTAssertTrue(none.items.isEmpty); XCTAssertEqual(w.asked.count, 2, "an empty question is not sent")
    }

    func testDiscographyIsGroupedByKind() async throws {
        let w = Web { _ in ["results": [["wrapperType": "artist", "artistId": 1, "artistName": "Ada"], self.album(1, "Two Long Pieces", count: 2, date: "1973-01-01T00:00:00Z"),
            self.album(2, "Blue - Single", count: 1, date: "2021-01-01T00:00:00Z"), self.album(3, "Small - EP", count: 4), self.album(4, "Greatest Hits", count: 20),
            self.album(5, "Third", count: 9, date: "2022-01-01T00:00:00Z"), self.album(5, "Third", count: 9), self.album(6, "Various", 3, ["collectionType": "Compilation"]),
            self.album(7, "Someone Else's", 3, ["artistId": 2])]] }
        let d = try await service(w).discographies.discography(1, name: "Ada")
        XCTAssertTrue(d.isComplete)
        XCTAssertEqual(d.groups.map(\.type), [.album, .ep, .single, .compilation])
        XCTAssertEqual(d.groups.map { $0.releases.compactMap(\.albumId) }, [[5, 1], [3], [2], [4, 6]], "newest first; two long pieces are an album")
        XCTAssertEqual(d.releases([.album, .ep]).count, 3)
    }
    private func album(_ id: Int, _ name: String, _ count: Int, _ more: [String: Any]) -> [String: Any] { album(id, name, count: count, more) }

    func testAlbumSongsKnowTheirEdition() async throws {
        let w = Web { _ in ["results": [self.album(9, "First", date: "2011-09-26T07:00:00Z"), self.track(2, "B", n: 2), self.track(1, "A", n: 1)]] }
        let l = try await service(w).albums.songs(9)
        XCTAssertEqual(l.map(\.name), ["A", "B"])
        XCTAssertEqual(l[0].albumReleaseDate, "2011-09-26T07:00:00Z"); XCTAssertEqual(l[0].releaseDate, "1973-03-01T08:00:00Z"); XCTAssertEqual(l[0].copyright, "℗ 2019 Ada")
    }

    func testChartsAreCompletedAndFallBackToTheOlderAddress() async throws {
        let w = Web { u in
            if u.contains("rss.marketingtools") { return nil }
            if u.contains("rss.apple") { return ["feed": ["results": [["id": "2", "name": "Two", "artistName": "Ada", "url": "https://music.apple.com/x", "genres": [["name": "Music"], ["name": "Pop"]]], ["id": "1", "name": "One", "artistName": "Ada"], ["id": "3", "name": "Three", "artistName": "Ada", "contentAdvisoryRating": "Explict"]]]] }
            return ["results": [self.track(1, "One"), self.track(2, "Two")]]
        }
        let l = try await service(w).charts.mostPlayed(.track, limit: 10)
        XCTAssertEqual(l.map(\.name), ["Two", "One", "Three"], "the chart's order")
        XCTAssertEqual(l[0].durationMs, 200_000); XCTAssertNil(l[2].durationMs); XCTAssertEqual(l[2].explicit, true)
        XCTAssertTrue(w.asked[1].contains("/us/music/most-played/10/songs.json"), w.asked[1])
    }
    func testBothChartAddressesGone() async {
        do { _ = try await service(Web { _ in nil }).charts.mostPlayed(.album); XCTFail("no error") } catch { XCTAssertEqual(error as? OnlineError, .notFound) }
    }

    func testBurstThenSteady() async {
        actor Waits { var l: [TimeInterval] = []; func add(_ t: TimeInterval) { l.append(t) } }
        let w = Waits(), r = RateLimiter(interval: 4, burst: 2) { await w.add($0) }
        for _ in 0..<5 { await r.wait() }
        let l = await w.l
        XCTAssertEqual(l.count, 2, "three at once, then spaced"); XCTAssertEqual(l[0], 4, accuracy: 0.5); XCTAssertEqual(l[1], 8, accuracy: 0.5)
    }

    // MARK: credits

    private func release(_ id: String, _ title: String, tracks: Int, date: String) -> [String: Any] {
        ["id": id, "title": title, "date": date, "status": "Official", "track-count": tracks, "media": [["track-count": tracks, "format": "CD"]], "artist-credit": [["name": "Ada", "artist": ["id": "a1", "name": "Ada"]]]]
    }
    private func musicBrainz() -> Web {
        Web { u in
            if u.contains("release/?") { return ["releases": [self.release("r-other", "First (Deluxe)", tracks: 14, date: "2019"), self.release("r-live", "First Aid", tracks: 2, date: "2019"), self.release("r1", "First", tracks: 2, date: "2019-05-01")]] }
            guard u.contains("release/r1") else { return nil }
            let people: [[String: Any]] = [["type": "producer", "artist": ["name": "Pia"]], ["type": "mix", "artist": ["name": "Max"]], ["type": "vocal", "artist": ["name": "Ada"]],
                ["type": "performance", "work": ["title": "Blue Sky", "relations": [["type": "composer", "artist": ["name": "Ben"]], ["type": "lyricist", "artist": ["name": "Cy"]]]]]]
            func t(_ n: Int, _ title: String, _ ms: Int) -> [String: Any] {
                ["position": n, "title": title, "length": ms, "recording": ["id": "rec\(n)", "title": title, "length": ms, "isrcs": ["GBAAA000000\(n)"], "first-release-date": "1973-02-10",
                    "artist-credit": [["name": "Ada", "artist": ["id": "a1", "name": "Ada"]], ["name": "Ben", "artist": ["id": "b1", "name": "Ben"]]], "relations": people]]
            }
            return ["id": "r1", "title": "First", "barcode": "5012345678900", "label-info": [["catalog-number": "ADA 1", "label": ["name": "Ada Records"]]],
                    "release-group": ["primary-type": "Album", "secondary-types": [], "first-release-date": "2019-05-01"], "media": [["position": 1, "tracks": [t(1, "Blue Sky", 200_400), t(2, "Blue Sky (live)", 250_000)]]]]
        }
    }
    private func wanted(_ name: String, ms: Int64, n: Int, count: Int = 2) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: name); i.trackId = n; i.artist = "Ada"; i.album = "First"; i.albumId = 9; i.durationMs = ms; i.trackNumber = n; i.trackCount = count; i.releaseDate = "2019-05-01T07:00:00Z"
        return i
    }

    func testCreditsComeFromTheSameEditionAndRecording() async throws {
        let w = musicBrainz(), r = MusicMetadataResolver(client: MusicBrainzClient(getter: getter(w)))
        let a = wanted("Blue Sky", ms: 200_000, n: 1), b = wanted("Blue Sky (Live)", ms: 250_000, n: 2), other = wanted("Blue Sky (Remix)", ms: 200_000, n: 3)
        let all = try await r.credits(for: [a, b, other])
        XCTAssertEqual(w.asked.count, 2, "two questions for an album")
        let c = try XCTUnwrap(all[a.id])
        XCTAssertEqual(c.isrc, "GBAAA0000001"); XCTAssertEqual(c.label, "Ada Records"); XCTAssertEqual(c.upc, "5012345678900"); XCTAssertEqual(c.originalDate, "1973-02-10"); XCTAssertEqual(c.albumType, "Album")
        XCTAssertEqual(c.artists, ["Ada", "Ben"]); XCTAssertEqual(c.composers, ["Ben"]); XCTAssertEqual(c.songwriters, ["Ben", "Cy"]); XCTAssertEqual(c.producers, ["Pia"]); XCTAssertEqual(c.others, [.init(role: "Mixing", name: "Max")])
        XCTAssertEqual(all[b.id]?.isrc, "GBAAA0000002", "the live recording has its own code"); XCTAssertNil(all[other.id])
    }
    func testAnotherEditionGivesNoBarcode() async throws {
        let r = MusicMetadataResolver(client: MusicBrainzClient(getter: getter(musicBrainz())))
        let c = try await r.credits(for: [wanted("Blue Sky", ms: 200_000, n: 1, count: 5)]).values.first
        XCTAssertNotNil(c?.isrc); XCTAssertNil(c?.upc); XCTAssertNil(c?.label)
    }
    func testAnotherLengthIsAnotherRecording() async throws {
        let r = MusicMetadataResolver(client: MusicBrainzClient(getter: getter(musicBrainz())))
        let c = try await r.credits(for: [wanted("Blue Sky", ms: 210_000, n: 1)])
        XCTAssertTrue(c.isEmpty)
    }

    func testAnAlbumNameIsAlsoSearchedWithoutItsAddition() async throws {
        final class Asked: HTTPFetching, @unchecked Sendable {
            var urls: [String] = []
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) { urls.append(url.absoluteString.removingPercentEncoding ?? ""); return (Data(#"{"releases":[]}"#.utf8), 200) }
        }
        let web = Asked(), c = MusicBrainzClient(http: web, cache: nil, limiter: RateLimiter(interval: 0), version: "test")
        _ = try await c.searchReleases(title: "Balloons (Original)", artist: "Ada")
        _ = try await c.searchReleases(title: "Plain", artist: "Ada")
        XCTAssertTrue(web.urls[0].contains(#"release:("Balloons (Original)" OR "Balloons") AND artist:"Ada""#), web.urls[0])
        XCTAssertTrue(web.urls[1].contains(#"release:"Plain" AND"#), web.urls[1])
    }
}
