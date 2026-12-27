import XCTest
@testable import SeemlessCore

final class DiagnosticLogTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func log(_ limit: Int = 400) -> DiagnosticLog { DiagnosticLog(directory: dir, appVersion: "1", system: "test", limit: limit) }
    private var file: URL { dir.appendingPathComponent("events.jsonl") }

    func testEventsAndStateSurviveAnAbruptEnd() {
        let id = UUID(), at = Date(timeIntervalSince1970: 1_700_000_000)
        var a: DiagnosticLog? = log()
        a!.record(.player, "song started", track: id, at: at)
        var s = DiagnosticState(at: at); s.playing = true; s.foreground = false; s.trackId = id; s.memoryMB = 120
        a!.update(s)
        _ = a!.recent   // everything handed over so far has been written
        a = nil         // no orderly end
        let b = log()
        XCTAssertEqual(b.recent.map(\.name), ["song started"])
        XCTAssertEqual(b.recent.first?.trackId, id)
        XCTAssertEqual(b.previous?.state, s)
        XCTAssertEqual(b.previous?.ending, .unexpected, "music was playing")
        XCTAssertNil(b.current.state)
    }

    func testEndings() {
        var s = DiagnosticSession(startedAt: Date(), appVersion: "1", system: "t")
        XCTAssertEqual(s.ending, .unexpected, "gone before the first state")
        s.state = DiagnosticState(at: Date()); s.state?.foreground = false
        XCTAssertEqual(s.ending, .inBackground)
        s.state?.foreground = true
        XCTAssertEqual(s.ending, .unexpected)
        s.endedNormally = true
        XCTAssertEqual(s.ending, .normal)
    }

    func testLogStaysBoundedOnDiskAndInMemory() throws {
        let l = log(50)
        for i in 0..<1_000 { l.record(.player, "e\(i)") }
        XCTAssertEqual(l.recent.count, 50)
        XCTAssertEqual(l.recent.last?.name, "e999")
        let lines = try Data(contentsOf: file).split(separator: 0x0A).count
        XCTAssertLessThanOrEqual(lines, 101)
        XCTAssertEqual(log(50).recent.map(\.name), l.recent.map(\.name))
    }

    func testDamagedLineIsSkipped() throws {
        let l = log(); l.record(.app, "one"); _ = l.recent
        let h = try FileHandle(forWritingTo: file); try h.seekToEnd(); try h.write(contentsOf: Data("{\"at\":17".utf8)); try h.close()
        XCTAssertEqual(log().recent.map(\.name), ["one"])
    }

    func testRepeatedFailureIsKeptOnceAndPrivateTextIsRemoved() {
        struct Secret: LocalizedError { var errorDescription: String? { "My Song could not be read" } }
        let l = log(), t = Date()
        for _ in 0..<5 { l.record(.network, "request failed", detail: "GET https://example.org/?q=My+Song me@example.org\n/var/mobile/a.flac 503", at: t) }
        l.record(.audio, "decode failed", error: Secret())
        XCTAssertEqual(l.recent.count, 2)
        XCTAssertEqual(l.recent[0].detail, "GET … … … 503")
        XCTAssertFalse(l.recent[1].detail?.contains("My Song") ?? true, "error messages can name songs and are left out")
        let text = DiagnosticReport.text(current: l.current, previous: nil, events: l.recent, systemReports: [], library: ["Songs: 3"], now: t)
        XCTAssertTrue(text.contains("request failed") && text.contains("Songs: 3") && text.contains("none delivered"))
    }

    func testClearAndConcurrentUse() {
        let l = log(100)
        DispatchQueue.concurrentPerform(iterations: 200) { i in l.record(.background, "n\(i)") }
        XCTAssertEqual(l.recent.count, 100)
        l.clear()
        XCTAssertTrue(l.recent.isEmpty)
        l.record(.app, "after"); _ = l.recent
        XCTAssertEqual(log().recent.map(\.name), ["after"], "logging goes on after clearing")
    }
}
