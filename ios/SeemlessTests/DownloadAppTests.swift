import XCTest
import AVFoundation
@testable import Seemless
import SeemlessCore

private func fixture(_ name: String) -> URL {
    let b = Bundle(for: DownloadAppTests.self)
    return b.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        ?? b.url(forResource: name, withExtension: nil, subdirectory: "CodecFixtures")!
}

/// The whole way of a download, over real HTTP from a server on this machine to a playable song in the
/// library. The catalogue entries and the server are the test's own; the real services are asked by
/// `LiveSourceTests` in the core package.
final class DownloadAppTests: XCTestCase {
    private var dir: URL!
    private var lib: LibraryModel!
    private var server: DownloadTestServer!
    private var managers: [DownloadManager] = []

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-\(UUID().uuidString)")
        lib = try LibraryModel(directory: dir)
    }
    override func tearDown() {
        managers.forEach { $0.shutDown() }
        managers = []
        server?.stop(); server = nil; lib = nil
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: helpers

    private func manager(_ c: URLSessionConfiguration = .default, free: Int64? = nil) -> DownloadManager {
        let m = DownloadManager(library: lib, configuration: c, freeSpace: free.map { f in { f } })
        managers.append(m)
        return m
    }
    private func data(_ name: String) throws -> Data { try Data(contentsOf: fixture(name)) }

    /// An available song: the test recording is 32 seconds long.
    private func entry(_ title: String, _ path: String, ms: Int64 = 32_000, size: Int64? = nil, crc: UInt32? = nil, art: String? = nil) -> DownloadPlan.Entry {
        var i = CatalogueItem(kind: .track, name: title)
        i.artist = "Ada Artist"; i.album = "Test Album"; i.durationMs = ms; i.trackId = abs(title.hashValue % 1_000_000); i.albumId = 7
        i.trackNumber = 3; i.discNumber = 1; i.genre = "Electronic"; i.releaseDate = "2019-05-01T07:00:00Z"
        return .init(item: i, status: .available(SourceCandidate(source: "test", sourceName: "Test Source", itemId: path, title: title, artist: "Ada Artist", url: server.url(path),
                                                                  fileSize: size, crc32: crc, license: "CC BY 4.0", artworkURL: art.map(server.url))))
    }
    private func wait(_ what: String, _ seconds: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(done(), "timed out: \(what)", file: file, line: line)
    }
    private func finished(_ m: DownloadManager) -> Bool { !m.queue.items.isEmpty && m.queue.pendingCount == 0 }
    private func state(_ m: DownloadManager, _ title: String) -> DownloadItem? { m.queue.items.first { $0.item.name == title } }
    private func names(_ d: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).sorted() }
    private func incoming() -> [String] { names(dir.appendingPathComponent("Downloads/Incoming")) + names(dir.appendingPathComponent("Downloads/Paused")) }

    // MARK: one song, an album

    func testASongArrivesWithMetadataArtworkAndPlaysAtOnce() throws {
        let flac = try data("groove.flac"), cover = try XCTUnwrap(UITestSeed.testImage(hue: 0.3, label: "D"))
        server = try DownloadTestServer { r in r.path == "/cover.png" ? .init(body: cover) : DownloadTestServer.file(flac, r) }
        let m = manager()
        XCTAssertEqual(m.add([entry("Harbour", "/a.flac", size: Int64(flac.count), crc: CRC32.checksum(flac), art: "/cover.png")]), 1)
        wait("the import") { finished(m) }
        let i = try XCTUnwrap(state(m, "Harbour"))
        XCTAssertEqual(i.state, .completed, i.failure?.message ?? "")
        XCTAssertEqual(i.format, "FLAC"); XCTAssertEqual(i.fileSize, Int64(flac.count))
        let t = try XCTUnwrap(lib.track(i.id))
        XCTAssertEqual([t.title, t.artist, t.album, t.genre], ["Harbour", "Ada Artist", "Test Album", "Electronic"])
        XCTAssertEqual([t.trackNumber, t.discNumber, t.year], [3, 1, 2019])
        XCTAssertEqual(t.catalogue?.releaseDate, "2019-05-01T07:00:00Z")
        XCTAssertEqual(t.provenance["title"], "Apple iTunes catalogue"); XCTAssertEqual(t.download?.source, "Test Source"); XCTAssertEqual(t.download?.license, "CC BY 4.0")
        XCTAssertEqual(try Data(contentsOf: lib.fileURL(t)), flac, "the file is kept as it came")
        XCTAssertTrue(t.hasArtwork); XCTAssertEqual(try Data(contentsOf: lib.store.artworkURL(for: t.id)), cover)
        XCTAssertEqual(incoming(), [], "nothing is left behind")
        XCTAssertEqual(lib.index.albums.count, 1)
        // on disk already, so a restart keeps it
        XCTAssertEqual(try LibraryStore(directory: dir).tracks.map(\.id), [t.id])

        // playable at once, and usable like any other song
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib), engine: engine)
        player.play([t], startAt: 0, shuffle: false)
        var loudest: Float = 0
        for _ in 0..<40 {
            let b = try engine.renderOffline(frames: 2048)
            if let c = b.floatChannelData { for n in 0..<Int(b.frameLength) { loudest = max(loudest, abs(c[0][n])) } }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertGreaterThan(loudest, 0.01, "the downloaded song is heard")
        XCTAssertEqual(player.current?.id, t.id)
        let p = lib.createPlaylist("With a download", trackIds: [t.id])
        XCTAssertEqual(lib.tracks(of: p).map(\.id), [t.id])
        // taking it off the list keeps the song
        m.remove(t.id)
        XCTAssertNotNil(lib.track(t.id)); XCTAssertTrue(lib.isAvailable(t))
    }

    func testAnAlbumInEveryFormatWithLimitedConcurrency() throws {
        let files = ["groove.flac", "groove.wav", "groove_alac.m4a", "groove_aac.m4a", "groove.mp3", "groove.ogg"]
        let all = Dictionary(uniqueKeysWithValues: try files.map { ("/" + $0, try data($0)) })
        server = try DownloadTestServer { r in var a = DownloadTestServer.file(all[r.path]!, r); a.delay = 0.02; return a }
        let m = manager()
        XCTAssertEqual(m.add(files.map { entry($0, "/" + $0) }), 6)
        XCTAssertEqual(m.add(files.map { entry($0, "/" + $0) }), 0, "nothing is queued twice")
        var most = 0
        wait("six imports", 60) { most = max(most, m.queue.items.filter { $0.state == .downloading }.count); return finished(m) }
        XCTAssertEqual(m.queue.completed.count, 6, "\(m.queue.failed.map { ($0.item.name, $0.failure?.message ?? "") })")
        let formats = Dictionary(uniqueKeysWithValues: m.queue.completed.map { ($0.item.name, $0.format ?? "") })
        XCTAssertEqual(formats["groove.flac"], "FLAC"); XCTAssertEqual(formats["groove_alac.m4a"], "ALAC")
        XCTAssertEqual(formats["groove_aac.m4a"], "AAC", "lossy audio is named as what it is"); XCTAssertEqual(formats["groove.mp3"], "MP3")
        XCTAssertLessThanOrEqual(most, 3); XCTAssertGreaterThan(most, 1)
        XCTAssertEqual(lib.tracks.count, 6)
        for t in lib.tracks { XCTAssertNoThrow(try Decoders.probe(lib.fileURL(t)), t.title) }
    }

    // MARK: what must not get in

    func testBadFilesAreRefusedWithAReason() throws {
        let flac = try data("groove.flac"), mp3 = try data("groove.mp3"), bad = try data("not_audio.mp3")
        server = try DownloadTestServer { r in
            switch r.path {
            case "/page": return .init(headers: ["Content-Type": "audio/mpeg"], body: Data("<!DOCTYPE html><html>Sign in</html>".utf8))
            case "/gone": return .init(status: 404, body: Data("no".utf8))
            case "/refused": return .init(status: 403, body: Data("no".utf8))
            case "/half": return .init(body: flac.prefix(flac.count / 2))
            case "/bad": return .init(body: bad)
            case "/mp3": return .init(body: mp3)
            default: return .init(body: flac)
            }
        }
        let m = manager()
        m.add([entry("Page", "/page"), entry("Gone", "/gone"), entry("Refused", "/refused"), entry("Half", "/half"), entry("Bad", "/bad"),
               entry("Checksum", "/x", crc: 1), entry("Another Recording", "/x", ms: 40_000), entry("Preview", "/mp3", ms: 200_000)])
        wait("all refused", 60) { finished(m) }
        func f(_ s: String) -> DownloadFailure? { state(m, s)?.failure }
        XCTAssertEqual(f("Page"), .notAudio); XCTAssertEqual(f("Gone"), .gone); XCTAssertEqual(f("Refused"), .refused)
        XCTAssertEqual(f("Half"), .damaged); XCTAssertEqual(f("Checksum"), .damaged)
        if case .some(.wrongRecording) = f("Another Recording") {} else { XCTFail("\(String(describing: f("Another Recording")))") }
        XCTAssertNotNil(f("Bad")); XCTAssertNotNil(f("Preview"))
        XCTAssertEqual(m.queue.failed.count, 8)
        XCTAssertTrue(lib.tracks.isEmpty); XCTAssertEqual(names(lib.store.musicDirectory), []); XCTAssertEqual(incoming(), [])
        XCTAssertTrue(server.requests.allSatisfy { r in server.requests.filter { $0.path == r.path }.count <= 2 }, "hopeless downloads are not repeated")
    }

    func testNotEnoughStorage() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { DownloadTestServer.file(flac, $0) }
        let m = manager(free: DownloadManager.reserve + 1000)
        m.add([entry("Harbour", "/a.flac", size: Int64(flac.count))])
        wait("the refusal") { finished(m) }
        if case .some(.storage) = state(m, "Harbour")?.failure {} else { XCTFail("no storage failure") }
        XCTAssertTrue(server.requests.isEmpty, "nothing was fetched")
    }

    func testASongAddedMeanwhileIsNotDoubled() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { r in var a = DownloadTestServer.file(flac, r); a.delay = 0.05; return a }
        let m = manager()
        m.add([entry("groove", "/a.flac")])
        wait("the start") { !server.requests.isEmpty }
        let done = expectation(description: "import")
        lib.importFiles([fixture("groove.wav")]) { [lib] t in lib!.update(t[0].id) { $0.title = "groove"; $0.artist = "Ada Artist" }; done.fulfill() }
        self.wait(for: [done], timeout: 20)
        wait("the end") { finished(m) }
        XCTAssertEqual(state(m, "groove")?.state, .failed); XCTAssertEqual(lib.tracks.count, 1)
    }

    // MARK: interruptions

    func testABrokenConnectionGoesOnWhereItStopped() throws {
        let wav = try data("groove.wav")
        var first = true
        server = try DownloadTestServer { r in
            var a = DownloadTestServer.file(wav, r)
            if first { first = false; a.cutAfter = wav.count / 2 }
            return a
        }
        let m = manager()
        m.add([entry("Harbour", "/a.wav", size: Int64(wav.count))])
        wait("the second attempt") { finished(m) }
        XCTAssertEqual(state(m, "Harbour")?.state, .completed, state(m, "Harbour")?.failure?.message ?? "")
        XCTAssertEqual(server.requests.count, 2); XCTAssertNotNil(server.requests.last?.range, "only the missing part is asked for")
        XCTAssertEqual(try Data(contentsOf: lib.fileURL(lib.tracks[0])), wav)
    }

    func testAServerWithoutRangesStartsOverAndIsNeverCalledResumable() throws {
        let wav = try data("groove.wav")
        server = try DownloadTestServer { r in var a = DownloadTestServer.file(wav, r, ranges: false); a.delay = 0.03; return a }
        let m = manager()
        m.add([entry("Harbour", "/a.wav")])
        let id = m.queue.items[0].id
        wait("some progress") { (m.meter.readings[id]?.received ?? 0) > 100_000 }
        m.pause(id)
        wait("the pause") { m.queue[id]?.resumable == false && m.queue[id]?.received == 0 }
        XCTAssertEqual(m.queue[id]?.state, .paused); XCTAssertEqual(m.queue[id]?.received, 0)
        m.resume(id)
        wait("the import") { finished(m) }
        XCTAssertEqual(m.queue[id]?.state, .completed); XCTAssertNil(server.requests.last?.range)
    }

    func testPauseAndResumeKeepWhatArrived() throws {
        let wav = try data("groove.wav")
        server = try DownloadTestServer { r in var a = DownloadTestServer.file(wav, r); a.delay = 0.03; return a }
        let m = manager()
        m.add([entry("Harbour", "/a.wav", size: Int64(wav.count))])
        let id = m.queue.items[0].id
        wait("some progress") { (m.meter.readings[id]?.received ?? 0) > 200_000 }
        XCTAssertGreaterThan(m.meter.readings[id]?.speed ?? 0, 0)
        m.pause(id)
        wait("the pause") { m.queue[id]?.resumable == true }
        XCTAssertEqual(m.queue.active.map(\.id), [id]); XCTAssertGreaterThan(m.queue[id]?.received ?? 0, 0)
        let asked = server.requests.count
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(server.requests.count, asked, "a paused download stays paused")
        m.resume(id)
        wait("the import") { finished(m) }
        XCTAssertEqual(m.queue[id]?.state, .completed); XCTAssertNotNil(server.requests.last?.range)
        XCTAssertEqual(try Data(contentsOf: lib.fileURL(lib.tracks[0])), wav)
    }

    func testAnExpiredAddressIsReplacedByAFreshOne() throws {
        let wav = try data("groove.wav")
        var signed = 1
        server = try DownloadTestServer { [unowned self] r in
            if r.path == "/song" { return .init(status: 302, headers: ["Location": server.url("/signed/\(signed)")]) }
            guard r.path == "/signed/\(signed)" else { return .init(status: 403, body: Data("expired".utf8)) }
            var a = DownloadTestServer.file(wav, r); a.delay = 0.03; return a
        }
        let m = manager()
        m.add([entry("Harbour", "/song")])
        let id = m.queue.items[0].id
        wait("some progress") { (m.meter.readings[id]?.received ?? 0) > 200_000 }
        m.pause(id)
        wait("the pause") { m.queue[id]?.resumable == true }
        signed = 2   // the address the paused transfer knows no longer works
        m.resume(id)
        wait("the import") { finished(m) }
        XCTAssertEqual(m.queue[id]?.state, .completed, m.queue[id]?.failure?.message ?? "")
        XCTAssertTrue(server.requests.contains { $0.path == "/signed/2" })
    }

    func testNoConnectionWaitsAndTriesAgain() throws {
        server = try DownloadTestServer { _ in .init() }
        let e = entry("Harbour", "/a.flac")
        server.stop()
        let m = manager()
        m.add([e])
        wait("the failure") { state(m, "Harbour")?.failure != nil }
        XCTAssertEqual(state(m, "Harbour")?.failure, .offline); XCTAssertEqual(state(m, "Harbour")?.state, .waiting)
        XCTAssertNotNil(state(m, "Harbour")?.retryAt)
    }

    /// Songs that cannot even be started are listed as failed and the ones behind them go on.
    func testBadAddressesDoNotHoldUpTheQueue() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { DownloadTestServer.file(flac, $0) }
        let bad = (1...4).map { n -> DownloadPlan.Entry in
            var c = entry("Bad \(n)", "/\(n).flac").candidate!; c.url = "ftp://example.invalid/\(n).flac"
            return .init(item: entry("Bad \(n)", "/\(n).flac").item, status: .available(c))
        }
        let m = manager()
        m.add(bad + [entry("Harbour", "/a.flac")])
        wait("the good one") { finished(m) }
        XCTAssertEqual(m.queue.failed.count, 4); XCTAssertEqual(state(m, "Harbour")?.state, .completed)
    }

    // MARK: leaving and coming back

    /// Leaving the app hands iOS more songs, coming back takes back those it has not begun, and none is lost or doubled.
    func testMoreSongsAreHandedOverForTheTimeAway() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { r in var a = DownloadTestServer.file(flac, r); a.delay = 0.02; return a }
        let m = manager()
        m.usesBackgroundSession = true   // an ordinary session stands in for iOS's own
        m.leavingLimit = 5; m.backgroundLimit = 8
        func running() -> Int { m.queue.items.filter { $0.state == .downloading }.count }
        m.returned()
        m.add((1...10).map { entry("Song \($0)", "/\($0).flac") })
        wait("the start") { running() == 3 }
        m.leaving(); XCTAssertEqual(running(), 5)
        m.enteredBackground(); XCTAssertEqual(running(), 8)
        m.returned(); XCTAssertLessThanOrEqual(running(), 3)
        wait("all songs", 60) { finished(m) }
        XCTAssertEqual(m.queue.completed.count, 10); XCTAssertEqual(Set(lib.tracks.map(\.title)).count, 10); XCTAssertEqual(lib.tracks.count, 10)
    }

    func testIOSIsAnsweredOnceEverythingIsImported() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { DownloadTestServer.file(flac, $0) }
        let m = manager()
        var answers = 0
        m.woken { answers += 1 }
        m.add([entry("Harbour", "/a.flac")])
        wait("the import") { finished(m) }
        XCTAssertEqual(answers, 0, "iOS has not said yet that this was all")
        m.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        wait("the answer") { answers > 0 }
        m.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(answers, 1)
    }

    // MARK: ending and starting the app

    func testTheQueueGoesOnAfterARestart() throws {
        let wav = try data("groove.wav"), flac = try data("groove.flac")
        server = try DownloadTestServer { r in
            if r.path == "/b.flac" { return DownloadTestServer.file(flac, r) }
            var a = DownloadTestServer.file(wav, r); a.delay = 0.05; return a
        }
        let m = manager()
        m.foregroundLimit = 1
        m.add([entry("Harbour", "/a.wav"), entry("Open Road", "/b.flac"), entry("Paused", "/c.flac"), entry("Cut Off", "/d.flac")])
        m.pause(m.queue.items[2].id)
        let ids = m.queue.items.map(\.id)
        wait("some progress") { (m.meter.readings[ids[0]]?.received ?? 0) > 100_000 }
        m.shutDown()
        // a file that arrived just before the end, but was not imported yet
        try flac.write(to: dir.appendingPathComponent("Downloads/Incoming/\(ids[1].uuidString).part"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("Downloads/Incoming/leftover"))
        // and one whose import had begun
        let work = dir.appendingPathComponent("Downloads/Incoming/\(ids[3].uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try flac.write(to: work.appendingPathComponent("\(ids[3].uuidString).flac"))

        lib = try LibraryModel(directory: dir)
        let again = manager()
        XCTAssertEqual(again.queue.items.map(\.id), ids)
        wait("the rest") { again.queue.items.filter { $0.state == .completed }.count == 3 }
        XCTAssertEqual(again.queue[ids[2]]?.state, .paused, "a paused download stays paused")
        XCTAssertEqual(Set(lib.tracks.map(\.title)), ["Harbour", "Open Road", "Cut Off"])
        XCTAssertFalse(server.requests.contains { $0.path == "/b.flac" || $0.path == "/d.flac" }, "what had arrived is not fetched again")
        XCTAssertEqual(incoming(), [])
        again.shutDown()

        lib = try LibraryModel(directory: dir)
        XCTAssertEqual(manager().queue.completed.count, 3, "the finished songs stay listed")
        XCTAssertEqual(lib.tracks.count, 3)
    }

    /// The configuration the app uses: transfers run in iOS's own process. That needs a signed app; without one
    /// the download has to arrive all the same. CI runs this test a second time, signed, with REQUIRE_BACKGROUND.
    func testIOSBackgroundSessionDeliversASong() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { DownloadTestServer.file(flac, $0) }
        let m = manager(.background(withIdentifier: "io.github.megaideath.seemless.test.\(UUID().uuidString)"))
        m.add([entry("Harbour", "/a.flac")])
        wait("the background session", 90) { finished(m) }
        XCTAssertEqual(state(m, "Harbour")?.state, .completed, state(m, "Harbour")?.failure?.message ?? "")
        print("BACKGROUND SESSION USED: \(m.usesBackgroundSession)")
        if ProcessInfo.processInfo.environment["REQUIRE_BACKGROUND"] == "1" { XCTAssertTrue(m.usesBackgroundSession, "iOS's background service delivered it") }
    }

    // MARK: playback

    func testMusicPlaysOnWhileSongsArrive() throws {
        let wav = try data("groove.wav")
        server = try DownloadTestServer { r in var a = DownloadTestServer.file(wav, r); a.delay = 0.005; return a }
        let done = expectation(description: "import")
        lib.importFiles([fixture("groove.flac")]) { _ in done.fulfill() }
        self.wait(for: [done], timeout: 20)
        lib.settings.analyzeOnPlay = false
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib), engine: engine)
        let song = lib.tracks[0]
        player.cycleRepeat()   // the song goes on for as long as the downloads take
        player.play([song], startAt: 0, shuffle: false)
        let m = manager()
        let begun = Date()
        var times: [Int: TimeInterval] = [:]
        m.add((1...6).map { entry("Song \($0)", "/\($0).wav") })
        var silent = 0, rendered = 0
        let end = Date().addingTimeInterval(90)
        while !finished(m) && Date() < end {
            // about as fast as it would be heard, so the song does not end first
            let b = try engine.renderOffline(frames: 1024)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            let n = m.queue.completed.count
            if times[n] == nil { times[n] = Date().timeIntervalSince(begun) }
            guard let c = b.floatChannelData, rendered > 20 else { rendered += 1; continue }
            rendered += 1
            if (0..<Int(b.frameLength)).allSatisfy({ c[0][$0] == 0 }) { silent += 1 }
        }
        print("ARRIVED WHILE PLAYING: \(times.sorted { $0.key < $1.key }.map { "\($0.key): \(Int($0.value * 1000)) ms" })")
        XCTAssertEqual(m.queue.completed.count, 6)
        XCTAssertEqual(player.current?.id, song.id); XCTAssertTrue(player.isPlaying)
        XCTAssertLessThanOrEqual(silent, rendered / 20, "\(silent) of \(rendered) blocks were silent")
    }

    // MARK: from the button to the plan

    @MainActor func testDiscographyIsLookedUpAndPlanned() async throws {
        server = try DownloadTestServer { _ in .init() }
        let m = manager()
        var r = DownloadRequest(artist: "Ada Artist", catalogueId: nil)
        r.artistId = nil
        let l = DownloadLookup(r, services: UITestDownloads.services)
        l.choose(.allSongs, library: lib, downloads: m)
        for _ in 0..<600 { if case .review = l.step { break }; if case .failed = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        guard case .review(let p) = l.step else { return XCTFail("\(l.step)") }
        // 13 songs on three releases; one is on two of them, two are not offered
        XCTAssertEqual([p.albumCount, p.songCount, p.duplicates, p.available.count, p.unavailable.count], [3, 12, 1, 10, 2])
        l.choose(.allAlbums, library: lib, downloads: m)
        for _ in 0..<600 { if case .review = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        guard case .review(let a) = l.step else { return XCTFail("\(l.step)") }
        XCTAssertEqual([a.albumCount, a.songCount, a.available.count], [1, 8, 6])
        // Back from the review of chosen releases returns to them with their marks
        l.choose(.chooseReleases, library: lib, downloads: m)
        for _ in 0..<600 { if case .releases = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        guard case .releases(let list, _) = l.step else { return XCTFail("\(l.step)") }
        l.picked = [list[0].id]
        l.choose([list[0]], library: lib, downloads: m)
        for _ in 0..<600 { if case .review = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        l.back()
        guard case .releases(let same, _) = l.step else { return XCTFail("\(l.step)") }
        XCTAssertEqual(same, list); XCTAssertEqual(l.picked, [list[0].id])
        l.back()
        guard case .choose = l.step else { return XCTFail("\(l.step)") }
    }
}
