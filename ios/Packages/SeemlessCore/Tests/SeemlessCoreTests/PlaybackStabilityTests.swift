import XCTest
@testable import SeemlessCore

/// Background work: one job at a time, cancelled when obsolete, held back when the device is hot.
final class BackgroundWorkQueueTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = [], active = 0
        private(set) var maxActive = 0
        func begin(_ s: String) { lock.lock(); names.append(s); active += 1; maxActive = max(maxActive, active); lock.unlock() }
        func end() { lock.lock(); active -= 1; lock.unlock() }
        func add(_ s: String) { lock.lock(); names.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return names }
    }

    private func wait(_ what: String, timeout: TimeInterval = 5, until done: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !done() && Date() < end { usleep(2_000) }
        XCTAssertTrue(done(), what)
    }

    /// Works until it is cancelled or `release` is cancelled (used as "finish now").
    private func job(_ log: Log, _ name: String, release: CancellationFlag? = nil) -> BackgroundWorkQueue.Work {
        { flag in
            log.begin(name); defer { log.end() }
            guard let release else { return true }
            while !release.isCancelled { if flag.isCancelled { return false }; usleep(500) }
            return true
        }
    }

    func testRapidSkippingStartsNothingForSkippedSongs() {
        let q = BackgroundWorkQueue(), log = Log()
        for i in 0..<200 {
            q.cancel { _, p in p == .current }
            q.submit(key: "song \(i)", priority: .current, delay: 0.15, cancelled: { log.add("cancelled") }, work: job(log, "run \(i)"))
        }
        wait("the last song is analysed") { log.all.contains("run 199") }
        XCTAssertEqual(log.all.filter { $0.hasPrefix("run") }, ["run 199"], "only the song that stayed was decoded")
        XCTAssertEqual(log.all.filter { $0 == "cancelled" }.count, 199)
        XCTAssertEqual(q.startedCount, 1)
    }

    func testOneJobAtATimeHighestPriorityFirst() {
        let q = BackgroundWorkQueue(), log = Log(), gate = CancellationFlag()
        q.submit(key: "first", priority: .scan, work: job(log, "first", release: gate))
        wait("the first job runs") { log.all == ["first"] }
        q.submit(key: "scan", priority: .scan, work: job(log, "scan"))
        q.submit(key: "next", priority: .next, work: job(log, "next"))
        q.submit(key: "asked", priority: .requested, work: job(log, "asked"))
        q.submit(key: "current", priority: .current, work: job(log, "current"))
        XCTAssertFalse(q.submit(key: "scan", priority: .scan, work: job(log, "twice")), "the same work is not queued twice")
        gate.cancel()
        wait("all jobs ran") { q.pendingCount == 0 }
        XCTAssertEqual(log.all, ["first", "asked", "current", "next", "scan"])
        XCTAssertEqual(log.maxActive, 1)
    }

    func testCancellingARunningJobStopsItAndLetsTheSameSongStartAgain() {
        let q = BackgroundWorkQueue(), log = Log(), never = CancellationFlag()
        q.submit(key: "a", priority: .current, cancelled: { log.add("cancelled") }, work: job(log, "a1", release: never))
        wait("running") { q.runningKey == "a" }
        q.cancel { k, _ in k == "a" }
        XCTAssertTrue(q.submit(key: "a", priority: .current, work: job(log, "a2")), "back to the same song")
        wait("the second run finished") { log.all.contains("a2") }
        XCTAssertEqual(log.all, ["a1", "cancelled", "a2"])
    }

    func testHeatDefersAndStopsAutomaticWorkOnly() {
        let q = BackgroundWorkQueue(), log = Log(), gate = CancellationFlag()
        q.submit(key: "a", priority: .current, cancelled: { log.add("cancelled") }, work: job(log, "a", release: gate))
        wait("running") { q.runningKey == "a" }
        q.setMode(ResourcePolicy(thermal: .serious).backgroundWork)
        usleep(20_000)
        XCTAssertEqual(q.runningKey, "a", "serious: a running job may finish")
        q.setMode(ResourcePolicy(thermal: .critical).backgroundWork)
        wait("critical: the running job stops") { q.runningKey == nil }
        q.submit(key: "asked", priority: .requested, work: job(log, "asked"))
        wait("what the user asks for still runs") { log.all.contains("asked") }
        usleep(20_000)
        XCTAssertEqual(log.all, ["a", "asked"], "automatic work waits, and is not reported as cancelled")
        gate.cancel()
        q.setMode(ResourcePolicy(thermal: .fair).backgroundWork)
        wait("the stopped job starts again after cooling down") { log.all == ["a", "asked", "a"] && q.pendingCount == 0 }
    }

    func testPromotedJobRunsWithoutWaiting() {
        let q = BackgroundWorkQueue(), log = Log()
        q.submit(key: "a", priority: .current, delay: 60, work: job(log, "a"))
        q.promote(key: "a", to: .requested)
        wait("it runs at once") { log.all == ["a"] }
    }

    func testManyThreadsSubmittingAndCancelling() {
        let q = BackgroundWorkQueue(), log = Log()
        DispatchQueue.concurrentPerform(iterations: 8) { t in
            for i in 0..<200 {
                q.submit(key: "\(t)-\(i)", priority: i % 2 == 0 ? .scan : .current, work: self.job(log, "x"))
                if i % 3 == 0 { q.cancel { k, _ in k == "\(t)-\(i)" } }
            }
        }
        wait("the queue drains", timeout: 20) { q.pendingCount == 0 }
        XCTAssertEqual(log.maxActive, 1)
    }

    /// A loudness measurement really stops when its song is skipped.
    func testLoudnessMeasurementStopsWhenCancelled() {
        let flag = CancellationFlag(); flag.cancel()
        let src = ArrayPcmSource(data: [Float](repeating: 0.1, count: 200_000), channels: 2, sampleRate: 44_100)
        XCTAssertThrowsError(try LoudnessMeter.measure(src, cancel: flag)) { XCTAssertTrue($0 is AnalysisCancelledError) }
        XCTAssertLessThanOrEqual(src.position, 8_192)
    }
}

final class ResourcePolicyTests: XCTestCase {
    func testMotionFollowsHeat() {
        func p(_ t: ThermalLevel) -> MotionPolicy { MotionPolicy(reduceMotion: false, lowPower: false, visible: true, thermal: t) }
        XCTAssertEqual(p(.fair).frameRate(), 30)
        XCTAssertEqual(p(.serious).frameRate(), 15)
        XCTAssertEqual(p(.critical).frameRate(), 0)
        XCTAssertEqual(p(.critical).artwork(.cinematic), .subtle)
        XCTAssertFalse(p(.critical).background(.nebula).animated)
        XCTAssertTrue(ResourcePolicy(thermal: .fair).allowsDeferrable)
        XCTAssertFalse(ResourcePolicy(thermal: .nominal, batterySaver: true).allowsDeferrable)
        XCTAssertEqual(ResourcePolicy(thermal: .nominal, batterySaver: true).backgroundWork, .deferred, "Battery Saver: only what the user asks for")
        XCTAssertEqual(ResourcePolicy(thermal: .critical, batterySaver: true).backgroundWork, .stopped)
        XCTAssertFalse(ResourcePolicy(thermal: .serious).allowsDeferrable)
    }

    func testAnimatedArtworkStaysWithinItsBudget() {
        for frames in [2, 12, 60, 120, 500, 5_000] {
            for px in [64, 300, 600, 1200] {
                let p = AnimationBudget.plan(frames: frames, maxPixel: px)
                XCTAssertLessThanOrEqual(p.frames * p.pixel * p.pixel * 4, AnimationBudget.bytes, "\(frames) frames at \(px)")
                XCTAssertGreaterThan(p.frames, 0); XCTAssertLessThanOrEqual(p.pixel, px)
            }
        }
        XCTAssertTrue(AnimationBudget.plan(frames: 10, maxPixel: 600) == (10, 600), "short animations keep their full size")
    }
}

/// Saving: only new listens are written after each song; nothing is lost or counted twice.
final class HistorySavingTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func rec(_ i: Int) -> ListenRecord {
        ListenRecord(id: "r\(i)", trackKey: "k\(i)", title: "T\(i)", artist: "A", album: nil, albumArtist: nil, genre: nil, startedAt: Int64(i) * 1000,
                     utcOffsetSeconds: 0, listenedMs: 60_000, durationMs: 60_000, completed: true, skipped: false, localTrackId: nil, loopPass: 0)
    }
    private func modified(_ name: String) -> Data? { try? Data(contentsOf: dir.appendingPathComponent(name)) }

    func testNewListensGoIntoTheSmallFileAndSurviveARestart() throws {
        let h = try HistoryStore(directory: dir)
        for i in 0..<10 { h.add(rec(i)) }
        try h.save()
        let full = modified("history.json")
        h.add(rec(10)); try h.saveJob(full: false)()
        h.add(rec(11)); try h.saveJob(full: false)()
        XCTAssertEqual(modified("history.json"), full, "the large file was not rewritten")
        let again = try HistoryStore(directory: dir)
        XCTAssertEqual(again.records.map(\.id), (0..<12).map { "r\($0)" })
        try again.save()
        XCTAssertNil(modified("history-recent.json"))
        XCTAssertEqual(try HistoryStore(directory: dir).records.count, 12)
    }

    func testListensInBothFilesAreCountedOnce() throws {
        let h = try HistoryStore(directory: dir)
        h.add(rec(1)); try h.saveJob(full: false)()
        let small = try XCTUnwrap(modified("history-recent.json"))
        try h.save()
        try small.write(to: dir.appendingPathComponent("history-recent.json"))   // the app was killed between the two steps
        XCTAssertEqual(try HistoryStore(directory: dir).records.count, 1)
    }

    func testClearingRemovesTheSmallFileToo() throws {
        let h = try HistoryStore(directory: dir)
        h.add(rec(1)); try h.saveJob(full: false)()
        h.clear(); try h.saveJob(full: false)()
        XCTAssertNil(modified("history-recent.json"))
        XCTAssertTrue(try HistoryStore(directory: dir).records.isEmpty)
    }

    func testAFailedSaveIsRepeatedInFull() throws {
        let h = try HistoryStore(directory: dir)
        h.add(rec(1))
        let blocker = dir.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: blocker.appendingPathComponent("x"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try h.save())
        try FileManager.default.removeItem(at: blocker)
        h.add(rec(2)); try h.saveJob(full: false)()
        XCTAssertEqual(try HistoryStore(directory: dir).records.map(\.id), ["r1", "r2"])
    }

    func testStartingASongIsNotAPlayYet() throws {
        let s = try LibraryStore(directory: dir)
        let t = Track(fileName: "a.wav", title: "A", artist: nil, durationMs: 1000, format: "WAV", sampleRate: 44_100, channels: 2, fileSize: 1)
        s.add(t); s.markStarted(t.id)
        XCTAssertEqual(s.track(t.id)?.playCount, 0)
        XCTAssertEqual(s.recentlyPlayed().map(\.id), [t.id])
    }

    func testSaveJobWritesTheLibraryAsItWasWhenMade() throws {
        let s = try LibraryStore(directory: dir)
        s.createPlaylist("One")
        let job = s.saveJob()
        s.createPlaylist("Two")
        try job()
        XCTAssertEqual(try LibraryStore(directory: dir).playlists.map(\.name), ["One"])
    }
}

final class PlaybackPositionTests: XCTestCase {
    func testPositionAfterASeekIsTheNewOneWhileOldAudioIsSkipped() {
        let m = PositionMap()
        m.reset(outputFrame: 10_000, sourceFrame: 500_000)
        XCTAssertEqual(m.sourceFrame(atOutput: 2_000), 500_000)
        XCTAssertEqual(m.sourceFrame(atOutput: 10_100), 500_100)
    }

    func testGainOfTheNextSongCanChangeBeforeItStarts() throws {
        func src(_ v: Float, _ n: Int) -> PcmSourceFactory { { ArrayPcmSource(data: [Float](repeating: v, count: n), channels: 1, sampleRate: 1000) } }
        let c = PlaybackChain(sampleRate: 1000, channels: 1)
        c.setCurrent(token: 1, renderer: try LoopRenderer(factory: src(0.5, 100)), gain: 1, at: 0)
        c.setNext(token: 2, renderer: try LoopRenderer(factory: src(0.5, 100)), gain: 1, plan: nil, beatSec: 0.5)
        c.setGain(token: 2, 0.5)
        var out = [Float](repeating: 0, count: 150)
        _ = try out.withUnsafeMutableBufferPointer { try c.render(into: $0.baseAddress!, frames: 150) }
        XCTAssertEqual(out[50], 0.5, accuracy: 1e-6); XCTAssertEqual(out[140], 0.25, accuracy: 1e-6)
    }
}
