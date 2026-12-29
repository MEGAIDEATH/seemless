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
}
