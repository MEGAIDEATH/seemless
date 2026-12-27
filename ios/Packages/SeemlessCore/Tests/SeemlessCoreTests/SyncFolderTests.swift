import XCTest
@testable import SeemlessCore

final class SyncFolderTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func doc(_ d: String) -> SyncDocument { SyncDocument(device: d, deviceName: "iPhone \(d)", appVersion: "1") }

    func testChosenFolder() throws {
        XCTAssertEqual(SyncFolder.root(for: dir).lastPathComponent, "Seemless Sync")
        XCTAssertEqual(SyncFolder.root(for: dir.appendingPathComponent("Seemless Sync")).path, dir.appendingPathComponent("Seemless Sync").path)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("devices"), withIntermediateDirectories: true)
        XCTAssertEqual(SyncFolder.root(for: dir).path, dir.path)
    }

    func testDevicesReadEachOtherAndWriteOnlyChanges() throws {
        var writes = 0
        let f = SyncFolder(root: dir, write: { writes += 1; try $0.write(to: $1) })
        var a = doc("A"); a.trackKeys = ["x": "y"]
        var w = try f.publish(["songs": a, "listens-2026-01": doc("A")], device: "A", written: [:])
        XCTAssertEqual(writes, 2)
        w = try f.publish(["songs": a, "listens-2026-01": doc("A")], device: "A", written: w)
        XCTAssertEqual(writes, 2, "unchanged documents are not written again")
        XCTAssertTrue(f.others(than: "A").documents.isEmpty)
        let seen = f.others(than: "B")
        XCTAssertEqual(seen.documents.count, 2); XCTAssertEqual(seen.names, ["iPhone A"])
        // a month that is gone is emptied, not left behind
        a.listens = []; _ = try f.publish(["songs": a], device: "A", written: w)
        XCTAssertEqual(f.others(than: "B").documents.count, 2)
        // the folder was emptied: everything is written again
        try FileManager.default.removeItem(at: dir.appendingPathComponent("devices"))
        _ = try f.publish(["songs": a], device: "A", written: w)
        XCTAssertEqual(f.others(than: "B").documents.count, 1)
    }

    func testUnreadableDeviceIsLeftOutAndReported() throws {
        let f = SyncFolder(root: dir)
        _ = try f.publish(["songs": doc("A"), "profile": doc("A")], device: "A", written: [:])
        _ = try f.publish(["songs": doc("B")], device: "B", written: [:])
        try Data("{".utf8).write(to: dir.appendingPathComponent("devices/A/profile.json"))
        let o = f.others(than: "C")
        XCTAssertEqual(o.names, ["iPhone B"]); XCTAssertEqual(o.problems.count, 1)
    }

    func testPicturesAndFilesNotDownloadedYet() throws {
        let f = SyncFolder(root: dir), d = Data([1, 2, 3]), k = SyncFolder.pictureDigest(d)
        XCTAssertFalse(f.hasPicture(k, in: f.pictureNames()))
        try f.addPicture(k, d)
        XCTAssertEqual(try f.picture(k), d)
        try FileManager.default.moveItem(at: dir.appendingPathComponent("pictures/\(k).img"), to: dir.appendingPathComponent("pictures/.\(k).img.icloud"))
        XCTAssertTrue(f.hasPicture(k, in: f.pictureNames()))
    }

    func testMemorySurvivesRestart() throws {
        var m = SyncMemory(); m.enabled = true; m.ledger.pending["photo"] = "x"; m.bookmark = Data([1]); m.lastSuccess = Date(timeIntervalSince1970: 100)
        let u = dir.appendingPathComponent("sync.json"); try m.save(u)
        XCTAssertEqual(SyncMemory.load(u), m)
        XCTAssertFalse(SyncMemory.load(dir.appendingPathComponent("none.json")).enabled)
    }
}
