import XCTest
@testable import SeemlessCore

final class AlbumInfoTests: XCTestCase {
    private func fetcher(_ http: FakeHTTP) -> AlbumInfoFetcher {
        let g = PoliteGetter(name: "MusicBrainz", http: http, cache: nil, limiter: nil, headers: [:])
        let w = PoliteGetter(name: "Wikipedia", http: http, cache: nil, limiter: nil, headers: [:])
        return AlbumInfoFetcher(musicBrainz: MusicBrainzClient(getter: g), wikipedia: WikipediaClient(getter: w))
    }
    private let groups = #"{"release-groups":[{"id":"rg-1","title":"Hurry Up, We're Dreaming","first-release-date":"2011-10-18"},{"id":"rg-2","title":"Saturdays = Youth"}]}"#

    func testDescriptionFromTheAlbumsOwnArticle() async throws {
        let http = FakeHTTP()
        http.on("release-group?", groups)
        http.on("release-group/rg-1", #"{"relations":[{"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q123"}}]}"#)
        http.on("wikidata.org/w/api.php", #"{"entities":{"Q123":{"sitelinks":{"enwiki":{"title":"Hurry Up, We're Dreaming"}}}}}"#)
        http.on("page/summary/", #"{"type":"standard","title":"Hurry Up, We're Dreaming","extract":"The sixth studio album by M83."}"#)
        let info = try await fetcher(http).fetch(artistMusicBrainzId: "art-m83", album: "Hurry Up, We're Dreaming (Deluxe Edition)")
        XCTAssertEqual(info.releaseGroupId, "rg-1")
        XCTAssertEqual(info.firstReleaseDate, "2011-10-18")
        XCTAssertEqual(info.summary?.extract, "The sixth studio album by M83.")
    }

    func testNoGuessing() async throws {
        let http = FakeHTTP()
        http.on("release-group?", groups)
        do { _ = try await fetcher(http).fetch(artistMusicBrainzId: "art-m83", album: "Dead Cities"); XCTFail("no title match, no description") }
        catch { XCTAssertEqual(error as? OnlineError, .notFound) }
        http.on("release-group/rg-2", #"{"relations":[]}"#)
        let info = try await fetcher(http).fetch(artistMusicBrainzId: "art-m83", album: "saturdays = youth")
        XCTAssertNil(info.summary, "an album without a linked article has no description")
        XCTAssertFalse(http.requests.contains { $0.absoluteString.contains("wikipedia") })
    }
}
