import XCTest
@testable import SeemlessCore

final class SharePackageTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func source(_ title: String, artist: String = "Band", album: String = "LP", bytes: Int = 5000, art: Bool = true) throws -> SharePackage.Source {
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
        let url = dir.appendingPathComponent("p.seemless")
        try SharePackage.write(to: url, .init(kind: .playlist, title: "Road Trip"), sources: s, includeAudio: false, appVersion: "1.3", hash: { _ in nil })
        let (m, zip) = try SharePackage.read(url)
        XCTAssertEqual(m.title, "Road Trip")
        XCTAssertFalse(m.includesAudio)
        XCTAssertEqual(m.tracks.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(m.tracks.map(\.position), [1, 2, 3])
        XCTAssertTrue(m.tracks.allSatisfy { $0.audio == nil })
        XCTAssertFalse(zip.order.contains { $0.hasPrefix("audio/") }, "no audio in an information-only package")
        XCTAssertEqual(zip.order.filter { $0.hasPrefix("artwork/") }.count, 2, "artwork once per album")
        XCTAssertEqual(m.tracks[0].catalogueTrackId, 42)
        XCTAssertEqual(m.tracks[0].appleMusicURL, "https://music.apple.com/album/7")
        XCTAssertNotNil(m.cover)
    }

    func testAudioPackageCarriesTheExactFilesAndItsSizeIsEstimated() throws {
        let s = [try source("One", bytes: 70_000), try source("Two", bytes: 30_000, art: false)]
        let est = SharePackage.estimatedSize(s, includeAudio: true)
        XCTAssertGreaterThanOrEqual(est, 100_000)
        XCTAssertLessThan(SharePackage.estimatedSize(s, includeAudio: false), 20_000)
        let url = dir.appendingPathComponent("a.seemless")
        var last = 0.0
        try SharePackage.write(to: url, .init(kind: .playlist, title: "Mix"), sources: s, includeAudio: true, appVersion: "1.3", hash: { _ in nil }, progress: { last = $0 })
        XCTAssertEqual(last, 1)
        let (m, zip) = try SharePackage.read(url)
        XCTAssertTrue(m.includesAudio)
        XCTAssertEqual(m.tracks.map(\.audio), ["audio/001.flac", "audio/002.flac"])
        let out = dir.appendingPathComponent("out.flac")
        _ = try zip.extract("audio/001.flac", to: out)
        XCTAssertEqual(try Data(contentsOf: out), try Data(contentsOf: s[0].audio!), "the audio is the same file")
        XCTAssertNil(m.tracks[1].artwork)
    }

    func testCancellingLeavesNoFileAndNothingIsOverwritten() throws {
        let s = [try source("One"), try source("Two")]
        let url = dir.appendingPathComponent("c.seemless")
        XCTAssertThrowsError(try SharePackage.write(to: url, .init(kind: .playlist, title: "X"), sources: s, includeAudio: true, appVersion: "1", hash: { _ in nil }, isCancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try Data("keep".utf8).write(to: url)
        XCTAssertThrowsError(try SharePackage.write(to: url, .init(kind: .playlist, title: "X"), sources: s, includeAudio: false, appVersion: "1", hash: { _ in nil }))
        XCTAssertEqual(try String(contentsOf: url), "keep")
    }

    func testMatchingUsesTheBestEvidenceAndListsWhatIsMissing() {
        func t(_ title: String, _ artist: String, album: String = "LP", ms: Int64 = 200_000, size: Int64 = 1, hash: String? = nil) -> Track {
            var x = Track(fileName: title, title: title, artist: artist, album: album, durationMs: ms, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: size)
            x.contentHash = hash; return x
        }
        let lib = [t("Renamed", "Someone", hash: "abc"), t("Song B", "Band", size: 999, hash: "zzz"), t("Song C", "Band", album: "Live", ms: 260_000),
                   t("Song C", "Band", album: "LP", ms: 201_000), t("Song D", "Band", ms: 400_000)]
        func e(_ pos: Int, _ title: String, hash: String? = nil, size: Int64? = nil, ms: Int64 = 200_000) -> SharePackage.Entry {
            .init(position: pos, title: title, artist: "Band", album: "LP", durationMs: ms, fileSize: size, contentHash: hash)
        }
        let m = SharePackage.match([e(5, "Missing"), e(1, "Anything", hash: "abc"), e(2, "Song B", size: 999), e(3, "Song C"), e(4, "Song D")], library: lib)
        XCTAssertEqual(m.map(\.entry.position), [1, 2, 3, 4, 5], "package order")
        XCTAssertEqual(m.map(\.kind), [.fingerprint, .file, .tags, .title, nil])
        XCTAssertEqual(m[0].trackId, lib[0].id)
        XCTAssertEqual(m[2].trackId, lib[3].id, "the same album and length, not the live version")
        XCTAssertFalse(m[4].found)
    }

    func testRejectsOtherFilesAndNewerVersions() throws {
        let url = dir.appendingPathComponent("x.zip")
        try ZipArchive.write([("other.json", Data("{}".utf8))]).write(to: url)
        XCTAssertThrowsError(try SharePackage.read(url))
        var m = SharePackage.Manifest(kind: .song, title: "N")
        m.version = 9
        let newer = dir.appendingPathComponent("n.seemless")
        try ZipArchive.write([(SharePackage.manifestName, try JSONEncoder.seemless.encode(m))]).write(to: newer)
        XCTAssertThrowsError(try SharePackage.read(newer)) { XCTAssertTrue($0.localizedDescription.contains("newer")) }
        // a kind this version does not know, in a newer package: "update", not "damaged"
        let future = #"{"format":"seemless-share","version":2,"kind":"hologram"}"#
        try? FileManager.default.removeItem(at: newer)
        try ZipArchive.write([(SharePackage.manifestName, Data(future.utf8))]).write(to: newer)
        XCTAssertThrowsError(try SharePackage.read(newer)) { XCTAssertTrue($0.localizedDescription.contains("newer")) }
    }

    func testReadsPlaylistFilesFromEarlierVersions() throws {
        let old = #"{"format":"seemless-playlist","version":1,"exportedAt":"2026-12-01T10:00:00Z","appVersion":"1.2.2","includesAudio":false,"playlist":{"name":"Old List","cover":"artwork/1.img"},"tracks":[{"position":1,"title":"One","artist":"Band","durationMs":200000}]}"#
        let url = dir.appendingPathComponent("o.seemlessplaylist")
        try ZipArchive.write([("playlist.json", Data(old.utf8)), ("artwork/1.img", Data([1, 2]))]).write(to: url)
        let (m, zip) = try SharePackage.read(url)
        XCTAssertEqual(m.kind, .playlist); XCTAssertEqual(m.title, "Old List"); XCTAssertEqual(m.tracks.map(\.title), ["One"])
        XCTAssertEqual(try zip.data(m.cover ?? "", limit: 100), Data([1, 2]))
    }

    func testPlaylistCarriesItsOwnPictureAndDescription() throws {
        let cover = dir.appendingPathComponent("c.jpg"); try Data(repeating: 9, count: 50).write(to: cover)
        var m = SharePackage.Manifest(kind: .playlist, title: "P"); m.details = "For the road"; m.customCover = true
        let url = dir.appendingPathComponent("p.seemless")
        try SharePackage.write(to: url, m, sources: [try source("One")], cover: cover, appVersion: "1.3", hash: { _ in nil })
        let (r, zip) = try SharePackage.read(url)
        XCTAssertEqual(r.details, "For the road"); XCTAssertEqual(r.customCover, true); XCTAssertEqual(r.cover, "artwork/cover.img")
        XCTAssertEqual(try zip.data("artwork/cover.img", limit: 100), Data(repeating: 9, count: 50))
    }

    func testArtistAndFiguresRoundTripWithoutMusic() throws {
        var profile = ArtistProfile(key: "band", name: "Band"); profile.catalogueId = 5; profile.discography = [.init(title: "LP", year: 1999, type: "Album")]
        var a = SharePackage.Manifest(kind: .artist, title: "Band"); a.artist = .init(profile)
        let url = dir.appendingPathComponent("a.seemless")
        try SharePackage.write(to: url, a, includeAudio: true, appVersion: "1.3", hash: { _ in nil })
        let r = try SharePackage.read(url).manifest
        XCTAssertEqual(r.artist?.profile, profile); XCTAssertFalse(r.includesAudio, "no songs, so no music")
        var f = SharePackage.Figures(period: "all", minutes: 1200)
        f.numbers = [.init("Songs", "300")]; f.topSongs = [.init(name: "One", detail: "Band", plays: 9, minutes: 30, artwork: "artwork/s1.img")]
        let pic = dir.appendingPathComponent("s1"); try Data([5]).write(to: pic)
        var s = SharePackage.Manifest(kind: .statistics, title: "All Time"); s.figures = f
        let url2 = dir.appendingPathComponent("s.seemless")
        try SharePackage.write(to: url2, s, pictures: ["artwork/s1.img": pic], appVersion: "1.3", hash: { _ in nil })
        let (rs, zip) = try SharePackage.read(url2)
        XCTAssertEqual(rs.figures, f); XCTAssertEqual(try zip.data("artwork/s1.img", limit: 10), Data([5]))
    }

    func testSharedInformationOnlyFillsGaps() throws {
        var e = SharePackage.Entry(position: 1, title: "One", artist: "Other", album: "LP", durationMs: 1, contentHash: nil)
        e.trackNumber = 4; e.genre = "Rock"; e.genres = ["Rock", "Pop"]; e.dates = SongDates(original: "1980"); e.year = 1980
        var t = Track(fileName: "x", title: "Mine", artist: "Band", durationMs: 1, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1)
        t.provenance["year"] = Track.manual      // the user emptied the year
        XCTAssertTrue(t.fill(from: e))
        XCTAssertEqual(t.title, "Mine"); XCTAssertEqual(t.artist, "Band"); XCTAssertNil(t.year)
        XCTAssertEqual(t.album, "LP"); XCTAssertEqual(t.trackNumber, 4); XCTAssertEqual(t.allGenres, ["Rock", "Pop"]); XCTAssertEqual(t.dates.original, "1980")
        XCTAssertFalse(t.fill(from: e), "nothing more to add")
    }

    /// A file without tags arrives with the sender's names, and is recognised the next time.
    func testANewSongIsCalledWhatTheSenderCallsIt() {
        let sent = Track(fileName: "a.wav", title: "One / Two", artist: "Band", album: "Album", albumArtist: "Band", durationMs: 1000, format: "WAV", sampleRate: 44_100, channels: 1, fileSize: 88_244)
        let entry = SharePackage.Entry(sent, position: 1)
        var new = Track(fileName: "b.wav", title: "recording 17", durationMs: 1000, format: "WAV", sampleRate: 44_100, channels: 1, fileSize: 88_244)
        XCTAssertNil(SharePackage.match([entry], library: [new])[0].trackId)
        new.describe(as: entry)
        XCTAssertEqual([new.title, new.artist, new.album, new.albumArtist], ["One / Two", "Band", "Album", "Band"])
        XCTAssertEqual(SharePackage.match([entry], library: [new])[0].trackId, new.id)
    }
}
