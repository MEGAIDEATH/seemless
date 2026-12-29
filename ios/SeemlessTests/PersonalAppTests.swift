import XCTest
import UIKit
@testable import Seemless
@testable import SeemlessCore

/// Sync, sharing, profile export and the share pictures, with real files between two libraries that stand
/// for two iPhones (on one Simulator: iCloud Drive itself is not part of these tests).
final class PersonalAppTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("personal-\(UUID())"); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir); ProfileStore.shared.removePhoto() }

    /// A library with songs that are real, playable files.
    private func library(_ name: String, _ titles: [String]) throws -> LibraryModel {
        let lib = try LibraryModel(directory: dir.appendingPathComponent(name))
        try FileManager.default.createDirectory(at: lib.store.musicDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lib.store.artworkDirectory, withIntermediateDirectories: true)
        for (i, t) in titles.enumerated() {
            let wav = UITestSeed.tone(seconds: 1, frequency: 200 + Double(t.unicodeScalars.reduce(0) { $0 + Int($1.value) }))
            let file = "\(UUID().uuidString).wav"
            try wav.write(to: lib.store.musicDirectory.appendingPathComponent(file))
            let track = Track(fileName: file, title: t, artist: "Band", album: "Album", albumArtist: "Band", genre: "Test", trackNumber: i + 1, discNumber: 1, year: 2020,
                              durationMs: 1000, format: "WAV", sampleRate: 44_100, channels: 1, bitDepth: 16, fileSize: Int64(wav.count), hasArtwork: true, addedAt: Date(timeIntervalSince1970: 1000 + Double(i)))
            try XCTUnwrap(UITestSeed.testImage(hue: CGFloat(i) / 10, label: "T")).write(to: lib.store.artworkURL(for: track.id))
            lib.store.add(track)
        }
        lib.refresh(); lib.saveNow()
        return lib
    }
    private func listen(_ lib: LibraryModel, _ t: Track, at ms: Int64) {
        lib.history.add(ListenRecord(trackKey: TextKey.track(t.artist, t.title), title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre,
                                     startedAt: ms, utcOffsetSeconds: 0, listenedMs: 60_000, durationMs: 60_000, completed: true, skipped: false, localTrackId: t.id))
        lib.historyChanged()
    }
    private func sync(_ s: SyncService, file: StaticString = #filePath, line: UInt = #line) {
        let e = expectation(description: "sync")
        s.sync { e.fulfill() }
        wait(for: [e], timeout: 60)
        XCTAssertEqual(s.status, .idle, file: file, line: line)
    }

    // MARK: sync

    func testTwoLibrariesBecomeTheSameThroughAFolder() throws {
        let a = try library("a", ["One", "Two", "Three"]), b = try library("b", ["Two", "One"])
        let folder = dir.appendingPathComponent("Drive"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let one = try XCTUnwrap(a.tracks.first { $0.title == "One" }), three = try XCTUnwrap(a.tracks.first { $0.title == "Three" }), two = try XCTUnwrap(b.tracks.first { $0.title == "Two" })
        let p = a.createPlaylist("Road", trackIds: [three.id, one.id])
        a.setFollowing("Band", true); a.settings.profileName = "Me"
        listen(a, one, at: 1_700_000_000_000); listen(b, two, at: 1_700_000_100_000)
        let musicBefore = try FileManager.default.contentsOfDirectory(atPath: b.store.musicDirectory.path).sorted()

        let sa = SyncService(library: a, automatic: false), sb = SyncService(library: b, automatic: false)
        let first = expectation(description: "chosen")
        sa.choose(folder); sa.sync { first.fulfill() }
        wait(for: [first], timeout: 60)
        let second = expectation(description: "chosen")
        sb.choose(folder); sb.sync { second.fulfill() }
        wait(for: [second], timeout: 60)
        sync(sa); sync(sb); sync(sa)

        XCTAssertEqual(b.playlists.map(\.name), ["Road"])
        XCTAssertEqual(b.playlists[0].trackIds.compactMap { b.track($0)?.title }, ["Three", "One"], "order arrives")
        XCTAssertEqual(b.playlists[0].id, p.id)
        XCTAssertTrue(b.isFollowing("Band")); XCTAssertEqual(b.settings.profileName, "Me")
        XCTAssertEqual(a.history.records.count, 2); XCTAssertEqual(b.history.records.count, 2)
        // the song whose music is only on A is listed on B, but never as playable
        let ghost = try XCTUnwrap(b.tracks.first { $0.title == "Three" })
        XCTAssertTrue(ghost.isPlaceholder); XCTAssertFalse(b.isAvailable(ghost))
        XCTAssertFalse(ghost.hasArtwork, "pictures of songs are not synchronized")
        let there = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        XCTAssertFalse(there.contains { $0.hasSuffix(".img") }, "no picture was uploaded")
        let list = try XCTUnwrap(there.first { $0.split(separator: "/").last?.hasPrefix("Songs on ") == true })
        XCTAssertEqual(try JSONDecoder().decode(SyncSongList.self, from: Data(contentsOf: folder.appendingPathComponent(list))).count, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.store.musicDirectory.path).sorted(), musicBefore, "no music file was touched")
        XCTAssertEqual(a.tracks.count, 3); XCTAssertEqual(b.tracks.count, 3)
        XCTAssertFalse(try FileManager.default.subpathsOfDirectory(atPath: folder.path).contains { $0.hasSuffix(".wav") }, "music files are not uploaded")

        // its music arrives by import: the song keeps its place in the playlist
        let wav = dir.appendingPathComponent("Three.wav")
        try FileManager.default.copyItem(at: a.fileURL(three), to: wav)
        var arrived = ghost
        arrived.id = UUID(); arrived.fileName = "\(UUID().uuidString).wav"
        try FileManager.default.copyItem(at: wav, to: b.store.musicDirectory.appendingPathComponent(arrived.fileName))
        XCTAssertEqual(b.receive(arrived)?.id, ghost.id); b.refresh()
        XCTAssertTrue(b.isAvailable(try XCTUnwrap(b.track(ghost.id))))
        XCTAssertEqual(b.tracks.count, 3)

        // a restart remembers everything: nothing is sent or received again
        sync(sb); sync(sa)
        let again = SyncService(library: b, automatic: false)
        XCTAssertTrue(again.isOn); XCTAssertNotNil(again.memory.lastSuccess)
        let before = b.store.snapshot
        sync(again)
        XCTAssertEqual(b.store.snapshot, before)
    }

    func testDeletedPlaylistStaysDeletedAndAMissingFolderIsReported() throws {
        let a = try library("a", ["One"]), b = try library("b", ["One"])
        let folder = dir.appendingPathComponent("Drive"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = a.createPlaylist("Road", trackIds: a.tracks.map(\.id)); _ = a.createPlaylist("Keep", trackIds: [])
        let sa = SyncService(library: a, automatic: false), sb = SyncService(library: b, automatic: false)
        for s in [sa, sb] { let e = expectation(description: "chosen"); s.choose(folder); s.sync { e.fulfill() }; wait(for: [e], timeout: 60) }
        XCTAssertEqual(b.playlists.count, 2)
        b.deletePlaylist(p.id)
        sync(sb); sync(sa)
        XCTAssertEqual(a.playlists.map(\.name), ["Keep"])

        try FileManager.default.removeItem(at: folder)
        let e = expectation(description: "failed")
        sa.sync { e.fulfill() }
        wait(for: [e], timeout: 60)
        guard case .failed = sa.status else { return XCTFail("a missing folder is a failure, not a success: \(sa.status)") }
    }

    // MARK: sharing

    func testSharedPlaylistIsImportedOnceAndNothingIsReplaced() throws {
        let a = try library("a", ["One", "Two"]), b = try library("b", ["One"])
        let p = a.createPlaylist("Road", trackIds: a.tracks.map(\.id))
        let mine = PersonalCollections(library: a)
        let content = try XCTUnwrap(a.shareContent(.playlist(p.id), collections: mine, profile: { _ in nil }))
        var file: URL?
        let done = expectation(description: "exported")
        a.exportShare(content, includeAudio: true, flag: CancellationFlag(), progress: { _ in }) { file = try? $0.get(); done.fulfill() }
        wait(for: [done], timeout: 60)
        let url = try XCTUnwrap(file)
        XCTAssertEqual(url.pathExtension, "seemless")
        for round in 1...2 {
            var plan: ShareImportPlan?
            let read = expectation(description: "read")
            b.inspectShare(url) { plan = try? $0.get(); read.fulfill() }
            wait(for: [read], timeout: 60)
            let found = try XCTUnwrap(plan)
            XCTAssertEqual(found.missing.count, round == 1 ? 1 : 0)
            var result: ShareImportResult?
            let imported = expectation(description: "imported")
            b.importShare(found, addMusic: true, fillInformation: false, makePlaylist: round == 1) { result = $0; imported.fulfill() }
            wait(for: [imported], timeout: 60)
            XCTAssertEqual(result?.added, round == 1 ? 1 : 0)
            XCTAssertEqual(b.tracks.count, 2, "no duplicates")
        }
        XCTAssertEqual(b.playlists.first?.trackIds.compactMap { b.track($0)?.title }, ["One", "Two"])
        XCTAssertTrue(b.tracks.allSatisfy(b.isAvailable))
    }

    @MainActor func testEveryKindHasAPicture() throws {
        let a = try library("a", ["One", "Two"])
        for i in 0..<30 { listen(a, a.tracks[i % 2], at: Int64(Date().timeIntervalSince1970 * 1000) - Int64(i + 1) * 120_000) }
        let mine = PersonalCollections(library: a), p = a.createPlaylist("Road", trackIds: a.tracks.map(\.id))
        let album = try XCTUnwrap(a.index.albums.keys.first)
        for s in [ShareSubject.track(a.tracks[0].id), .album(album), .artist(OnlineArtist(name: "Band")), .artistMusic(try XCTUnwrap(a.index.artists.keys.first)), .playlist(p.id), .recap(.month, .today()), .recap(.year, .today()), .statistics] {
            let c = try XCTUnwrap(a.shareContent(s, collections: mine, profile: { _ in nil }), "\(s)")
            let image = try XCTUnwrap(ShareCard.render(c.manifest, images: [:], tint: .red), "\(s)")
            XCTAssertEqual(image.size.width * image.scale, 1080); XCTAssertEqual(image.size.height * image.scale, 1350)
            let shot = XCTAttachment(image: image); shot.name = "share-\(c.kind.rawValue)"; shot.lifetime = .keepAlways; add(shot)
        }
        let statistics = try XCTUnwrap(a.shareContent(.statistics, collections: mine, profile: { _ in nil })?.manifest.figures)
        XCTAssertEqual(statistics.minutes, 30, "the shared figures are the listened minutes")
    }

    // MARK: profile export

    func testProtectedFileOpensOnlyWithItsPassword() throws {
        let plain = dir.appendingPathComponent("plain"), locked = dir.appendingPathComponent("locked"), out = dir.appendingPathComponent("out")
        for size in [0, 5, 1 << 20, (1 << 20) * 2 + 77] {
            let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
            try data.write(to: plain)
            try ProtectedFile.protect(plain, to: locked, password: "correct horse", rounds: 1000)
            XCTAssertTrue(ProtectedFile.isProtected(locked)); XCTAssertFalse(ProtectedFile.isProtected(plain))
            try ProtectedFile.open(locked, to: out, password: "correct horse")
            XCTAssertEqual(try Data(contentsOf: out), data)
            try FileManager.default.removeItem(at: out)
            XCTAssertThrowsError(try ProtectedFile.open(locked, to: out, password: "Correct horse"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "nothing is left after a wrong password")
        }
        // changed, or cut off after a whole part
        let whole = try Data(contentsOf: locked)
        var changed = whole; changed[changed.count / 2] ^= 1
        try changed.write(to: locked); XCTAssertThrowsError(try ProtectedFile.open(locked, to: out, password: "correct horse"))
        try whole.prefix(32 + 4 + 28 + (1 << 20)).write(to: locked); XCTAssertThrowsError(try ProtectedFile.open(locked, to: out, password: "correct horse"))
    }

    func testProtectedProfileComesBackWithEverything() throws {
        let a = try library("a", ["One", "Two"]), b = try library("b", ["One"])
        ProfileStore.shared.configure(directory: a.store.directory)
        XCTAssertTrue(ProfileStore.shared.setPhoto(try XCTUnwrap(UITestSeed.testImage(hue: 0.5, label: "P"))))
        a.settings.profileName = "Me"; _ = a.createPlaylist("Road", trackIds: a.tracks.map(\.id)); listen(a, a.tracks[0], at: 1_700_000_000_000)
        var file: URL?
        let exported = expectation(description: "exported")
        a.backup.backUp(includeAudio: false, profile: true, password: "correct horse") { file = $0; exported.fulfill() }
        wait(for: [exported], timeout: 120)
        let url = try XCTUnwrap(file)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.pathExtension, "seemlessprofile"); XCTAssertTrue(ProtectedFile.isProtected(url))

        ProfileStore.shared.removePhoto(); ProfileStore.shared.configure(directory: b.store.directory)
        b.backup.inspect(url) { _ in XCTFail("a locked file has no content to show yet") }
        let asks = expectation(for: NSPredicate { _, _ in b.backup.lockedFile != nil }, evaluatedWith: nil)
        wait(for: [asks], timeout: 30)
        b.backup.unlock("wrong password")
        let wrong = expectation(for: NSPredicate { _, _ in b.backup.wrongPassword && b.backup.lockedFile != nil }, evaluatedWith: nil)
        wait(for: [wrong], timeout: 60)
        b.backup.unlock("correct horse")
        let opened = expectation(for: NSPredicate { _, _ in b.backup.pendingInspection != nil }, evaluatedWith: nil)
        wait(for: [opened], timeout: 60)
        let i = try XCTUnwrap(b.backup.pendingInspection), plan = b.backup.plan(i, mode: .merge, restoreSettings: true)
        XCTAssertEqual(plan.added, 1); XCTAssertTrue(plan.photo)
        let restored = expectation(description: "restored")
        b.backup.restore(i, plan: plan) { XCTAssertTrue($0); restored.fulfill() }
        wait(for: [restored], timeout: 60)
        XCTAssertEqual(b.tracks.count, 2); XCTAssertEqual(b.playlists.map(\.name), ["Road"]); XCTAssertEqual(b.history.records.count, 1)
        XCTAssertEqual(b.settings.profileName, "Me"); XCTAssertNotNil(ProfileStore.shared.image)
    }
}
