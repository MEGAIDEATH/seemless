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

    func testSongListIsReadableAndUnusedPicturesGo() throws {
        let f = SyncFolder(root: dir)
        var t = Track(fileName: "a.mp3", title: "Song/A", artist: "Band", album: "LP", durationMs: 201_000, format: "MP3", sampleRate: 48_000, channels: 2, fileSize: 77)
        t.favorite = true; t.userLyrics = "secret words"; t.hasArtwork = true
        let data = try SyncSongList(device: "My: Phone", tracks: [t]).encoded(), text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"title\" : \"Song/A\"")); XCTAssertTrue(text.contains("\"count\" : 1"))
        for no in ["secret", "rtwork", "a.mp3"] { XCTAssertFalse(text.contains(no), no) }
        XCTAssertEqual(try JSONDecoder().decode(SyncSongList.self, from: data).songs.first?.seconds, 201)
        let d = try f.writeSongList(data, deviceName: "My: Phone", last: nil), u = dir.appendingPathComponent("Songs on My- Phone.json")
        XCTAssertEqual(try Data(contentsOf: u), data)
        try Data("x".utf8).write(to: u); _ = try f.writeSongList(data, deviceName: "My: Phone", last: d)
        XCTAssertEqual(try Data(contentsOf: u), Data("x".utf8), "written only when it changed")
        XCTAssertTrue(f.others(than: "me").names.isEmpty, "the list is not taken for a device")

        try f.addPicture("keep", Data([1])); try f.addPicture("song", Data([2])); try f.addPicture("old", Data([3]))
        var doc = SyncDocument(device: "A", deviceName: "A", appVersion: "1")
        doc.entries["playlist/x"] = .init(v: .init(1, "A"), knows: [:], deleted: nil, value: "{\"picture\":\"keep\",\"name\":\"n\"}")
        doc.entries["song/h1/artwork"] = .init(v: .init(1, "A"), knows: [:], deleted: nil, value: "{\"picture\":\"song\",\"chosen\":false}")
        XCTAssertEqual(SyncFolder.pictures(in: [doc]), ["keep", "song"])
        XCTAssertEqual(f.removePictures(except: ["keep", "song"]), 1); XCTAssertEqual(f.pictureNames(), ["keep.img", "song.img"])
    }

    func testMissingPicturesAreLookedUpOncePerAlbum() {
        func t(_ n: String, _ album: String?, art: Bool = false, edited: Bool = false) -> Track {
            var t = Track(fileName: n, title: n, artist: "Band", album: album, durationMs: 1000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1); t.hasArtwork = art; t.artworkEdited = edited; return t
        }
        let l = [t("1", "LP"), t("2", "LP"), t("3", "Other", art: true), t("4", "Other"), t("5", nil), t("6", nil), t("7", "Gone", edited: true)], m = MissingArtwork.list(l)
        XCTAssertEqual(m.map(\.trackIds), [[l[0].id, l[1].id], [l[3].id], [l[4].id], [l[5].id]])
        XCTAssertEqual(m[1].sibling, l[2].id); XCTAssertNil(m[0].sibling); XCTAssertEqual(m[0].album, "LP")
    }

    func testMemorySurvivesRestart() throws {
        var m = SyncMemory(); m.enabled = true; m.ledger.pending["photo"] = "x"; m.bookmark = Data([1]); m.lastSuccess = Date(timeIntervalSince1970: 100)
        let u = dir.appendingPathComponent("sync.json"); try m.save(u)
        XCTAssertEqual(SyncMemory.load(u), m)
        XCTAssertFalse(SyncMemory.load(dir.appendingPathComponent("none.json")).enabled)
    }
}
