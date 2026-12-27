import XCTest
@testable import SeemlessCore

final class PlaylistPackageTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func source(_ title: String, artist: String = "Band", album: String = "LP", bytes: Int = 5000, art: Bool = true) throws -> PlaylistPackage.Source {
        let audio = dir.appendingPathComponent("\(UUID().uuidString).flac")
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ title.count) }).write(to: audio)
        var artwork: URL?
        if art { artwork = dir.appendingPathComponent("\(UUID().uuidString).img"); try Data(repeating: 7, count: 300).write(to: artwork!) }
        var t = Track(fileName: audio.lastPathComponent, title: title, artist: artist, album: album, albumArtist: artist, trackNumber: 1,
                      durationMs: 200_000, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: Int64(bytes), hasArtwork: art)
        var item = CatalogueItem(kind: .track, name: title)
        item.trackId = 42; item.albumId = 7; item.albumURL = "https://music.apple.com/album/7"
        t.catalogue = CatalogueInfo(item, source: "test")
        return .init(track: t, audio: audio, artwork: artwork)
    }

    func testInformationOnlyRoundTripKeepsOrderAndHoldsNoAudio() throws {
        let s = [try source("One"), try source("Two"), try source("Three", album: "Other")]
        let url = dir.appendingPathComponent("p.seemlessplaylist")
        try PlaylistPackage.write(to: url, name: "Road Trip", sources: s, includeAudio: false, appVersion: "1.3", hash: { _ in nil })
        let (m, zip) = try PlaylistPackage.read(url)
        XCTAssertEqual(m.playlist.name, "Road Trip")
        XCTAssertFalse(m.includesAudio)
        XCTAssertEqual(m.tracks.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(m.tracks.map(\.position), [1, 2, 3])
        XCTAssertTrue(m.tracks.allSatisfy { $0.audio == nil })
        XCTAssertFalse(zip.order.contains { $0.hasPrefix("audio/") }, "no audio in an information-only package")
        XCTAssertEqual(zip.order.filter { $0.hasPrefix("artwork/") }.count, 2, "artwork once per album")
        XCTAssertEqual(m.tracks[0].catalogueTrackId, 42)
        XCTAssertEqual(m.tracks[0].appleMusicURL, "https://music.apple.com/album/7")
        XCTAssertNotNil(m.playlist.cover)
    }

    func testAudioPackageCarriesTheExactFilesAndItsSizeIsEstimated() throws {
        let s = [try source("One", bytes: 70_000), try source("Two", bytes: 30_000, art: false)]
        let est = PlaylistPackage.estimatedSize(s, includeAudio: true)
        XCTAssertGreaterThanOrEqual(est, 100_000)
        XCTAssertLessThan(PlaylistPackage.estimatedSize(s, includeAudio: false), 20_000)
        let url = dir.appendingPathComponent("a.seemlessplaylist")
        var last = 0.0
        try PlaylistPackage.write(to: url, name: "Mix", sources: s, includeAudio: true, appVersion: "1.3", hash: { _ in nil }, progress: { last = $0 })
        XCTAssertEqual(last, 1)
        let (m, zip) = try PlaylistPackage.read(url)
        XCTAssertTrue(m.includesAudio)
        XCTAssertEqual(m.tracks.map(\.audio), ["audio/001.flac", "audio/002.flac"])
        let out = dir.appendingPathComponent("out.flac")
        _ = try zip.extract("audio/001.flac", to: out)
        XCTAssertEqual(try Data(contentsOf: out), try Data(contentsOf: s[0].audio), "the audio is the same file")
        XCTAssertNil(m.tracks[1].artwork)
    }

    func testCancellingLeavesNoFileAndNothingIsOverwritten() throws {
        let s = [try source("One"), try source("Two")]
        let url = dir.appendingPathComponent("c.seemlessplaylist")
        XCTAssertThrowsError(try PlaylistPackage.write(to: url, name: "X", sources: s, includeAudio: true, appVersion: "1", hash: { _ in nil }, isCancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try Data("keep".utf8).write(to: url)
        XCTAssertThrowsError(try PlaylistPackage.write(to: url, name: "X", sources: s, includeAudio: false, appVersion: "1", hash: { _ in nil }))
        XCTAssertEqual(try String(contentsOf: url), "keep")
    }

    func testMatchingUsesTheBestEvidenceAndListsWhatIsMissing() {
        func t(_ title: String, _ artist: String, album: String = "LP", ms: Int64 = 200_000, size: Int64 = 1, hash: String? = nil) -> Track {
            var x = Track(fileName: title, title: title, artist: artist, album: album, durationMs: ms, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: size)
            x.contentHash = hash; return x
        }
        let lib = [t("Renamed", "Someone", hash: "abc"), t("Song B", "Band", size: 999, hash: "zzz"), t("Song C", "Band", album: "Live", ms: 260_000),
                   t("Song C", "Band", album: "LP", ms: 201_000), t("Song D", "Band", ms: 400_000)]
        func e(_ pos: Int, _ title: String, hash: String? = nil, size: Int64? = nil, ms: Int64 = 200_000) -> PlaylistPackage.Entry {
            .init(position: pos, title: title, artist: "Band", album: "LP", durationMs: ms, fileSize: size, contentHash: hash)
        }
        let m = PlaylistPackage.match([e(5, "Missing"), e(1, "Anything", hash: "abc"), e(2, "Song B", size: 999), e(3, "Song C"), e(4, "Song D")], library: lib)
        XCTAssertEqual(m.map(\.entry.position), [1, 2, 3, 4, 5], "package order")
        XCTAssertEqual(m.map(\.kind), [.fingerprint, .file, .tags, .title, nil])
        XCTAssertEqual(m[0].trackId, lib[0].id)
        XCTAssertEqual(m[2].trackId, lib[3].id, "the same album and length, not the live version")
        XCTAssertFalse(m[4].found)
    }

    func testRejectsOtherFilesAndNewerVersions() throws {
        let url = dir.appendingPathComponent("x.zip")
        try ZipArchive.write([("other.json", Data("{}".utf8))]).write(to: url)
        XCTAssertThrowsError(try PlaylistPackage.read(url))
        var m = PlaylistPackage.Manifest(format: PlaylistPackage.format, version: 9, exportedAt: Date(), appVersion: "9", includesAudio: false,
                                         playlist: .init(name: "N"), tracks: [])
        let newer = dir.appendingPathComponent("n.seemlessplaylist")
        try ZipArchive.write([(PlaylistPackage.manifestName, try JSONEncoder.seemless.encode(m))]).write(to: newer)
        XCTAssertThrowsError(try PlaylistPackage.read(newer)) { XCTAssertTrue($0.localizedDescription.contains("newer")) }
        m.version = 1
        try? FileManager.default.removeItem(at: newer)
        try ZipArchive.write([(PlaylistPackage.manifestName, try JSONEncoder.seemless.encode(m))]).write(to: newer)
        XCTAssertNoThrow(try PlaylistPackage.read(newer))
    }
}
