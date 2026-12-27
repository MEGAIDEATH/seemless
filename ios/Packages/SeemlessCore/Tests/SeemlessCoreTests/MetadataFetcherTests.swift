import XCTest
@testable import SeemlessCore

/// Answers each POST from a list and records what was sent.
final class FakePost: HTTPPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Result<(Data, Int), Error>]
    private(set) var sent: [(url: URL, headers: [String: String], body: [String: Any])] = []
    init(_ answers: [(String, Int)]) { self.answers = answers.map { .success((Data($0.0.utf8), $0.1)) } }
    init(error: Error) { answers = [.failure(error)] }
    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, Int) {
        try next(url, headers, body).get()
    }
    private func next(_ url: URL, _ headers: [String: String], _ body: Data) -> Result<(Data, Int), Error> {
        lock.lock(); defer { lock.unlock() }
        sent.append((url, headers, ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]))
        return answers.count > 1 ? answers.removeFirst() : answers[0]
    }
}

final class MetadataFetcherTests: XCTestCase {
    // Recorded from the Actor on 2026-12-27 (store US, limit 3); prices and previews left out.
    static let tracks = #"""
[
 {
  "wrapperType": "track",
  "kind": "song",
  "trackId": 617154366,
  "artistId": 5468295,
  "collectionId": 617154241,
  "trackName": "Get Lucky",
  "artistName": "Daft Punk, Pharrell Williams & Nile Rodgers",
  "collectionName": "Random Access Memories",
  "artistViewUrl": "https://music.apple.com/us/artist/daft-punk/5468295?uo=4",
  "collectionViewUrl": "https://music.apple.com/us/album/get-lucky/617154241?i=617154366&uo=4",
  "trackViewUrl": "https://music.apple.com/us/album/get-lucky/617154241?i=617154366&uo=4",
  "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/e8/43/5f/e8435ffa-b6b9-b171-40ab-4ff3959ab661/886443919266.jpg/100x100bb.jpg",
  "releaseDate": "2013-04-19T07:00:00Z",
  "collectionExplicitness": "notExplicit",
  "trackExplicitness": "notExplicit",
  "discCount": 1,
  "discNumber": 1,
  "trackCount": 13,
  "trackNumber": 8,
  "trackTimeMillis": 369629,
  "country": "USA",
  "primaryGenreName": "Pop"
 },
 {
  "wrapperType": "track",
  "kind": "song",
  "trackId": 664332744,
  "artistId": 5468295,
  "collectionId": 664332737,
  "trackName": "Get Lucky (feat. Pharrell Williams & Nile Rodgers) [Daft Punk Remix]",
  "artistName": "Daft Punk",
  "collectionName": "Get Lucky (feat. Pharrell Williams & Nile Rodgers) [Daft Punk Remix]",
  "artistViewUrl": "https://music.apple.com/us/artist/daft-punk/5468295?uo=4",
  "collectionViewUrl": "https://music.apple.com/us/album/get-lucky-feat-pharrell-williams-nile-rodgers-daft/664332737?i=664332744&uo=4",
  "trackViewUrl": "https://music.apple.com/us/album/get-lucky-feat-pharrell-williams-nile-rodgers-daft/664332737?i=664332744&uo=4",
  "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/ba/58/0c/ba580cb1-a7e2-4771-e1a9-244f32ba15a4/886444079006.jpg/100x100bb.jpg",
  "releaseDate": "2013-07-03T07:00:00Z",
  "collectionExplicitness": "notExplicit",
  "trackExplicitness": "notExplicit",
  "discCount": 1,
  "discNumber": 1,
  "trackCount": 1,
  "trackNumber": 1,
  "trackTimeMillis": 632694,
  "country": "USA",
  "primaryGenreName": "Pop"
 },
 {
  "wrapperType": "track",
  "kind": "song",
  "trackId": 1708115310,
  "artistId": 5468295,
  "collectionId": 1708115055,
  "trackName": "Get Lucky (Drumless Edition) (feat. Pharrell Williams and Nile Rodgers)",
  "artistName": "Daft Punk, Pharrell Williams & Nile Rodgers",
  "collectionName": "Random Access Memories (Drumless Edition)",
  "artistViewUrl": "https://music.apple.com/us/artist/daft-punk/5468295?uo=4",
  "collectionViewUrl": "https://music.apple.com/us/album/get-lucky-drumless-edition-feat-pharrell-williams-and/1708115055?i=1708115310&uo=4",
  "trackViewUrl": "https://music.apple.com/us/album/get-lucky-drumless-edition-feat-pharrell-williams-and/1708115055?i=1708115310&uo=4",
  "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/c8/6d/11/c86d1183-9e36-fc2f-6490-80568ed056e0/196871342049.jpg/100x100bb.jpg",
  "releaseDate": "2023-11-17T12:00:00Z",
  "collectionExplicitness": "notExplicit",
  "trackExplicitness": "notExplicit",
  "discCount": 1,
  "discNumber": 1,
  "trackCount": 13,
  "trackNumber": 8,
  "trackTimeMillis": 369747,
  "country": "USA",
  "primaryGenreName": "Dance"
 }
]
"""#
    static let albums = #"""
[
 {
  "wrapperType": "collection",
  "kind": null,
  "trackId": null,
  "artistId": 5468295,
  "collectionId": 617154241,
  "trackName": null,
  "artistName": "Daft Punk",
  "collectionName": "Random Access Memories",
  "artistViewUrl": "https://music.apple.com/us/artist/daft-punk/5468295?uo=4",
  "collectionViewUrl": "https://music.apple.com/us/album/random-access-memories/617154241?uo=4",
  "trackViewUrl": null,
  "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/e8/43/5f/e8435ffa-b6b9-b171-40ab-4ff3959ab661/886443919266.jpg/100x100bb.jpg",
  "releaseDate": "2013-05-17T07:00:00Z",
  "collectionExplicitness": "notExplicit",
  "trackExplicitness": null,
  "discCount": null,
  "discNumber": null,
  "trackCount": 14,
  "trackNumber": null,
  "trackTimeMillis": null,
  "country": "USA",
  "primaryGenreName": "Pop"
 },
 {
  "wrapperType": "collection",
  "kind": null,
  "trackId": null,
  "artistId": 5468295,
  "collectionId": 1673536063,
  "trackName": null,
  "artistName": "Daft Punk",
  "collectionName": "Random Access Memories (10th Anniversary Edition)",
  "artistViewUrl": "https://music.apple.com/us/artist/daft-punk/5468295?uo=4",
  "collectionViewUrl": "https://music.apple.com/us/album/random-access-memories-10th-anniversary-edition/1673536063?uo=4",
  "trackViewUrl": null,
  "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music116/v4/86/b1/92/86b192cf-ceb6-6e51-9361-dc4a35e95d22/196589921154.jpg/100x100bb.jpg",
  "releaseDate": "2013-05-17T07:00:00Z",
  "collectionExplicitness": "notExplicit",
  "trackExplicitness": null,
  "discCount": null,
  "discNumber": null,
  "trackCount": 22,
  "trackNumber": null,
  "trackTimeMillis": null,
  "country": "USA",
  "primaryGenreName": "Dance"
 },
 {
  "wrapperType": "collection",
  "kind": null,
  "trackId": null,
  "artistId": 5468295,
  "collectionId": 1708115055,
  "trackName": null,
  "artistName": "Daft Punk",
  "collectionName": "Random Access Memories (Drumless Edition)",
  "artistViewUrl": "https://music.apple.com/us/artist/daft-punk/5468295?uo=4",
  "collectionViewUrl": "https://music.apple.com/us/album/random-access-memories-drumless-edition/1708115055?uo=4",
  "trackViewUrl": null,
  "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/c8/6d/11/c86d1183-9e36-fc2f-6490-80568ed056e0/196871342049.jpg/100x100bb.jpg",
  "releaseDate": "2023-11-17T08:00:00Z",
  "collectionExplicitness": "notExplicit",
  "trackExplicitness": null,
  "discCount": null,
  "discNumber": null,
  "trackCount": 13,
  "trackNumber": null,
  "trackTimeMillis": null,
  "country": "USA",
  "primaryGenreName": "Dance"
 }
]
"""#
    static let artistError = #"""
[
 {
  "term": "Daft Punk",
  "error": "Client error '400 Bad Request' for url 'https://itunes.apple.com/search?term=Daft+Punk&entity=artist&limit=3&country=US'\nFor more information check: https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/400"
 }
]
"""#

    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("mf-\(UUID().uuidString)") }
    private func client(_ http: FakePost, cache: ResponseCache? = nil, limits: FetcherLimits = FetcherLimits(), budget: RunBudget = RunBudget(file: nil),
                        token: String? = "secret-token") -> MetadataFetcherClient {
        MetadataFetcherClient(http: http, cache: cache, budget: budget, limits: limits, backoff: {}, token: { token })
    }
    private func assertFails(_ expected: FetcherError, _ c: MetadataFetcherClient, line: UInt = #line) async {
        do { _ = try await c.search(.track(title: "Get Lucky", artist: "Daft Punk")); XCTFail("should have failed", line: line) }
        catch { XCTAssertEqual(error as? FetcherError, expected, line: line) }
    }

    func testReadsTheSongsTheActorReturns() async throws {
        let http = FakePost([(Self.tracks, 201)])
        let r = try await client(http).search(.track(title: "Get Lucky", artist: "Daft Punk", limit: 3))
        XCTAssertEqual(r.count, 3)
        let t = r[0]
        XCTAssertEqual(t.name, "Get Lucky"); XCTAssertEqual(t.artist, "Daft Punk, Pharrell Williams & Nile Rodgers"); XCTAssertEqual(t.album, "Random Access Memories")
        XCTAssertEqual(t.trackId, 617154366); XCTAssertEqual(t.albumId, 617154241); XCTAssertEqual(t.artistId, 5468295)
        XCTAssertEqual(t.trackNumber, 8); XCTAssertEqual(t.trackCount, 13); XCTAssertEqual(t.discNumber, 1); XCTAssertEqual(t.durationMs, 369_629)
        XCTAssertEqual(t.genre, "Pop"); XCTAssertEqual(t.year, 2013); XCTAssertEqual(t.explicit, false)
        XCTAssertNil(t.copyright, "not returned, so not shown")
        XCTAssertNil(t.albumArtist)
        XCTAssertTrue(t.artwork(pixels: 600)!.hasSuffix("/600x600bb.jpg"))
        XCTAssertTrue(t.albumURL!.hasPrefix("https://music.apple.com/us/album/"))
    }

    func testReadsAlbumsAndLeavesOutWhatIsMissing() async throws {
        let http = FakePost([(Self.albums, 201)])
        let r = try await client(http).search(.album(title: "Random Access Memories", artist: nil))
        XCTAssertEqual(r.map(\.albumId), [617154241, 1673536063, 1708115055])
        XCTAssertEqual(r[0].name, "Random Access Memories"); XCTAssertEqual(r[0].trackCount, 14)
        XCTAssertNil(r[0].discCount); XCTAssertNil(r[0].trackId); XCTAssertNil(r[0].durationMs)
    }

    func testAnArtistIsFoundThroughTheAlbums() async throws {
        let http = FakePost([(Self.albums, 201)])
        let r = try await client(http).search(.artist("Daft Punk"))
        XCTAssertEqual(http.sent[0].body["entity"] as? String, "album", "the Actor's artist search is refused by Apple")
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].name, "Daft Punk"); XCTAssertEqual(r[0].artistId, 5468295)
        XCTAssertTrue(r[0].artistURL!.hasPrefix("https://music.apple.com/us/artist/daft-punk/"))
        XCTAssertNil(r[0].artworkURL, "an album cover is not a picture of the artist")
    }

    func testARunThatOnlyHoldsAnErrorIsAFailureAndIsNotKept() async throws {
        let cache = ResponseCache(directory: tmp())
        let http = FakePost([(Self.artistError, 201), (Self.tracks, 201)])
        let c = client(http, cache: cache)
        await assertFails(.runFailed, c)
        let again = try await c.search(.track(title: "Get Lucky", artist: "Daft Punk"))
        XCTAssertEqual(again.count, 3, "asked again: the error was not cached")
    }

    func testTheRequestIsLimitedAndHoldsOnlyTheSearch() async throws {
        let http = FakePost([(Self.tracks, 201)])
        _ = try await client(http).search(.track(title: " Get  Lucky ", artist: "Daft Punk", country: "de", limit: 5000))
        let s = http.sent[0]
        XCTAssertEqual(s.url.host, "api.apify.com")
        XCTAssertTrue(s.url.path.hasSuffix("/acts/brunofin~apple-itunes-media-fetcher/run-sync-get-dataset-items"))
        XCTAssertFalse(s.url.absoluteString.contains("secret-token"), "the token is never part of an address")
        XCTAssertEqual(s.headers["Authorization"], "Bearer secret-token")
        for part in ["timeout=45", "memory=1024", "maxItems=50", "maxTotalChargeUsd=0.02", "limit=50"] { XCTAssertTrue(s.url.query!.contains(part), part) }
        XCTAssertEqual(s.body["term"] as? String, "Get Lucky Daft Punk"); XCTAssertEqual(s.body["country"] as? String, "DE"); XCTAssertEqual(s.body["limit"] as? Int, 50)
        XCTAssertEqual(Set(s.body.keys), ["term", "entity", "attribute", "media", "country", "limit"])
    }

    func testTheSameSearchIsPaidForOnce() async throws {
        let cache = ResponseCache(directory: tmp()), http = FakePost([(Self.tracks, 201)])
        let c = client(http, cache: cache)
        _ = try await c.search(.track(title: "Get Lucky", artist: "Daft Punk"))
        _ = try await c.search(.track(title: "get lucky", artist: "DAFT PUNK"))
        XCTAssertEqual(http.sent.count, 1)
        // two at once: the second waits and is answered from the first
        async let a = c.search(.album(title: "X", artist: nil)), b = c.search(.album(title: "X", artist: nil))
        _ = try await (a, b)
        XCTAssertEqual(http.sent.count, 2)
        // cached results need no token
        let r = try await client(http, cache: cache, token: nil).search(.track(title: "Get Lucky", artist: "Daft Punk"))
        XCTAssertEqual(r.count, 3)
    }

    func testFailuresAreNamedAndNeverRepeatedExceptTooManyRequests() async throws {
        func e(_ t: String) -> String { #"{"error":{"type":"\#(t)","message":"m"}}"# }
        let cases: [(String, Int, FetcherError, Int)] = [
            (e("user-or-token-not-found"), 401, .tokenRejected, 1), (e("insufficient-permissions"), 403, .notPermitted, 1),
            (e("record-not-found"), 404, .actorUnavailable, 1), (e("run-timeout-exceeded"), 408, .timedOut, 1), (e("run-failed"), 400, .runFailed, 1),
            (e("rate-limit-exceeded"), 429, .rateLimited, 2), ("oops", 502, .unavailable(502), 1), (e("monthly-usage-limit"), 403, .outOfCredit, 1), ("[1,2]", 201, .badResponse, 1)]
        for (body, status, expected, requests) in cases {
            let http = FakePost([(body, status)])
            await assertFails(expected, client(http))
            XCTAssertEqual(http.sent.count, requests, "\(expected)")
        }
        await assertFails(.offline, client(FakePost(error: URLError(.notConnectedToInternet))))
        await assertFails(.timedOut, client(FakePost(error: URLError(.timedOut))))
        let none = FakePost([(Self.tracks, 201)])
        await assertFails(.noToken, client(none, token: nil))
        XCTAssertEqual(none.sent.count, 0)
    }

    func testAnOlderAnswerIsUsedWhenApifyIsUnreachable() async throws {
        let cache = ResponseCache(directory: tmp())
        _ = try await client(FakePost([(Self.tracks, 201)]), cache: cache).search(.track(title: "Get Lucky", artist: "Daft Punk"))
        let r = try await client(FakePost(error: URLError(.notConnectedToInternet)), cache: cache).search(.track(title: "Get Lucky", artist: "Daft Punk"), maxAge: -1)
        XCTAssertEqual(r.count, 3)
    }

    func testTheDailyLimitHoldsAcrossRestarts() async throws {
        let f = tmp(); var l = FetcherLimits(); l.runsPerDay = 2
        let http = FakePost([(Self.tracks, 201)])
        _ = try await client(http, limits: l, budget: RunBudget(file: f)).search(.artist("A"))
        _ = try await client(http, limits: l, budget: RunBudget(file: f)).search(.artist("B"))
        await assertFails(.dailyLimit(2), client(http, limits: l, budget: RunBudget(file: f)))
        XCTAssertEqual(http.sent.count, 2)
        XCTAssertTrue(RunBudget(file: f).take(limit: 2, now: Date().addingTimeInterval(2 * 86_400)), "a new day starts at zero")
    }

    // MARK: matching and saving

    private func items(_ json: String, _ k: CatalogueItem.Kind) -> [CatalogueItem] { MetadataFetcherClient.items(Data(json.utf8), k)! }
    private func song(_ title: String = "Get Lucky", album: String? = "Random Access Memories", ms: Int64 = 369_000) -> Track {
        Track(fileName: "a.flac", title: title, artist: "Daft Punk", album: album, durationMs: ms, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: 1)
    }

    func testTheRightRecordingComesFirstAndOthersAreNotConfident() {
        let m = CatalogueMatcher.rank(items(Self.tracks, .track).reversed(), title: "Get Lucky", artist: "Daft Punk", album: "Random Access Memories", durationMs: 369_000)
        XCTAssertEqual(m[0].item.trackId, 617154366)
        XCTAssertTrue(m[0].confident)
        XCTAssertFalse(m.first { $0.item.trackId == 664332744 }!.confident, "a ten minute remix is not this song")
        let other = CatalogueMatcher.rank(items(Self.tracks, .track), title: "One More Time", artist: "Someone", durationMs: 100_000)
        XCTAssertFalse(other.contains(where: \.confident))
    }

    func testCreditsWithGuestsStillMeanTheSameArtist() {
        XCTAssertTrue(PrimaryArtist.sameLead("Daft Punk", "Daft Punk, Pharrell Williams & Nile Rodgers"))
        XCTAssertTrue(PrimaryArtist.sameLead("Earth, Wind & Fire", "Earth, Wind & Fire & The Emotions"))
        XCTAssertTrue(PrimaryArtist.sameLead("A feat. B", "a"))
        XCTAssertFalse(PrimaryArtist.sameLead("Pharrell Williams", "Daft Punk, Pharrell Williams & Nile Rodgers"))
        XCTAssertFalse(PrimaryArtist.sameLead("Daft", "Daft Punk"))
    }

    func testDifferentSourcesAreOfferedAndEditedFieldsStayUnticked() {
        var t = song(); t.genre = "French House"; t.libraryOnlyFields = ["genre"]
        let cat = items(Self.tracks, .track)[0]
        let mb = MBRecording(id: "r", title: "Get Lucky", score: 100, lengthMs: 369_000, credits: [MBArtistCredit(name: "Daft Punk", id: "a", joinPhrase: "")],
                             releases: [MBRelease(id: "x", title: "Random Access Memories", date: "2012-05-17", country: nil, status: "Official", primaryType: "Album", secondaryTypes: [])],
                             genres: ["disco"], isrcs: [])
        let m = ReconciledMetadata.reconcile(shazam: nil, musicBrainz: [mb], matchedByISRC: false, iTunes: [], catalogue: cat)
        XCTAssertTrue(m.conflicts.contains(.year)); XCTAssertEqual(m.source(.year), "Metadata Fetcher")
        var ps = MetadataApplication.proposals(for: t, from: m)
        let g = ps.first { $0.field == .genre }!
        XCTAssertTrue(g.editedByUser); XCTAssertFalse(g.selected, "an edited field is never changed without a tick")
        guard let y = ps.firstIndex(where: { $0.field == .year }), ps[y].alternatives.count == 2 else { return XCTFail("\(ps)") }
        XCTAssertEqual(ps[y].alternatives.map(\.value), ["2013", "2012"])
        ps[y].choose(ps[y].alternatives[1])
        let (snap, prov) = MetadataApplication.apply(ps, to: t)
        XCTAssertEqual(snap.year, 2012); XCTAssertEqual(prov["year"], "MusicBrainz"); XCTAssertEqual(snap.genre, "French House"); XCTAssertEqual(snap.trackNumber, 8)
    }

    func testAnAlbumFillsNumbersForTheSongsItFinds() {
        let album = items(Self.albums, .album)[0], songs = items(Self.tracks, .track)
        let a = song(), b = song("Something Else")
        let p = AlbumProposal.make(tracks: [a, b], album: album, songs: songs)
        XCTAssertEqual(p[0].changes.first { $0.field == .track }?.proposed, "8")
        XCTAssertNil(p[0].changes.first { $0.field == .title })
        XCTAssertNil(p[1].item); XCTAssertNil(p[1].changes.first { $0.field == .track })
        XCTAssertEqual(p[1].changes.first { $0.field == .year }?.proposed, "2013")
        XCTAssertNil(p[0].changes.first { $0.field == .album }, "already the same")
    }

    func testCatalogueInformationIsKeptWithTheSongAndOldLibrariesStillOpen() throws {
        var t = song(); t.catalogue = CatalogueInfo(items(Self.tracks, .track)[0])
        let d = try JSONEncoder.seemless.encode(t)
        XCTAssertEqual(try JSONDecoder.seemless.decode(Track.self, from: d).catalogue, t.catalogue)
        var o = try JSONSerialization.jsonObject(with: d) as! [String: Any]; o["catalogue"] = nil
        XCTAssertNil(try JSONDecoder.seemless.decode(Track.self, from: JSONSerialization.data(withJSONObject: o)).catalogue)
        o["catalogue"] = ["odd": true]
        XCTAssertNil(try JSONDecoder.seemless.decode(Track.self, from: JSONSerialization.data(withJSONObject: o)).catalogue, "unreadable information does not cost the song")
        let merged = t.catalogue!.merging(album: items(Self.albums, .album)[1])
        XCTAssertNil(merged.trackId, "the song entry belonged to another edition")
        XCTAssertEqual(merged.albumId, 1673536063)
        XCTAssertEqual(t.catalogue!.merging(album: items(Self.albums, .album)[0]).trackId, 617154366)
        XCTAssertEqual(t.catalogue!.releaseDay, Date(timeIntervalSince1970: 1_366_329_600))
        var here = song(), backup = song(); backup.catalogue = t.catalogue
        here = LibraryBackup.combine(here: here, backup: backup)
        XCTAssertEqual(here.catalogue, t.catalogue)
    }

    // MARK: artists

    func testOnlyLaterArtistsCountAsNew() {
        var s = ArtistProfileStore()
        XCTAssertEqual(s.newArtists(in: ["a", "b"], wanted: true), [], "an existing library is not downloaded unasked")
        XCTAssertEqual(s.newArtists(in: ["a", "b", "c"], wanted: true), ["c"])
        XCTAssertEqual(s.newArtists(in: ["a", "b", "c"], wanted: true), ["c"], "still waiting")
        s.markSeen("c")
        XCTAssertEqual(s.newArtists(in: ["a", "b", "c"], wanted: true), [])
        XCTAssertEqual(s.newArtists(in: ["a", "b", "c", "d"], wanted: false), [])
        XCTAssertEqual(s.newArtists(in: ["a", "b", "c", "d"], wanted: true), [], "arrived while the option was off")
        s.profiles["e"] = ArtistProfile(key: "e", name: "E")
        XCTAssertEqual(s.newArtists(in: ["a", "b", "c", "d", "e"], wanted: true), [], "already cached")
    }

    func testNotFoundArtistsAreAskedAboutAgainAfterAMonth() {
        var s = ArtistProfileStore(); s.notFound["x"] = Date()
        XCTAssertFalse(s.isMissing("x")); XCTAssertTrue(s.isMissing("x", now: Date().addingTimeInterval(31 * 86_400)))
        XCTAssertFalse(s.isMissing("unknown-artist"))
    }

    func testOldArtistFilesStillOpen() throws {
        let f = tmp()
        try Data(#"{"profiles":{},"notFound":{}}"#.utf8).write(to: f)
        XCTAssertNil(ArtistProfileStore.load(f).known)
    }

    func testTheCacheKeepsItsSize() throws {
        let c = ResponseCache(directory: tmp())
        for i in 0..<5 {
            c.put(URL(string: "https://e.x/\(i)")!, Data(count: 1000))
        }
        for (i, f) in try FileManager.default.contentsOfDirectory(at: c.directory, includingPropertiesForKeys: nil).enumerated() {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1_000_000 + i))], ofItemAtPath: f.path)
        }
        c.trim(maxBytes: 2500)
        XCTAssertEqual(c.byteCount, 2000)
    }

    func testOnlyFreelyLicensedPicturesAreTaken() async throws {
        let http = FakeHTTP()
        http.on("summary/A", #"{"title":"A","extract":"x","originalimage":{"source":"https://upload.wikimedia.org/wikipedia/commons/a/ab/A.jpg","width":900}}"#)
        http.on("summary/B", #"{"title":"B","extract":"x","originalimage":{"source":"https://upload.wikimedia.org/wikipedia/en/a/ab/B.jpg","width":900}}"#)
        let w = WikipediaClient(http: http, cache: nil, version: "1")
        let a = try await w.summary(title: "A"), b = try await w.summary(title: "B")
        XCTAssertEqual(a.imagePageURL, "https://commons.wikimedia.org/wiki/File:A.jpg"); XCTAssertNotNil(a.imageURL)
        XCTAssertNil(b.imageURL)
    }
}
