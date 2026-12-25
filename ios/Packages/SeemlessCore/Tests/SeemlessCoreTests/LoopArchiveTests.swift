import XCTest
@testable import SeemlessCore

/// Loop export/import compatibility with Android (a real Kotlin-written DEFLATE ZIP), fingerprints,
/// hashing primitives and the import planner.
final class LoopArchiveTests: XCTestCase {
    private func fixture(_ n: String) -> URL { LoopDetectionParityTests.fixture(n) }

    func testHashPrimitives() {
        XCTAssertEqual(SHA256.hash([UInt8]()).map { String(format: "%02x", $0) }.joined(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hash(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        var h = SHA256.Hasher(); for _ in 0..<1000 { h.update(Array("a".utf8)) }
        XCTAssertEqual(h.finalize().map { String(format: "%02x", $0) }.joined(), SHA256.hash(Array(String(repeating: "a", count: 1000).utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(CRC32.checksum(Array("123456789".utf8)), 0xCBF4_3926)
    }

    func testQuickHashMatchesKotlin() throws {
        let gold = try JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.module.url(forResource: "archive_goldens", withExtension: "json", subdirectory: "Fixtures")!)) as! [String: String]
        XCTAssertEqual(try FileIdentity.quickHash(fixture("groove.flac")), gold["grooveFlac"])
        XCTAssertEqual(try FileIdentity.quickHash(fixture("tagged.mp3")), gold["taggedMp3"])
    }

    func testReadsAndroidExport() throws {
        let a = try LoopArchive.readZip(Data(contentsOf: fixture("android_export.zip")))
        XCTAssertEqual(a.platform, "Android"); XCTAssertEqual(a.appVersion, "1.2.1"); XCTAssertEqual(a.entries.count, 2)
        let e = a.entries[0]
        XCTAssertEqual(e.metadata.title, "Groove Fixture"); XCTAssertEqual(e.identity.totalFrames, 705_600)
        XCTAssertEqual(e.loop?.selection, .manual); XCTAssertEqual(e.loop?.startFrame, 143_326); XCTAssertEqual(e.loop?.endFrame, 496_128)
        XCTAssertEqual(e.loop?.signatureA ?? [], [-12.2, -11.5], accuracy: 1e-5)
        XCTAssertEqual(e.normalization?.integratedLufs, -16.45)
        XCTAssertTrue(a.entries[1].unloopable); XCTAssertNil(a.entries[1].loop); XCTAssertEqual(a.entries[1].metadata.artist, "Ärtist")
        XCTAssertEqual(a.exportedAt, ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z"))
    }

    func testRoundTripThroughOwnZip() throws {
        let a = try LoopArchive.readZip(Data(contentsOf: fixture("android_export.zip")))
        var mine = a; mine.platform = "iOS"
        let zip = LoopArchive.writeZip(mine)
        let entries = try ZipArchive.read(zip)
        XCTAssertNotNil(entries["README.txt"])
        let back = try LoopArchive.readZip(zip)
        XCTAssertEqual(back.entries, mine.entries); XCTAssertEqual(back.platform, "iOS")
        XCTAssertThrowsError(try LoopArchive.readZip(Data("not a zip".utf8)))
        var future = try JSONSerialization.jsonObject(with: LoopArchive.toJson(mine)) as! [String: Any]
        future["schemaVersion"] = 99
        XCTAssertThrowsError(try LoopArchive.fromJson(JSONSerialization.data(withJSONObject: future)))
    }

    func testImportPlanner() throws {
        let a = try LoopArchive.readZip(Data(contentsOf: fixture("android_export.zip")))
        let exact = LocalTrackInfo(id: UUID(), contentHash: "0123456789abcdef0123456789abcdef", fileSize: 1_006_463, sampleRate: 44_100, totalFrames: 1_411_200,
                                   durationMs: 32_000, title: "x", artist: nil, album: nil, unloopable: false, selection: nil, loop: nil)
        let byMeta = LocalTrackInfo(id: UUID(), contentHash: nil, fileSize: 1, sampleRate: 44_100, totalFrames: nil, durationMs: 200_030,
                                    title: "Unloopable Song", artist: "Artist", album: nil, unloopable: false, selection: nil, loop: nil)
        let p = ImportPlanner.plan(a, library: [exact, byMeta])
        XCTAssertEqual(p.items[0].action, .apply); XCTAssertEqual(p.items[0].match, .exact)
        XCTAssertEqual(p.items[0].loop?.startFrame, 286_652, "rescaled to the local 44.1 kHz decode")
        XCTAssertEqual(p.items[1].action, .apply); XCTAssertEqual(p.items[1].match, .metadata, "accents and case are folded")
        var manual = exact; manual.selection = .manual; manual.loop = LoopArchive.Loop(selection: .manual, sampleRate: 44_100, startFrame: 0, endFrame: 100_000, crossfadeMs: 60, correlation: 1, score: nil, algorithmVersion: 4)
        XCTAssertEqual(ImportPlanner.plan(a, library: [manual]).items[0].action, .conflictManual)
        XCTAssertEqual(ImportPlanner.plan(a, library: [manual], replaceManual: true).items[0].action, .apply)
        var short = exact; short.totalFrames = 300_000
        XCTAssertEqual(ImportPlanner.plan(a, library: [short]).items[0].action, .invalid)
        XCTAssertEqual(ImportPlanner.plan(a, library: []).count(.unmatched), 2)
    }
}

private func XCTAssertEqual(_ a: [Float], _ b: [Float], accuracy: Float, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
