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
    private var managers: [DownloadQueueManager] = []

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

    private func manager(_ c: URLSessionConfiguration = .default, free: Int64? = nil) -> DownloadQueueManager {
        let m = DownloadQueueManager(library: lib, configuration: c, freeSpace: free.map { f in { f } })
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
    private func wait(_ what: String, _ seconds: TimeInterval = 120, file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(done(), "timed out: \(what)", file: file, line: line)
    }
    private func finished(_ m: DownloadQueueManager) -> Bool { !m.queue.items.isEmpty && m.queue.pendingCount == 0 }
    private func state(_ m: DownloadQueueManager, _ title: String) -> DownloadItem? { m.queue.items.first { $0.item.name == title } }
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
        XCTAssertEqual(i.format, "AAC", "lossless files become AAC")
        let t = try XCTUnwrap(lib.track(i.id))
        XCTAssertEqual([t.title, t.artist, t.album, t.genre], ["Harbour", "Ada Artist", "Test Album", "Electronic"])
        XCTAssertEqual([t.trackNumber, t.discNumber, t.year], [3, 1, 2019])
        XCTAssertEqual(t.catalogue?.releaseDate, "2019-05-01T07:00:00Z")
        XCTAssertEqual(t.provenance["title"], "Apple iTunes catalogue"); XCTAssertEqual(t.download?.source, "Test Source"); XCTAssertEqual(t.download?.license, "CC BY 4.0")
        XCTAssertEqual(t.fileName, "\(t.id.uuidString).m4a"); XCTAssertEqual(i.fileSize, t.fileSize)
        let real = try XCTUnwrap(MP4AudioInfo.read(lib.fileURL(t)))
        XCTAssertEqual(real.codec, .aacLC); XCTAssertEqual(t.download?.bitrate, real.bitrate); XCTAssertEqual(t.download?.convertedFrom, "FLAC")
        XCTAssertEqual(Double(t.durationMs), 32_000, accuracy: 60)
        // the file carries everything itself, for this app and any other
        let tags = try XCTUnwrap(FileTags.read(url: lib.fileURL(t)))
        XCTAssertEqual([tags.title, tags.artist, tags.album, tags.genre], ["Harbour", "Ada Artist", "Test Album", "Electronic"]); XCTAssertEqual(tags.dates.release, "2019-05-01")
        XCTAssertEqual(AssetTags.read(lib.fileURL(t)).artwork, cover, "iOS finds the cover in the file")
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
        wait("six imports", 240) { most = max(most, m.queue.items.filter { $0.state == .downloading }.count); return finished(m) }
        XCTAssertEqual(m.queue.completed.count, 6, "\(m.queue.failed.map { ($0.item.name, $0.failure?.message ?? "") })")
        let formats = Dictionary(uniqueKeysWithValues: m.queue.completed.map { ($0.item.name, $0.format ?? "") })
        XCTAssertEqual(Set(formats.values), ["AAC"])
        func song(_ n: String) throws -> Track { try XCTUnwrap(lib.tracks.first { $0.title == n }) }
        XCTAssertEqual(try song("groove.flac").download?.convertedFrom, "FLAC"); XCTAssertEqual(try song("groove_alac.m4a").download?.convertedFrom, "ALAC")
        XCTAssertEqual(try song("groove.mp3").download?.convertedFrom, "MP3", "a converted lossy file says so")
        XCTAssertNil(try song("groove_aac.m4a").download?.convertedFrom, "AAC is not encoded again")
        for n in files {
            let t = try song(n), i = try XCTUnwrap(MP4AudioInfo.read(lib.fileURL(t)), n)
            print("AAC \(n): \(i)")
            XCTAssertEqual(i.codec, .aacLC, n); XCTAssertEqual(t.fileName.suffix(4), ".m4a"); XCTAssertEqual(Double(t.durationMs), 32_000, accuracy: 150, n)
        }
        XCTAssertLessThanOrEqual(most, 3); XCTAssertGreaterThan(most, 1)
        XCTAssertEqual(lib.tracks.count, 6)
        for t in lib.tracks { XCTAssertNoThrow(try Decoders.probe(lib.fileURL(t)), t.title) }
    }

    // MARK: AAC

    private func made(_ name: String, codec: String) throws -> AACDownloadService.Output { try AACDownloadService.prepare(fixture(name), codec: codec, in: dir) }

    /// What arrives as AAC keeps every bit of its audio; what is lossless becomes AAC of the right rate and sounds the same.
    func testAACIsKeptAndLosslessIsEncodedOnce() throws {
        let kept = try made("groove_aac.m4a", codec: "AAC")
        XCTAssertEqual(kept.file, fixture("groove_aac.m4a")); XCTAssertNil(kept.convertedFrom)
        let new = try made("groove.flac", codec: "FLAC")
        XCTAssertEqual(new.info.codec, .aacLC)
        func read(_ u: URL) throws -> [Float] {
            let s = try Decoders.open(u); defer { s.close() }
            var out: [Float] = [], b = [Float](repeating: 0, count: 4096 * s.channels)
            while true { let n = try b.withUnsafeMutableBufferPointer { try s.read(into: $0.baseAddress!, maxFrames: 4096) }; if n <= 0 { return out }; for i in 0..<n { out.append(b[i * s.channels]) } }
        }
        let a = try read(fixture("groove.flac")), b = try read(new.file)
        XCTAssertLessThan(abs(a.count - b.count), 2_000)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in 0..<min(a.count, b.count) { let x = Double(a[i]), y = Double(b[i]); ab += x * y; aa += x * x; bb += y * y }
        print("AAC of FLAC: \(new.info), alike \(ab / (aa * bb).squareRoot())")
        XCTAssertGreaterThan(ab / (aa * bb).squareRoot(), 0.98, "the same music, at the same place")
    }

    /// A stereo file at 96 kHz, as hi-res stores sell them: 48 kHz AAC at about 256 kbit/s.
    func testHighSampleRatesAreBroughtDown() throws {
        let u = dir.appendingPathComponent("hi.wav"), f = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 96_000, channels: 2))
        try autoreleasepool {
            let w = try AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 96_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false])
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 96_000 * 6)); b.frameLength = 96_000 * 6
            var seed: UInt32 = 1
            for i in 0..<Int(b.frameLength) { seed = seed &* 1_664_525 &+ 1_013_904_223; let n = Float(seed >> 16) / 65_536 - 0.5; b.floatChannelData![0][i] = n * 0.4; b.floatChannelData![1][i] = sinf(Float(i) * 0.05) * 0.3 + n * 0.1 }
            try w.write(from: b)
        }
        let o = try AACDownloadService.prepare(u, codec: "PCM (WAV)", in: dir)
        print("AAC of 96 kHz: \(o.info)")
        XCTAssertEqual(o.info.codec, .aacLC); XCTAssertEqual(o.info.sampleRate, 48_000); XCTAssertEqual(Double(o.info.bitrate), 256_000, accuracy: 40_000); XCTAssertEqual(Double(o.info.durationMs), 6_000, accuracy: 120)
        XCTAssertEqual(AACDownloadService.outputRate(88_200), 44_100); XCTAssertEqual(AACDownloadService.outputRate(192_000), 48_000)
    }

    func testCreditsAreSavedAndAKnownRecordingIsNotDoubled() throws {
        let flac = try data("groove.flac")
        server = try DownloadTestServer { DownloadTestServer.file(flac, $0) }
        var k = SongCredits(source: "MusicBrainz"); k.isrcs = ["GBAAA0000001"]; k.label = "Ada Records"; k.composers = ["Ben"]; k.originalDate = "1999-01-02"
        let m = DownloadQueueManager(library: lib, configuration: .default, credits: { _ in k })
        managers.append(m)
        m.add([entry("Harbour", "/a.flac")])
        wait("the import") { finished(m) }
        let t = try XCTUnwrap(lib.tracks.first)
        XCTAssertEqual(t.catalogue?.credits, k); XCTAssertEqual(t.composer, "Ben"); XCTAssertEqual(t.dates, SongDates(original: "1999-01-02", release: "2019-05-01"))
        let d = try Data(contentsOf: lib.fileURL(t))
        XCTAssertNotNil(d.range(of: Data("GBAAA0000001".utf8))); XCTAssertNotNil(d.range(of: Data("Ada Records".utf8)))
        m.add([entry("Harbour Under Another Name", "/b.flac")])
        wait("the refusal") { finished(m) }
        XCTAssertEqual(lib.tracks.count, 1); XCTAssertEqual(m.queue.failed.count, 1); XCTAssertEqual(incoming(), [])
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
        let m = manager(free: DownloadQueueManager.reserve + 1000)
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
        m.add([entry("Harbour", "/a.wav", size: Int64(wav.count), crc: CRC32.checksum(wav))])
        wait("the second attempt") { finished(m) }
        XCTAssertEqual(state(m, "Harbour")?.state, .completed, state(m, "Harbour")?.failure?.message ?? "")
        XCTAssertEqual(server.requests.count, 2); XCTAssertNotNil(server.requests.last?.range, "only the missing part is asked for")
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
        m.add([entry("Harbour", "/a.wav", size: Int64(wav.count), crc: CRC32.checksum(wav))])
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
        XCTAssertEqual(m.queue[id]?.state, .completed, m.queue[id]?.failure?.message ?? ""); XCTAssertNotNil(server.requests.last?.range)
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
        wait("all songs", 240) { finished(m) }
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
        wait("the rest", 120) { again.queue.items.filter { $0.state == .completed }.count == 3 }
        XCTAssertEqual(again.queue[ids[2]]?.state, .paused, "a paused download stays paused")
        XCTAssertEqual(Set(lib.tracks.map(\.title)), ["Harbour", "Open Road", "Cut Off"])
        XCTAssertFalse(server.requests.contains { $0.path == "/b.flac" || $0.path == "/d.flac" }, "what had arrived is not fetched again")
        XCTAssertEqual(incoming(), [])
        again.shutDown()

        lib = try LibraryModel(directory: dir)
        let last = manager()
        XCTAssertEqual(last.queue.completed.count, 3, "the finished songs stay listed")
        XCTAssertEqual(lib.tracks.count, 3)
        // the history holds what this queue finished, and clearing Completed leaves it alone
        XCTAssertEqual(Set(last.history.entries.map(\.id)), Set(lib.tracks.map(\.id)))
        last.clearCompleted()
        XCTAssertEqual(last.queue.completed.count, 0); XCTAssertEqual(last.history.entries.count, 3)
        last.clearHistory()
        XCTAssertEqual(last.history.entries.count, 0); XCTAssertEqual(lib.tracks.count, 3, "the songs stay")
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
        let end = Date().addingTimeInterval(240)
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
        l.choose(.chooseAlbums, library: lib, downloads: m)
        for _ in 0..<600 { if case .releases = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        guard case .releases(let list) = l.step else { return XCTFail("\(l.step)") }
        l.picked = [list[0].id]
        l.choose([list[0]], library: lib, downloads: m)
        for _ in 0..<600 { if case .review = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        l.back()
        guard case .releases(let same) = l.step else { return XCTFail("\(l.step)") }
        XCTAssertEqual(same, list); XCTAssertEqual(l.picked, [list[0].id])
        l.back()
        guard case .choose = l.step else { return XCTFail("\(l.step)") }
    }

    /// The songs of an imported list have no length and no catalogue number; both come from the catalogue.
    @MainActor func testAnImportedSongListIsLookedUpAndPlanned() async throws {
        server = try DownloadTestServer { _ in .init() }
        let m = manager()
        let list = SongList(name: "Mix", rows: ["Pebble", "Homeward", "Not in the Catalogue"].map { .init(title: $0, artist: UITestDownloads.artist) })
        let l = DownloadLookup(DownloadRequest(list: list.rows.map(\.item), named: list.name), services: UITestDownloads.services)
        l.choose(.song, library: lib, downloads: m)
        for _ in 0..<600 { if case .review = l.step { break }; if case .failed = l.step { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        guard case .review(let p) = l.step else { return XCTFail("\(l.step)") }
        XCTAssertEqual(p.title, "Mix")
        XCTAssertEqual(p.available.map(\.item.name), ["Pebble"]); XCTAssertEqual(p.available.first?.item.trackId, 1100)
        XCTAssertEqual(p.unavailable.map(\.item.name), ["Homeward", "Not in the Catalogue"])
    }
}
