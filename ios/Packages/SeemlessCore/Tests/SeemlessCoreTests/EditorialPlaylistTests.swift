import XCTest
@testable import SeemlessCore

final class EditorialPlaylistTests: XCTestCase {
    private struct Fake: HTTPFetching {
        let answer: @Sendable (URL) -> (Data, Int)
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) { answer(url) }
    }
    private static let feed = #"{"feed":{"results":[{"id":"pl.abc123","name":"Hits","url":"https://music.apple.com/us/playlist/hits/pl.abc123","artworkUrl100":"https://is1.example/a/100x100bb.jpg"},{"id":"pl.u-someone","name":"Mine","url":"https://music.apple.com/us/playlist/m/pl.u-someone"},{"id":"pl.evil","name":"Elsewhere","url":"https://evil.example/x"}]}}"#
    private static let page = #"<script id=schema type="application/ld+json">{"@type":"MusicPlaylist","description":"Big &amp; loud","track":[{"url":"https://music.apple.com/us/song/one/11111"},{"url":"https://music.apple.com/us/song/two/22222"},{"url":"https://music.apple.com/us/song/one/11111"}]}</script>{"motionDetailTall":{"previewFrame":{"w":1},"video":"https://mvod.itunes.apple.com/t/x.m3u8"}}"#

    func testAPlaylistOfApplesIsReadWithItsSongs() async throws {
        let c = AppleMusicCatalogService(client: ITunesDiscoveryClient(http: Fake { u in
            if u.path.hasSuffix("playlists.json") { return (Data(Self.feed.utf8), 200) }
            if u.path == "/us/playlist/pl.abc123" { return (Data(Self.page.utf8), 200) }
            if u.path == "/lookup" { return (Data(#"{"resultCount":2,"results":[{"wrapperType":"track","kind":"song","trackId":22222,"trackName":"Two","artistName":"B"},{"wrapperType":"track","kind":"song","trackId":11111,"trackName":"One","artistName":"A"}]}"#.utf8), 200) }
            return (Data(), 404)
        }, cache: nil, limiter: RateLimiter(interval: 0)))
        let s = EditorialPlaylistService(c, interval: 0), l = try await s.popular()
        XCTAssertEqual(l.map(\.id), ["pl.abc123"], "users' own playlists and other addresses are left out")
        XCTAssertEqual(l[0].artwork(pixels: 1200), "https://is1.example/a/1200x1200bb.jpg")
        XCTAssertEqual(EditorialPlaylist(id: "", name: "", url: "", artworkURL: "https://x.example/f.png/100x100SC.DN02.jpg?l=en-US").artwork(pixels: 800), "https://x.example/f.png/800x800SC.DN02.jpg?l=en-US")
        let got = try await s.contents(l[0])
        XCTAssertEqual(got.songs.map(\.name), ["One", "Two"], "Apple's order"); XCTAssertEqual(got.about, "Big & loud")
        XCTAssertEqual(got.motion?.absoluteString, "https://mvod.itunes.apple.com/t/x.m3u8")
        do { _ = try await s.contents(.init(id: "pl.gone", name: "", url: "")); XCTFail("a missing page is an error") } catch {}
        do { _ = try await s.contents(.init(id: "../x", name: "", url: "")); XCTFail("only Apple's identifiers") } catch {}
    }
}
