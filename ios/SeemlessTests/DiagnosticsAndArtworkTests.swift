import XCTest
import UIKit
@testable import Seemless
import SeemlessCore

private func fixture(_ name: String) -> URL {
    let b = Bundle(for: CurrentArtworkTests.self)
    return b.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
        ?? b.url(forResource: name, withExtension: nil, subdirectory: "CodecFixtures")!
}

/// The artwork shown by the mini-player, Now Playing and the lock screen, through the real player.
final class CurrentArtworkTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("artwork-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    private func wait(_ seconds: TimeInterval = 10, for done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { spin(0.02) }
    }

    /// Songs whose pictures have different sizes, so a picture tells which song it belongs to.
    private func setUpPlayer() throws -> (LibraryModel, PlayerController, PlaybackEngine, [UUID: Int]) {
        let lib = try LibraryModel(directory: dir)
        let exp = expectation(description: "import")
        lib.importFiles(["groove.flac", "groove.mp3", "groove_aac.m4a", "groove.ogg"].map(fixture)) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 60)
        lib.settings.loopFeaturesEnabled = false
        lib.settings.autoMix.enabled = false
        var sizes: [UUID: Int] = [:]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for (i, t) in lib.tracks.enumerated() {
            let side = 20 + i * 10
            let png = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { c in
                UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: side, height: side))
            }
            try png.write(to: lib.artworkStore.url(t.id))
            lib.updateFromPlayback(t.id) { $0.hasArtwork = true }
            sizes[t.id] = side
        }
        let engine = PlaybackEngine(manualRendering: true)
        let player = PlayerController(library: lib, analysis: AnalysisService(library: lib, work: BackgroundWorkQueue()), engine: engine)
        return (lib, player, engine, sizes)
    }

    private func assertRight(_ p: PlayerController, _ sizes: [UUID: Int], _ message: String, line: UInt = #line) {
        guard let shown = p.artwork.shownTrackId else { return }   // nothing yet: a placeholder, not a wrong picture
        XCTAssertEqual(shown, p.current?.id, message, line: line)
        XCTAssertEqual(p.artwork.image.map { Int($0.size.width) }, sizes[shown], message, line: line)
    }

    func testRapidSkippingNeverShowsAnotherSongsArtwork() throws {
        let (lib, player, engine, sizes) = try setUpPlayer()
        defer { engine.shutdown() }
        player.cycleRepeat()
        player.play(lib.tracks, startAt: 0, shuffle: false)
        for i in 0..<60 {
            player.next()
            assertRight(player, sizes, "right after skip \(i)")
            if i % 5 == 0 { spin(0.01); assertRight(player, sizes, "a moment after skip \(i)") }
        }
        wait { player.artwork.shownTrackId == player.current?.id }
        XCTAssertNotNil(player.artwork.image)
        assertRight(player, sizes, "at the end")
        player.stop()
        XCTAssertNil(player.artwork.image)
    }

    func testAutomaticTransitionBringsTheNextArtwork() throws {
        let (lib, player, engine, sizes) = try setUpPlayer()
        defer { engine.shutdown() }
        player.play(lib.tracks, startAt: 0, shuffle: false)
        let second = player.queue[1]
        player.seek(toMs: 31_000)
        wait { engine.hasNext }
        let end = Date().addingTimeInterval(20)
        while player.current?.id != second && Date() < end {
            for _ in 0..<4 { _ = try engine.renderOffline(frames: 2048) }
            spin(0.02)
            assertRight(player, sizes, "during the transition")
        }
        XCTAssertEqual(player.current?.id, second)
        wait { player.artwork.shownTrackId == second }
        assertRight(player, sizes, "after the transition")
        XCTAssertNotNil(player.artwork.image)
        player.stop()
    }

    func testArtworkIsReadAgainWhenTheAppComesBack() throws {
        let (lib, player, engine, sizes) = try setUpPlayer()
        defer { engine.shutdown() }
        let t = lib.tracks[0], file = lib.artworkStore.url(t.id)
        let data = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        player.play([t], startAt: 0, shuffle: false)
        spin(0.3)
        XCTAssertNil(player.artwork.image)
        try data.write(to: file)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        wait { player.artwork.image != nil }
        XCTAssertNotNil(player.artwork.image)
        assertRight(player, sizes, "after coming back")
        player.stop()
    }
}

final class DiagnosticsAppTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("diagnostics-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testReportsFromIOSAreKeptBoundedAndExported() throws {
        let d = Diagnostics(directory: dir)
        d.log.record(.player, "playing")
        for i in 0..<13 { d.store(Data("{\"n\":\(i)}".utf8), kind: "diagnostic", summary: "Crash \(i)") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(d.systemReports.count, 10, "only the newest are kept")
        let files = try d.exportFiles(library: ["Songs: 4"])
        XCTAssertEqual(files.count, 11)
        let text = try String(contentsOf: files[0], encoding: .utf8)
        XCTAssertTrue(text.contains("playing") && text.contains("Songs: 4") && text.contains("Crash 12"))
        let again = Diagnostics(directory: dir)
        XCTAssertEqual(again.systemReports.count, 10, "still there after a relaunch")
        XCTAssertNotNil(again.log.previous)
        again.clear()
        XCTAssertTrue(again.systemReports.isEmpty)
        XCTAssertTrue(again.log.recent.isEmpty)
    }

    func testMemoryIsMeasured() { XCTAssertGreaterThan(Diagnostics.memoryMB, 0) }
}
