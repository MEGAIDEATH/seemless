import XCTest
@testable import SeemlessCore

final class MotionArtworkTests: XCTestCase {
    private let base = URL(string: "https://video.example/a/b_default.m3u8")!
    private let master = """
    #EXTM3U
    #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=900000,BANDWIDTH=1200000,CODECS="avc1.64001f",RESOLUTION=486x486
    small.m3u8
    #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=4000000,CODECS="avc1.640020,mp4a",RESOLUTION=768x768
    mid-avc.m3u8
    #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=2000000,CODECS="hvc1.2.4",RESOLUTION=768x768
    mid.m3u8
    #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=1000000,CODECS="dvh1.05",RESOLUTION=768x768
    hdr.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=9000000,CODECS="hvc1",RESOLUTION=2160x2160
    https://video.example/large.m3u8
    """
    private let media = """
    #EXTM3U
    #EXT-X-MAP:URI="clip.mp4",BYTERANGE="12@0"
    #EXTINF:2.0,
    #EXT-X-BYTERANGE:8@12
    clip.mp4
    #EXTINF:2.0,
    #EXT-X-BYTERANGE:5
    clip.mp4
    #EXT-X-ENDLIST
    """

    func testTheRightSizeIsChosen() {
        let v = VideoPlaylist.variants(master, at: base)
        XCTAssertEqual(v.count, 5); XCTAssertEqual(v[1].codecs, "avc1.640020,mp4a", "a comma in quotes")
        XCTAssertEqual(VideoPlaylist.choose(v, pixels: 720)?.url.absoluteString, "https://video.example/a/mid.m3u8", "small, sharp and not HDR")
        XCTAssertEqual(VideoPlaylist.choose(v, pixels: 4_000)?.width, 2160); XCTAssertNil(VideoPlaylist.choose([], pixels: 1))
    }

    func testPiecesAreJoinedAndProtectedOnesRefused() {
        let clip = URL(string: "https://video.example/a/clip.mp4")!
        XCTAssertEqual(VideoPlaylist.pieces(media, at: base), [.init(url: clip, range: 0..<25)])
        XCTAssertNil(VideoPlaylist.pieces(media.replacingOccurrences(of: "#EXTINF:2.0,\n#EXT-X-BYTERANGE:8", with: "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\"\n#EXT-X-BYTERANGE:8"), at: base))
        XCTAssertNil(VideoPlaylist.pieces(media.replacingOccurrences(of: "#EXT-X-ENDLIST", with: ""), at: base), "a live one has no end")
        XCTAssertNil(VideoPlaylist.pieces(media.replacingOccurrences(of: "\nclip.mp4", with: "\nhttp://video.example/clip.mp4"), at: base), "only over a safe connection")
    }

    func testAClipIsSavedWhole() async throws {
        let file = Data([0, 0, 0, 12]) + Data("ftypiso5".utf8) + Data((0..<13).map { UInt8($0) })
        struct Fake: HTTPFetching {
            let answer: @Sendable (URL, String?) -> (Data, Int)
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) { answer(url, headers["Range"]) }
        }
        let page = #"{"videoArtwork":{"dictionary":{"motionDetailSquare":{"previewFrame":{"url":"https://x/{w}x{h}bb.{f}","width":3840},"video":"https://mvod.itunes.apple.com/a/b_default.m3u8"}}}}"#
        let master = master, media = media
        let m = MotionArtwork(http: Fake { u, range in
            if u.host == "music.apple.com" { return u.path == "/us/album/7" ? (Data(page.utf8), 200) : (Data(), 404) }
            if u.lastPathComponent == "b_default.m3u8" { return (Data(master.utf8), 200) }
            if u.pathExtension == "m3u8" { return (Data(media.utf8), 200) }
            return range == "bytes=0-24" ? (file, 206) : (Data(), 416)
        }, interval: 0)
        let u = try await m.address(.album(7)), none = try await m.address(.album(8)), saved = try await m.clip(XCTUnwrap(u))
        XCTAssertEqual(u?.absoluteString, "https://mvod.itunes.apple.com/a/b_default.m3u8"); XCTAssertNil(none); XCTAssertEqual(saved, file)
        XCTAssertNil(MotionArtwork.parse(page, .artist(1)), "a release's cover is not the artist's picture")
        XCTAssertNil(MotionArtwork.parse(page.replacingOccurrences(of: "mvod.itunes.apple.com", with: "evil.example"), .album(7)))
    }

    func testTheIndexKnowsWhatToAskForAndWhen() throws {
        func song(_ title: String, _ artist: String, _ album: String, _ albumId: Int?, _ artistId: Int?) -> Track {
            var t = Track(id: UUID(), fileName: title + ".mp3", title: title, artist: artist, album: album, durationMs: 200_000, format: "mp3", sampleRate: 44_100, channels: 2, fileSize: 1)
            if albumId != nil || artistId != nil { var c = CatalogueInfo(CatalogueItem(kind: .track, name: title)); c.albumId = albumId; c.artistId = artistId; t.catalogue = c }
            return t
        }
        let index = LibraryIndex(tracks: [song("One", "The Band", "First", 11, 1), song("Two", "The Band", "First", 11, 1), song("Three", "The Band", "First", 12, nil), song("Other", "Someone", "Plain", nil, nil)])
        let wishes = MotionIndex.wishes(index, followed: [FollowedArtist(name: "The Band", catalogueId: 5), FollowedArtist(name: "Far Away", catalogueId: 9)])
        XCTAssertEqual(wishes.count, 5)
        let first = try XCTUnwrap(wishes.first { if case .album("First", _) = $0.kind { return true }; return false })
        XCTAssertEqual(first.number, 11, "the number most songs carry")
        XCTAssertEqual(wishes.first { $0.kind == .artist("The Band") }?.number, 5, "the followed artist is the one the user chose")
        XCTAssertEqual(wishes.first { $0.kind == .artist("Far Away") }?.number, 9)
        let plain = try XCTUnwrap(wishes.first { if case .album("Plain", _) = $0.kind { return true }; return false })
        XCTAssertNil(plain.number)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var i = MotionIndex()
        XCTAssertTrue(i.isDue(first)); i.learn(first, number: 11, now: now); XCTAssertNil(i.clip(album: first.key))
        i.answers["album-11"] = .init(at: now, bytes: 300)
        XCTAssertFalse(i.isDue(first), "saved once"); XCTAssertEqual(i.clip(album: first.key), "album-11"); XCTAssertEqual(i.bytes, 300)
        i.answers["album-11"] = .init(at: now, bytes: nil)
        XCTAssertFalse(i.isDue(first), "searched once, also without a result"); XCTAssertEqual(i.clips, 0)
        i.learn(plain, number: nil, now: now); XCTAssertFalse(i.isDue(plain), "not in the catalogue: not asked again")
        XCTAssertFalse(i.isDue(.init(key: first.key, kind: first.kind, number: 99)), "another number does not start a new search")
        i.answers["artist-5"] = .init(at: now, bytes: 10); i.forgetClips(); XCTAssertEqual(Set(i.answers.keys), ["album-11"], "deleting the clips keeps what has none")
        XCTAssertTrue(MotionIndex.isFinal(OnlineError.unavailable("", 410))); XCTAssertFalse(MotionIndex.isFinal(OnlineError.unavailable("", 503))); XCTAssertFalse(MotionIndex.isFinal(URLError(.timedOut)))
        XCTAssertEqual(try JSONDecoder().decode(MotionIndex.self, from: JSONEncoder().encode(i)), i)
    }
}
