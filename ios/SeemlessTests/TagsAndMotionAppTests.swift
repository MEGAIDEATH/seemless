import XCTest
import AVFoundation
@testable import Seemless
@testable import SeemlessCore

/// Auto Fix Tags and Animated Artwork as the app runs them, with a made-up catalogue.
@MainActor final class TagsAndMotionAppTests: XCTestCase {
    private final class Web: HTTPFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [URL] = []
        let answer: (URL) -> (Data, Int)
        init(_ a: @escaping (URL) -> (Data, Int)) { answer = a }
        var count: Int { lock.lock(); defer { lock.unlock() }; return log.count }
        private func note(_ u: URL) { lock.lock(); log.append(u); lock.unlock() }
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) { note(url); return answer(url) }
    }
    private var dir: URL!
    private var lib: LibraryModel!
    private let keys = ["tagFix.byItself", "motion.on", "motion.wifi", "motion.room"]

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tags-\(UUID().uuidString)")
        lib = try LibraryModel(directory: dir)
        lib.settings.onlineDiscovery = true
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }
    override func tearDown() async throws {
        lib = nil
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        try? FileManager.default.removeItem(at: dir)
    }
    private func add(_ title: String, artist: String?, album: String?) throws -> Track {
        let name = "\(UUID().uuidString).wav"
        try FileManager.default.createDirectory(at: lib.store.musicDirectory, withIntermediateDirectories: true)
        let d = try XCTUnwrap(UITestSeed.tone(seconds: 0.2, frequency: 300) as Data?)
        try d.write(to: lib.store.musicDirectory.appendingPathComponent(name))
        let t = Track(fileName: name, title: title, artist: artist, album: album, durationMs: 200_000, format: "WAV", sampleRate: 44_100, channels: 1, fileSize: Int64(d.count))
        lib.store.add(t); lib.refresh()
        return t
    }
    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<600 where !done() { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), "timed out: \(what)")
    }
    private static let row: [String: Any] = ["wrapperType": "track", "kind": "song", "trackId": 71, "trackName": "Slow River", "collectionId": 7, "collectionName": "Harbour", "artistId": 1, "artistName": "Ada",
                                            "trackNumber": 3, "discNumber": 1, "trackCount": 9, "trackTimeMillis": 200_400, "releaseDate": "2021-04-02T07:00:00Z", "primaryGenreName": "Ambient"]
    private static let album: [String: Any] = ["wrapperType": "collection", "collectionId": 7, "collectionName": "Harbour", "artistId": 1, "artistName": "Ada", "releaseDate": "2021-04-02T07:00:00Z", "trackCount": 9]
    private func json(_ rows: [[String: Any]]) -> (Data, Int) { ((try? JSONSerialization.data(withJSONObject: ["results": rows])) ?? Data(), 200) }

    func testASongIsFixedOnceAndMarked() async throws {
        let bad = try add("slow river (Official Video)", artist: "ada", album: nil), odd = try add("Nobody Knows This", artist: "Nobody", album: nil)
        let web = Web { [json] u in json(u.absoluteString.contains("river") || u.absoluteString.contains("River") ? [Self.row] : []) }
        let fixer = TagFixService(library: lib, catalogue: AppleMusicCatalogService(http: web, cache: nil))
        fixer.fixAll()
        await until("both looked at") { fixer.progress == nil && fixer.result != nil }
        let t = try XCTUnwrap(lib.track(bad.id)), o = try XCTUnwrap(lib.track(odd.id))
        XCTAssertEqual([t.title, t.artist, t.album], ["Slow River", "Ada", "Harbour"]); XCTAssertEqual(t.trackNumber, 3); XCTAssertEqual(t.catalogue?.albumId, 7)
        XCTAssertNotNil(t.tagsFixedAt, "it is labelled"); XCTAssertEqual(t.originalTags?.title, "slow river (Official Video)")
        XCTAssertEqual(o.title, "Nobody Knows This"); XCTAssertNil(o.tagsFixedAt); XCTAssertNotNil(o.tagsUnknownAt)
        XCTAssertNotNil(AVURLAsset(url: lib.fileURL(t)).url); XCTAssertNoThrow(try AVAudioFile(forReading: lib.fileURL(t)), "the file still plays")

        let asked = web.count
        fixer.fixAll()
        await until("nothing to do") { fixer.progress == nil }
        XCTAssertEqual(web.count, asked, "neither is asked for again")
        fixer.putBack(bad.id)
        XCTAssertEqual(lib.track(bad.id)?.title, "slow river (Official Video)"); XCTAssertNil(lib.track(bad.id)?.tagsFixedAt)
    }

    func testAMovingCoverIsSavedShownAndDeleted() async throws {
        let clip = UITestSeed.clip
        XCTAssertGreaterThan(clip.count, 1_000)
        let song = try add("Slow River", artist: "Ada", album: "Harbour"), page = #"{"motionDetailSquare":{"previewFrame":{},"video":"https://mvod.itunes.apple.com/a/clip_default.m3u8"}}"#
        let web = Web { [json] u in
            if u.host == "itunes.apple.com" { return json(u.absoluteString.contains("entity=album") ? [Self.album] : []) }
            if u.path.contains("/album/7") { return (Data(page.utf8), 200) }
            if u.lastPathComponent == "clip_default.m3u8" { return (Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=9,RESOLUTION=360x360,CODECS=\"avc1.64001f\"\nc.m3u8\n".utf8), 200) }
            if u.pathExtension == "m3u8" { return (Data("#EXTM3U\n#EXT-X-MAP:URI=\"clip.mp4\",BYTERANGE=\"100@0\"\n#EXTINF:2,\n#EXT-X-BYTERANGE:\(clip.count - 100)\nclip.mp4\n#EXT-X-ENDLIST\n".utf8), 200) }
            return u.pathExtension == "mp4" ? (clip, 200) : (Data(), 404)
        }
        let motion = MotionArtworkService(library: lib, catalogue: AppleMusicCatalogService(http: web, cache: nil), http: web, interval: 0)
        XCTAssertFalse(motion.isOn, "nothing is downloaded before the user asks for it")
        motion.start()
        await until("saved") { motion.progress == nil && motion.result != nil }
        let file = try XCTUnwrap(motion.clip(of: song))
        XCTAssertEqual(try Data(contentsOf: file), clip); XCTAssertEqual(motion.index.clips, 1)
        XCTAssertNil(motion.clip(artist: "ada"), "not every artist has one")
        let kept = try JSONDecoder().decode(MotionIndex.self, from: Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("index.json")))
        XCTAssertEqual(kept, motion.index, "also what was not found is written down")

        // it really plays, over and over
        let view = LoopingVideoView(frame: CGRect(x: 0, y: 0, width: 200, height: 200)), window = UIWindow(frame: view.frame)
        window.rootViewController = UIViewController(); window.isHidden = false; window.rootViewController?.view.addSubview(view)
        view.show(file); view.wants = true
        let layer = try XCTUnwrap(view.layer as? AVPlayerLayer)
        await until("the first picture") { layer.isReadyForDisplay }
        await until("it moves") { (layer.player?.currentTime().seconds ?? 0) > 0.2 }
        view.show(nil); window.isHidden = true

        // kept for the next start, without asking again
        let asked = web.count, later = MotionArtworkService(library: lib, catalogue: AppleMusicCatalogService(http: web, cache: nil), http: web, interval: 0)
        XCTAssertEqual(later.clip(of: song), file)
        later.start(); await until("nothing new") { later.progress == nil && later.result != nil }
        XCTAssertEqual(web.count, asked)
        later.deleteAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)); XCTAssertNil(later.clip(of: song))
        // the artist without a clip is not searched again, the deleted cover can be
        let again = MotionArtworkService(library: lib, catalogue: AppleMusicCatalogService(http: web, cache: nil), http: web, interval: 0)
        XCTAssertEqual(MotionIndex.wishes(lib.index, followed: []).filter { again.index.isDue($0) }.count, 1)
    }

    /// With Apple's real server, only when this test is asked for by name (it then has a place for screenshots).
    func testARealAnimatedCoverPlaysFromItsFile() async throws {
        guard ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] != nil else { throw XCTSkip("needs the internet") }
        for s in [MotionArtwork.Subject.album(1499378108), .artist(271256)] {
            let source = MotionArtwork(http: URLSessionFetcher())
            let page = try await source.address(s), saved = try await source.clip(XCTUnwrap(page), pixels: 900)
            let d = try XCTUnwrap(saved), file = dir.appendingPathComponent(s.name + ".mp4")
            try d.write(to: file)
            let asset = AVURLAsset(url: file), playable = try await asset.load(.isPlayable), length = try await asset.load(.duration).seconds
            let tracks = try await asset.loadTracks(withMediaType: .video)
            print("LIVE \(s.name): \(d.count) bytes, \(length) s, playable \(playable), \(try await tracks.first?.load(.naturalSize) ?? .zero)")
            XCTAssertTrue(playable); XCTAssertEqual(tracks.count, 1)
            let view = LoopingVideoView(frame: CGRect(x: 0, y: 0, width: 200, height: 200)), window = UIWindow(frame: view.frame)
            window.rootViewController = UIViewController(); window.isHidden = false; window.rootViewController?.view.addSubview(view)
            view.show(file); view.wants = true
            await until("it moves") { ((view.layer as? AVPlayerLayer)?.player?.currentTime().seconds ?? 0) > 0.5 }
            view.show(nil); window.isHidden = true
        }
    }
}
