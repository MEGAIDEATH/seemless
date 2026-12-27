import XCTest
import AVFoundation
@testable import Seemless
import SeemlessCore

private func fixture(_ name: String) -> URL {
    let b = Bundle(for: PlaybackStabilityAppTests.self)
    return b.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        ?? b.url(forResource: name, withExtension: nil, subdirectory: "CodecFixtures")!
}

/// The player, its background work and the engine under stress (simulator, offline rendering).
final class PlaybackStabilityAppTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("stability-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func library(_ files: [String]) throws -> LibraryModel {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles(files.map(fixture)) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 60)
        XCTAssertEqual(lib.tracks.count, files.count)
        lib.settings.autoMix.enabled = false
        lib.settings.shuffle = false
        return lib
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// Plays offline and lets the player notice, until `done` or the time is up.
    private func play(_ engine: PlaybackEngine, seconds: TimeInterval = 20, until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline {
            for _ in 0..<8 { _ = try engine.renderOffline(frames: 2048) }
            spin(0.02)
        }
    }

    func testRapidSkippingEndsOnTheRightSongWithoutLeftoverWork() throws {
        let lib = try library(["groove.flac", "groove.mp3", "groove_aac.m4a", "groove.ogg"])
        lib.settings.loopFeaturesEnabled = true
        lib.settings.analyzeOnPlay = true
        let work = BackgroundWorkQueue()
        let analysis = AnalysisService(library: lib, work: work)
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let player = PlayerController(library: lib, analysis: analysis, engine: engine)
        player.cycleRepeat()   // repeat all
        player.play(lib.tracks, startAt: 0, shuffle: false)
        for i in 0..<120 {
            player.next()
            if i % 7 == 0 { spin(0.01) }
        }
        XCTAssertEqual(player.index, 0, "120 skips through 4 songs end where they began")
        XCTAssertEqual(player.current?.id, player.queue[player.index])
        XCTAssertLessThanOrEqual(analysis.pendingCount, 1, "only the last song may still be waiting for analysis")
        XCTAssertEqual(work.startedCount, 0, "no skipped song was analysed")
        analysis.cancelAll()
        player.stop()
    }

    func testLoopFeaturesOffMeansNoAnalysis() throws {
        let lib = try library(["groove.flac"])
        lib.settings.analyzeOnPlay = true
        lib.settings.loopFeaturesEnabled = false
        let work = BackgroundWorkQueue()
        let analysis = AnalysisService(library: lib, work: work)
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let player = PlayerController(library: lib, analysis: analysis, engine: engine)
        player.play(lib.tracks, startAt: 0, shuffle: false)
        analysis.analyzeAll(lib.tracks)
        analysis.analyzeAutomatically(lib.tracks[0], delay: 0)
        spin(0.3)
        XCTAssertEqual(work.startedCount, 0)
        XCTAssertEqual(work.pendingCount, 0)
        XCTAssertEqual(analysis.pendingCount, 0)
        player.stop()
    }

    func testTurningLoopFeaturesOffOrExcludingASongStopsItsAnalysis() throws {
        let lib = try library(["groove.flac"])
        lib.settings.loopFeaturesEnabled = true
        let analysis = AnalysisService(library: lib, work: BackgroundWorkQueue())
        let t = lib.tracks[0]
        analysis.analyzeAutomatically(t, delay: 60)
        XCTAssertEqual(analysis.pendingCount, 1)
        lib.settings.loopFeaturesEnabled = false
        XCTAssertEqual(analysis.pendingCount, 0, "switched off: stopped")
        lib.settings.loopFeaturesEnabled = true
        analysis.analyzeAutomatically(t, delay: 60)
        XCTAssertEqual(analysis.pendingCount, 1)
        lib.setUnloopable(t.id, true)
        XCTAssertEqual(analysis.pendingCount, 0, "Never Loop This Song: stopped")
        analysis.analyzeAutomatically(try XCTUnwrap(lib.track(t.id)), delay: 0)
        XCTAssertEqual(analysis.pendingCount, 0, "and not started again")
    }

    func testCriticalHeatHoldsAnalysisBackUntilTheDeviceCools() throws {
        let work = BackgroundWorkQueue()
        let governor = ResourceGovernor(work: work)
        governor.apply(.critical)
        let ran = expectation(description: "ran")
        // automatic analysis of the playing song is held back; only what the user asks for explicitly
        // (`.requested`) still runs, by design
        work.submit(key: "x", priority: .current) { _ in ran.fulfill(); return true }
        spin(0.2)
        XCTAssertEqual(work.startedCount, 0, "no automatic work starts while the device is critically hot")
        let asked = expectation(description: "asked")
        work.submit(key: "y", priority: .requested) { _ in asked.fulfill(); return true }
        wait(for: [asked], timeout: 5)
        XCTAssertEqual(work.startedCount, 1, "a request by the user still runs, and only it")
        governor.apply(.nominal)
        wait(for: [ran], timeout: 5)
    }

    func testNextSongIsOpenedInTheBackgroundAndTakesOver() throws {
        let lib = try library(["groove.flac", "groove.mp3"])
        lib.settings.loopFeaturesEnabled = false
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib, work: BackgroundWorkQueue()), engine: engine)
        player.play(lib.tracks, startAt: 0, shuffle: false)
        let second = player.queue[1]
        player.seek(toMs: 30_000)
        let deadline = Date().addingTimeInterval(10)
        while !engine.hasNext && Date() < deadline { spin(0.02) }
        XCTAssertTrue(engine.hasNext, "the following song is ready before this one ends")
        try play(engine) { player.current?.id == second }
        XCTAssertEqual(player.current?.id, second)
        XCTAssertEqual(player.index, 1)
        XCTAssertTrue(player.isPlaying)
        player.stop()
    }

    func testUnreadableFollowingSongsStopPlaybackInsteadOfRetryingForever() throws {
        let lib = try library(["groove.flac", "groove.mp3", "groove_aac.m4a"])
        lib.settings.loopFeaturesEnabled = false
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let good = try XCTUnwrap(lib.tracks.first { $0.format == "FLAC" })
        let rest = lib.tracks.filter { $0.id != good.id }
        let garbage = try Data(contentsOf: fixture("not_audio.mp3"))
        for t in rest { try garbage.write(to: lib.fileURL(t)) }
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib, work: BackgroundWorkQueue()), engine: engine)
        player.play([good] + rest, startAt: 0, shuffle: false)
        player.seek(toMs: 31_000)
        try play(engine) { !player.isPlaying }
        XCTAssertFalse(player.isPlaying, "stopped at the end")
        XCTAssertEqual(player.current?.id, good.id)
        XCTAssertEqual(player.index, 0)
        XCTAssertNotNil(player.errorMessage)
        player.stop()
    }

    func testOpeningTheAppDoesNotCountAPlay() throws {
        let lib = try library(["groove.flac"])
        let id = lib.tracks[0].id
        let engine = PlaybackEngine(manualRendering: true)
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib, work: BackgroundWorkQueue()), engine: engine)
        player.play(lib.tracks, startAt: 0, shuffle: false)
        XCTAssertNotNil(lib.track(id)?.lastPlayedAt, "a song that starts was played recently")
        XCTAssertEqual(lib.track(id)?.playCount, 0, "it counts as a play only once it was listened to")
        player.pause()
        let long = Date(timeIntervalSince1970: 1_700_000_000)
        lib.updateFromPlayback(id) { $0.lastPlayedAt = long }
        lib.saveNow()
        player.stop()
        engine.shutdown()

        let again = try LibraryModel(directory: dir)
        let engine2 = PlaybackEngine(manualRendering: true)
        defer { engine2.shutdown() }
        let restored = PlayerController(library: again, analysis: AnalysisService(library: again, work: BackgroundWorkQueue()), engine: engine2)
        XCTAssertEqual(restored.current?.id, id, "the last queue is back")
        XCTAssertFalse(restored.isPlaying)
        XCTAssertEqual(again.track(id)?.lastPlayedAt, long)
        XCTAssertEqual(again.track(id)?.playCount, 0)
        restored.resume()
        XCTAssertNotEqual(again.track(id)?.lastPlayedAt, long, "pressing Play counts as hearing it")
        restored.stop()
    }

    func testEngineIsRebuiltAfterMediaServicesReset() throws {
        let engine = PlaybackEngine()
        defer { engine.shutdown() }
        try engine.load(Decoders.factory(fixture("groove.flac")), startFrame: 100_000, region: nil, loopEnabled: false)
        let old = engine.engine
        XCTAssertTrue(engine.rebuildAfterMediaServicesReset())
        XCTAssertFalse(engine.engine === old, "the unusable engine is replaced")
        XCTAssertEqual(engine.currentFrame, 100_000, "the position is kept")
        XCTAssertFalse(engine.isPlaying)
    }

    func testPositionIsNotPublishedByThePlayerItself() throws {
        let lib = try library(["groove.flac"])
        lib.settings.loopFeaturesEnabled = false
        let engine = PlaybackEngine(manualRendering: true)
        defer { engine.shutdown() }
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib, work: BackgroundWorkQueue()), engine: engine)
        player.play(lib.tracks, startAt: 0, shuffle: false)
        spin(0.2)
        var redraws = 0
        let sink = player.objectWillChange.sink { redraws += 1 }
        let start = player.clock.positionMs
        try play(engine, seconds: 0.8) { false }
        XCTAssertGreaterThan(player.clock.positionMs, start, "the progress bar moves")
        XCTAssertEqual(redraws, 0, "while nothing else on screen is redrawn")
        sink.cancel()
        player.stop()
    }
}
