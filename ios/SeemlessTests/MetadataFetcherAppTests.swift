import XCTest
@testable import Seemless
import SeemlessCore

/// Artist downloads and saving catalogue information, with prepared answers (no network, no Apify).
final class MetadataFetcherAppTests: XCTestCase {
    private final class Source: CatalogueSource, @unchecked Sendable {
        var answer: Result<[CatalogueItem], Error>
        private(set) var queries: [CatalogueQuery] = []
        init(_ a: Result<[CatalogueItem], Error>) { answer = a }
        func search(_ q: CatalogueQuery, maxAge: TimeInterval) async throws -> [CatalogueItem] { queries.append(q); return try answer.get() }
    }
    private final class Asked { var names: [String] = [] }

    private func library(_ artists: [String], online: Bool = true) throws -> LibraryModel {
        let lib = try LibraryModel(directory: FileManager.default.temporaryDirectory.appendingPathComponent("mf-\(UUID().uuidString)"))
        add(artists, to: lib)
        lib.settings.onlineMetadata = online
        return lib
    }
    private func add(_ artists: [String], to lib: LibraryModel) {
        for a in artists {
            lib.store.add(Track(fileName: "\(a).ogg", title: "Song of \(a)", artist: a, album: "Album", durationMs: 200_000, format: "Ogg Vorbis", sampleRate: 44_100, channels: 2, fileSize: 1))
        }
        lib.refresh()
    }
    private func service(_ lib: LibraryModel, _ asked: Asked, fail: @escaping (String) -> Error? = { _ in nil }) -> ArtistInfoService {
        ArtistInfoService(library: lib, fetch: { name, key, _ in
            asked.names.append(name)
            if let e = fail(name) { throw e }
            return ArtistProfile(key: key, name: name)
        }, coolEnough: { true })
    }
    private func until(_ what: String, _ ok: @escaping () -> Bool) async throws {
        for _ in 0..<200 { if ok() { return }; try await Task.sleep(nanoseconds: 20_000_000) }
        XCTFail("timed out: \(what)")
    }

    @MainActor func testNothingIsDownloadedForAnExistingLibraryUnasked() async throws {
        let lib = try library(["A", "B"]), asked = Asked(), s = service(lib, asked)
        lib.settings.artistInfoAutoDownload = true
        s.checkForNewArtists()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(asked.names, [])
        // an artist who arrives later
        add(["C"], to: lib)
        s.checkForNewArtists()
        try await until("the new artist") { s.profile("c") != nil }
        XCTAssertEqual(asked.names, ["C"])
        // opening a page fills in what is missing, once
        await s.pageOpened(name: "A", key: "a"); await s.pageOpened(name: "A", key: "a")
        XCTAssertEqual(asked.names, ["C", "A"])
        withExtendedLifetime(lib) {}
    }

    @MainActor func testAutomaticDownloadsOffMeansNone() async throws {
        let lib = try library(["A"]), asked = Asked(), s = service(lib, asked)
        s.checkForNewArtists(); add(["B"], to: lib); s.checkForNewArtists()
        await s.pageOpened(name: "A", key: "a")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(asked.names, [])
        withExtendedLifetime(lib) {}
    }

    @MainActor func testDownloadAllCountsReusesAndSkips() async throws {
        let lib = try library(["A", "B", "C"]), asked = Asked()
        let s = service(lib, asked) { $0 == "B" ? OnlineError.notFound : nil }
        await s.download(name: "A", key: "a")
        s.downloadAll()
        XCTAssertEqual(s.bulk?.total, 2, "A is already there")
        try await until("the end") { s.bulk?.active == false }
        XCTAssertEqual(s.bulk?.state, .finished); XCTAssertEqual(s.bulk?.downloaded, 1); XCTAssertEqual(s.bulk?.notFound, 1)
        XCTAssertEqual(asked.names, ["A", "B", "C"])
        XCTAssertTrue(s.missingArtists.isEmpty)
        withExtendedLifetime(lib) {}
    }

    @MainActor func testDownloadAllStopsWhenThereIsNoConnectionAndCanBeCancelled() async throws {
        let lib = try library(["A", "B", "C", "D", "E"]), asked = Asked()
        let s = service(lib, asked) { _ in OnlineError.offline("MusicBrainz") }
        s.downloadAll()
        try await until("the stop") { s.bulk?.active == false }
        XCTAssertEqual(asked.names.count, 3)
        if case .stopped = s.bulk?.state {} else { XCTFail("\(String(describing: s.bulk))") }
        s.downloadAll(); s.cancelDownloadAll()
        XCTAssertEqual(s.bulk?.state, .cancelled)
        withExtendedLifetime(lib) {}
    }

    @MainActor func testARefreshKeepsWhatOtherServicesAdded() async throws {
        let lib = try library(["A"]), s = service(lib, Asked())
        await s.download(name: "A", key: "a")
        var c = CatalogueItem(kind: .artist, name: "A"); c.artistId = 7; c.artistURL = "https://music.apple.com/artist/7"
        s.attach(c, to: "a")
        await s.download(name: "A", key: "a")
        XCTAssertEqual(s.profile("a")?.catalogueId, 7)
        XCTAssertEqual(s.profile("a")?.sources.contains("Metadata Fetcher"), true)
        withExtendedLifetime(lib) {}
    }

    private func item() -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: "Song of A")
        i.artist = "A"; i.album = "Album"; i.trackId = 1; i.albumId = 2; i.durationMs = 200_500; i.genre = "Rock"; i.trackNumber = 4; i.releaseDate = "2001-02-03T08:00:00Z"
        return i
    }

    @MainActor func testSavingAReviewedSong() async throws {
        let lib = try library(["A"]), src = Source(.success([item()]))
        let f = MetadataFetcherService(library: lib, source: src, hasToken: true, musicBrainz: { _, _ in [] })
        let entry = await f.confidentSong(title: "Song of A", artist: "A", durationMs: 200_000)
        let found = try XCTUnwrap(entry), id = lib.tracks[0].id
        let m = await f.compare(found)
        _ = try lib.save(MetadataApplication.proposals(for: lib.tracks[0], from: m), catalogue: CatalogueInfo(found), to: id)
        let t = try XCTUnwrap(lib.track(id))
        XCTAssertEqual(t.genre, "Rock"); XCTAssertEqual(t.trackNumber, 4); XCTAssertEqual(t.year, 2001)
        XCTAssertEqual(t.provenance["genre"], "Metadata Fetcher"); XCTAssertEqual(t.catalogue?.trackId, 1)
        // kept after a restart
        lib.saveNow()
        XCTAssertEqual(try LibraryModel(directory: lib.store.directory).track(id)?.catalogue?.albumId, 2)
    }

    @MainActor func testNothingIsSentWithoutPermission() async throws {
        let lib = try library(["A"], online: false), src = Source(.success([item()]))
        let f = MetadataFetcherService(library: lib, source: src, hasToken: true, musicBrainz: { _, _ in [] })
        do { _ = try await f.songs(title: "x", artist: nil); XCTFail("should be refused") } catch { XCTAssertEqual(error as? FetcherError, .turnedOff) }
        XCTAssertTrue(src.queries.isEmpty)
        withExtendedLifetime(lib) {}
    }

    @MainActor func testARejectedTokenIsReported() async throws {
        let lib = try library(["A"]), src = Source(.failure(FetcherError.tokenRejected))
        let f = MetadataFetcherService(library: lib, source: src, hasToken: true, musicBrainz: { _, _ in [] })
        _ = try? await f.songs(title: "x", artist: nil)
        XCTAssertNotNil(f.tokenStatus)
        let none = await f.confidentSong(title: "x", artist: "y")
        XCTAssertNil(none, "recognition goes on without the catalogue")
        withExtendedLifetime(lib) {}
    }
}
