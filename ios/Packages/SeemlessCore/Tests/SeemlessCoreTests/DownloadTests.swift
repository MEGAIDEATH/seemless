import XCTest
@testable import SeemlessCore

final class DownloadTests: XCTestCase {
    // MARK: helpers
    private func song(_ name: String, _ artist: String = "Ada", album: String? = "First", ms: Int64? = 200_000, id: Int? = nil, albumId: Int? = nil, count: Int? = nil) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: name)
        i.artist = artist; i.album = album; i.durationMs = ms; i.trackId = id; i.albumId = albumId; i.trackCount = count
        return i
    }
    private func file(_ title: String, _ artist: String = "Ada", album: String? = nil, ms: Int64? = 200_000, isrc: String? = nil, kind: AudioKind = .mp3, id: String = "x", size: Int64? = nil) -> SourceCandidate {
        SourceCandidate(source: "test", sourceName: "Test", itemId: id, title: title, artist: artist, album: album, durationMs: ms, isrc: isrc, kind: kind, url: "https://example.org/\(id)", fileSize: size)
    }
    private func rejected(_ w: CatalogueItem, _ c: SourceCandidate, isrc: String? = nil) -> TrackMatchingService.Rejection? {
        if case .rejected(let r) = TrackMatchingService.compare(w, isrcs: [isrc].compactMap { $0 }, with: c) { return r }; return nil
    }

    // MARK: matching
    func testSameRecordingIsAccepted() {
        XCTAssertNil(rejected(song("Blue Sky"), file("Blue Sky")))
        XCTAssertNil(rejected(song("Blue Sky (feat. Ben)", "Ada & Ben"), file("blue sky", "Ada")))
        XCTAssertNil(rejected(song("Blue Sky"), file("Blue Sky (Original Mix)", ms: 202_900)))
        XCTAssertNil(rejected(song("Blue Sky (Live at Home)"), file("Blue Sky [Live at Home]")))
        XCTAssertNil(rejected(song("Café"), file("Cafe")))
    }
    func testRemastersAreRecordingsOfTheirOwn() {
        XCTAssertEqual(rejected(song("Blue Sky"), file("Ada - Blue Sky [2011 Remaster]")), .version)
        XCTAssertEqual(rejected(song("Blue Sky - Remastered 2011"), file("Blue Sky")), .version)
        XCTAssertEqual(rejected(song("Blue Sky", album: "First (Remastered)"), file("Blue Sky", album: "First")), .version)
        XCTAssertEqual(rejected(song("Blue Sky (2011 Remaster)"), file("Blue Sky (2020 Remaster)")), .version)
        XCTAssertNil(rejected(song("Blue Sky (2011 Remaster)"), file("Blue Sky - Remastered 2011")))
        XCTAssertNil(rejected(song("Blue Sky", album: "First (2011 Remaster)"), file("Blue Sky (Remastered)")))
        XCTAssertNil(rejected(song("Blue Sky (2011 Remaster)"), file("Blue Sky", isrc: "GBAAA0000001"), isrc: "GBAAA0000001"), "the code settles it")
        XCTAssertNil(RemasterMark(title: "The Remaster", album: "Remasters of the Universe"), "a name is not a mark")
        // the original and its remaster are both taken from a discography; a library file rarely says which it is
        let p = DownloadPlan.make(scope: .artist, title: "Ada", songs: [song("Blue Sky", id: 1, albumId: 1), song("Blue Sky (2011 Remaster)", id: 2, albumId: 2)], candidates: [], owned: OwnedSongs(), queue: DownloadQueue())
        XCTAssertEqual(p.duplicates, 0)
        let t = Track(fileName: "a", title: "Blue Sky", artist: "Ada", durationMs: 200_000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1)
        XCTAssertEqual(OwnedSongs([t]).find(song("Blue Sky (2011 Remaster)")), t.id)
    }
    func testExplicitAndCleanAreNotExchanged() {
        var w = song("Blue Sky"), c = file("Blue Sky")
        w.explicit = true; c.explicit = false
        XCTAssertEqual(rejected(w, c), .explicit)
        w.explicit = false; c.explicit = nil
        XCTAssertNil(rejected(w, c), "the source does not say")
        XCTAssertEqual(rejected(w, file("Blue Sky (Explicit)")), .explicit)
    }
    func testOtherVersionsAreRejected() {
        for t in ["Blue Sky (Live)", "Blue Sky - Acoustic", "Blue Sky (Ben Remix)", "Blue Sky (feat. Cy) [Ben Remix]", "Blue Sky (Sped Up)", "Blue Sky (Instrumental)", "Blue Sky - Radio Edit", "Blue Sky (Clean)"] {
            XCTAssertEqual(rejected(song("Blue Sky"), file(t)), .version, t)
            XCTAssertEqual(rejected(song(t), file("Blue Sky")), .version, "wanted " + t)
        }
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Skies")), .title)
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky Live")), .title)
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", "Ada Tribute Band")), .artist)
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", "")), .artist)
    }
    func testLengthDecides() {
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", ms: 30_000)), .duration, "a preview")
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", ms: 203_100)), .duration)
        XCTAssertEqual(rejected(song("Blue Sky", ms: nil), file("Blue Sky")), .unknownDuration)
        XCTAssertNil(rejected(song("Blue Sky"), file("Blue Sky", ms: nil)), "decided after the download")
        XCTAssertNil(rejected(song("Blue Sky"), file("Blue Sky", album: "Hits", ms: 201_000)))
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", album: "Hits", ms: 202_000)), .duration)
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", album: "Hits", ms: nil)), .unknownDuration)
    }
    func testISRC() {
        XCTAssertEqual(rejected(song("Blue Sky"), file("Blue Sky", isrc: "GBAAA0000002"), isrc: "GB-AAA-00-00001"), .isrc)
        XCTAssertNil(rejected(song("Blue Sky"), file("Blue Sky", isrc: "gb-aaa-00-00001"), isrc: "GBAAA0000001"))
        XCTAssertNil(rejected(song("Blue Sky"), file("Blue Sky", isrc: ""), isrc: "GBAAA0000001"))
    }
    func testBestPrefersAlbumThenQuality() {
        let l = [file("Blue Sky", kind: .mp3, id: "a"), file("Blue Sky", kind: .flac, id: "b"), file("Blue Sky (Live)", kind: .wav, id: "c"), file("Blue Sky", album: "Hits", kind: .flac, id: "d")]
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: l)?.itemId, "b")
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: l + [file("Blue Sky", album: "First", kind: .mp3, id: "e")])?.itemId, "e")
        XCTAssertNil(TrackMatchingService.best(song("Other"), among: l))
    }
    func testGoodAACIsTakenBeforeAnythingThatNeedsConverting() {
        func l(_ aac: Int64) -> [SourceCandidate] { [file("Blue Sky", kind: .flac, id: "flac"), file("Blue Sky", kind: .m4a, id: "aac", size: aac), file("Blue Sky", kind: .mp3, id: "mp3")] }
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: l(6_400_000))?.itemId, "aac", "256 kbit/s")
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: l(2_400_000))?.itemId, "flac", "96 kbit/s")
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: Array(l(2_400_000).dropFirst()))?.itemId, "aac")
    }
    func testOwnedByISRC() {
        var t = Track(fileName: "a", title: "x", durationMs: 1, format: "AAC", sampleRate: 1, channels: 2, fileSize: 1)
        t.catalogue = CatalogueInfo(song("x")); t.catalogue?.credits = SongCredits(source: "MusicBrainz"); t.catalogue?.credits?.isrcs = ["GBAAA0000001"]
        XCTAssertEqual(OwnedSongs([t]).find(isrcs: ["gb-aaa-00-00001"]), t.id)
        XCTAssertNil(OwnedSongs([t]).find(isrcs: ["GBAAA0000002"]))
    }
    func testTheArtistsOwnFileBeatsAConvertedOne() {
        var ogg = file("Blue Sky", kind: .ogg, id: "ogg"); ogg.converted = true
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: [ogg, file("Blue Sky", kind: .mp3, id: "mp3")])?.itemId, "mp3")
        var flac = file("Blue Sky", kind: .flac, id: "flac"); flac.converted = true
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: [flac, file("Blue Sky", kind: .wav, id: "wav")])?.itemId, "flac", "lossless copies of a lossless file are the same")
    }
    func testAlbumBatches() {
        func album(_ id: Int, _ n: Int?) -> CatalogueItem { var a = CatalogueItem(kind: .album, name: "A"); a.albumId = id; a.trackCount = n; return a }
        XCTAssertEqual(ITunesDiscoveryClient.batches([album(1, 100), album(2, 70), album(3, 30), album(4, 250), album(5, 1)]), [[1, 2], [3], [4], [5]])
        XCTAssertEqual(ITunesDiscoveryClient.batches((1...45).map { album($0, 1) }).map(\.count), [20, 20, 5])
    }
    func testOwnedSongs() {
        var t = Track(fileName: "a", title: "Blue Sky", artist: "Ada feat. Ben", durationMs: 199_000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1)
        XCTAssertEqual(OwnedSongs([t]).find(song("Blue Sky")), t.id)
        XCTAssertNil(OwnedSongs([t]).find(song("Blue Sky (Live)")))
        XCTAssertNil(OwnedSongs([t]).find(song("Blue Sky", ms: 260_000)))
        t.title = "Renamed by me"; t.catalogue = CatalogueInfo(song("Blue Sky", id: 7))
        XCTAssertEqual(OwnedSongs([t]).find(song("Blue Sky", id: 7)), t.id)
    }

    // MARK: files
    private func temp(_ d: Data) throws -> URL { let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try d.write(to: u); return u }
    func testSniffer() throws {
        func s(_ b: [UInt8]) throws -> AudioSniffer.Result { AudioSniffer.examine(try temp(Data(b))) }
        let a: (String) -> [UInt8] = { Array($0.utf8) }
        XCTAssertEqual(try s(a("fLaC") + [0, 0]), .audio(.flac))
        XCTAssertEqual(try s(a("RIFF") + [0, 0, 0, 0] + a("WAVEfmt ")), .audio(.wav))
        XCTAssertEqual(try s([0, 0, 0, 32] + a("ftypM4A ")), .audio(.m4a))
        XCTAssertEqual(try s([0, 0, 0, 32] + a("ftypM4P ")), .protected)
        XCTAssertEqual(try s([0xFF, 0xFB, 0x90, 0x00]), .audio(.mp3))
        XCTAssertEqual(try s([0xFF, 0xF1, 0x50, 0x80]), .audio(.aac))
        XCTAssertEqual(try s(a("ID3") + [3, 0, 0, 0, 0, 0, 4] + [1, 2, 3, 4] + [0xFF, 0xFB, 0x90, 0x00]), .audio(.mp3))
        XCTAssertEqual(try s(a("ID3") + [3, 0, 0, 0, 0, 0, 4] + [1, 2, 3, 4] + a("fLaC")), .audio(.flac))
        XCTAssertEqual(try s(a("OggS") + [UInt8](repeating: 0, count: 24) + a("OpusHead")), .unsupported("Opus"))
        XCTAssertEqual(try s(a("<!DOCTYPE html><html>")), .notAudio)
        XCTAssertEqual(try s(a("{\"error\":\"not allowed\"}")), .notAudio)
        XCTAssertEqual(try s([]), .notAudio)
        for (n, k) in [("wav", AudioKind.wav), ("flac", .flac), ("ogg", .ogg)] {
            for u in (Bundle.module.urls(forResourcesWithExtension: n, subdirectory: "Fixtures") ?? []) as [Any] { let f = u as! URL; XCTAssertEqual(AudioSniffer.examine(f), .audio(k), f.path) }
        }
    }
    func testFileCheck() throws {
        let d = Data("fLaC and some more".utf8), u = try temp(d)
        var c = file("x", size: Int64(d.count))
        c.crc32 = CRC32.checksum(d)
        XCTAssertEqual(try DownloadCheck.file(u, expected: c).get(), .flac)
        c.crc32 = 1
        XCTAssertThrowsError(try DownloadCheck.file(u, expected: c).get()) { XCTAssertEqual($0 as? DownloadFailureError, .init(.damaged)) }
        c.fileSize = 99
        XCTAssertThrowsError(try DownloadCheck.file(u, expected: c).get()) { XCTAssertEqual($0 as? DownloadFailureError, .init(.incomplete(expected: 99, got: Int64(d.count)))) }
    }
    func testDecodedLength() {
        XCTAssertNil(DownloadCheck.length(wantedMs: 200_000, gotMs: 202_000))
        XCTAssertEqual(DownloadCheck.length(wantedMs: 200_000, gotMs: 29_900), .preview)
        XCTAssertEqual(DownloadCheck.length(wantedMs: 200_000, gotMs: 90_000), .preview)
        XCTAssertEqual(DownloadCheck.length(wantedMs: 200_000, gotMs: 250_000), .wrongRecording(expectedMs: 200_000, gotMs: 250_000))
        XCTAssertNil(DownloadCheck.length(wantedMs: 28_000, gotMs: 28_100), "a short song is not a preview")
        XCTAssertNotNil(DownloadCheck.length(wantedMs: nil, gotMs: 1))
    }

    // MARK: sources
    private final class Web: HTTPFetching, @unchecked Sendable {
        var pages: [(String, Any)]; private(set) var asked: [String] = []; private let lock = NSLock()
        init(_ p: [(String, Any)]) { pages = p }
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) { try answer(url) }
        private func answer(_ url: URL) throws -> (Data, Int) {
            lock.lock(); defer { lock.unlock() }
            let s = url.absoluteString; asked.append(s)
            guard let p = pages.first(where: { s.contains($0.0) }) else { return (Data("{}".utf8), 404) }
            if let code = p.1 as? Int { return (Data(), code) }
            return (try JSONSerialization.data(withJSONObject: p.1), 200)
        }
    }
    private func getter(_ w: Web, _ n: String) -> PoliteGetter { PoliteGetter(name: n, http: w, cache: nil, limiter: nil, headers: [:], retries: 0) }
    private func audiusTrack(_ id: String, _ title: String, verified: Bool = true, _ change: [String: Any] = [:]) -> [String: Any] {
        var t: [String: Any] = ["id": id, "title": title, "duration": 200, "is_downloadable": true, "is_download_gated": false, "is_stream_gated": false, "is_unlisted": false,
                                "is_delete": false, "is_available": true, "is_original_available": true, "orig_filename": "a.wav", "access": ["stream": true, "download": true],
                                "user": ["id": "u1", "name": "Ada", "is_verified": verified], "permalink": "/ada/x", "isrc": NSNull()]
        for (k, v) in change { t[k] = v }
        return t
    }
    func testAudiusTakesOnlyWhatTheArtistAllows() async throws {
        let w = Web([("/users/search", ["data": [["id": "u0", "name": "Ada", "is_verified": false], ["id": "u1", "name": "Ada", "is_verified": true], ["id": "u2", "name": "Ada Fans", "is_verified": true]]]),
                     ("/users/u1/tracks", ["data": [audiusTrack("1", "Yes"), audiusTrack("2", "No", ["is_downloadable": false]), audiusTrack("3", "Gated", ["is_download_gated": true]),
                                                    audiusTrack("4", "Hidden", ["is_unlisted": true]), audiusTrack("5", "Denied", ["access": ["download": false]]),
                                                    audiusTrack("6", "Stem", ["stem_of": ["parent_track_id": 1]]), audiusTrack("7", "Mp3", ["is_original_available": false]),
                                                    audiusTrack("8", "Upload", ["is_original_available": false, "orig_file_cid": "bafy"])]])])
        let r = try await AudiusSource(getter: getter(w, "Audius")).recordings(artist: "Ada", wanted: [])
        XCTAssertEqual(r.map(\.itemId), ["1", "7", "8"])
        XCTAssertEqual(r[0].kind, .wav); XCTAssertEqual(r[1].kind, .mp3); XCTAssertEqual(r[2].kind, .wav); XCTAssertEqual(r[0].durationMs, 200_000)
        XCTAssertEqual(r[0].url, "https://api.audius.co/v1/tracks/1/download?app_name=Seemless")
        XCTAssertFalse(w.asked.contains { $0.contains("/users/u0/") || $0.contains("/users/u2/") }, "only the verified account of that name")
    }
    private var archiveItem: [String: Any] {
        ["metadata": ["identifier": "rel1", "title": "First", "creator": "Ada", "licenseurl": "http://creativecommons.org/licenses/by-nc-sa/3.0/", "collection": ["netlabel_x", "netlabels"]],
         "files": [["name": "01 Blue Sky.flac", "source": "original", "format": "Flac", "title": "Blue Sky", "length": "200.02", "size": "1000", "crc32": "0000ff10", "track": "1"],
                   ["name": "01 Blue Sky.mp3", "source": "derivative", "original": "01 Blue Sky.flac", "format": "VBR MP3", "size": "100"],
                   ["name": "02 Red.mp3", "source": "original", "format": "VBR MP3", "length": "03:20", "size": "100"],
                   ["name": "02 Red.flac", "source": "derivative", "original": "02 Red.mp3", "format": "Flac", "size": "900", "title": "Red", "length": "200"],
                   ["name": "03 Secret.mp3", "source": "original", "private": "true", "title": "Secret"],
                   ["name": "02 Red_64kb.mp3", "source": "derivative", "original": "02 Red.mp3", "format": "64Kbps MP3"],
                   ["name": "cover.jpg", "source": "original", "format": "JPEG"]]]
    }
    func testInternetArchive() async throws {
        let docs: [[String: Any]] = [["identifier": "rel1", "title": "First", "creator": "Ada", "licenseurl": "https://creativecommons.org/licenses/by-nc-sa/3.0/", "collection": ["netlabels"]],
                                     ["identifier": "nolicence", "title": "Second", "creator": "Ada", "collection": ["netlabels"]],
                                     ["identifier": "upload", "title": "Third", "creator": "Ada", "licenseurl": "https://creativecommons.org/licenses/by/3.0/", "collection": "opensource_audio"],
                                     ["identifier": "other", "title": "First", "creator": ["Ada Two"], "licenseurl": "https://creativecommons.org/licenses/by/3.0/", "collection": ["netlabels"]],
                                     ["identifier": "stream", "title": "Fourth", "creator": "Ada", "licenseurl": "https://creativecommons.org/licenses/by/3.0/", "collection": ["netlabels", "stream_only"]]]
        let w = Web([("advancedsearch", ["response": ["docs": docs]]), ("/metadata/rel1", archiveItem)])
        let r = try await InternetArchiveSource(getter: getter(w, "Internet Archive")).recordings(artist: "Ada", wanted: [song("Blue Sky")])
        XCTAssertEqual(w.asked.count, 2, "one search, one licensed release")
        XCTAssertEqual(r.map(\.itemId), ["rel1/01 Blue Sky.flac", "rel1/01 Blue Sky.mp3", "rel1/02 Red.mp3"])
        XCTAssertEqual(r[0].url, "https://archive.org/download/rel1/01%20Blue%20Sky.flac")
        XCTAssertEqual(r[0].crc32, 0xff10); XCTAssertEqual(r[0].durationMs, 200_020); XCTAssertEqual(r[0].license, "CC BY-NC-SA 3.0")
        XCTAssertEqual(r[1].title, "Blue Sky", "a converted copy is described by its original")
        XCTAssertEqual(r[2].title, "Red"); XCTAssertEqual(r[2].durationMs, 200_000)
        XCTAssertEqual(r[0].artworkURL, "https://archive.org/download/rel1/cover.jpg")
        XCTAssertEqual(TrackMatchingService.best(song("Blue Sky"), among: r)?.kind, .flac)
    }
    func testFrontCoverIsPreferred() {
        func f(_ n: String, _ s: String = "original") -> [String: Any] { ["name": n, "source": s] }
        XCTAssertEqual(InternetArchiveSource.coverImage([f("a_back.jpg"), f("cd-label.png"), f("x.jpg"), f("a_cover.jpg"), f("a_front.jpg")]), "a_front.jpg")
        XCTAssertEqual(InternetArchiveSource.coverImage([f("a_back_cover.jpg"), f("a_cover.jpg")]), "a_cover.jpg")
        XCTAssertNil(InternetArchiveSource.coverImage([f("a_back.jpg"), f("x_thumb.jpg"), f("y.jpg", "derivative")]))
    }
    func testResolverAsksOncePerArtistAndSurvivesABrokenSource() async throws {
        let w = Web([("/users/search", 500), ("advancedsearch", ["response": ["docs": [["identifier": "rel1", "title": "First", "creator": "Ada", "licenseurl": "https://creativecommons.org/licenses/by/3.0/", "collection": ["netlabels"]]]]]), ("/metadata/rel1", archiveItem)])
        let r = AudioSourceResolver([AudiusSource(getter: getter(w, "Audius")), InternetArchiveSource(getter: getter(w, "Internet Archive"))])
        let a = try await r.candidates(for: [song("Blue Sky", "Ada feat. Ben"), song("Red"), song("Red", "ADA")])
        XCTAssertEqual(a.unreachable, ["Audius"]); XCTAssertEqual(a.candidates.count, 3)
        XCTAssertEqual(w.asked.filter { $0.contains("advancedsearch") }.count, 1)
        // only the artist's name leaves the phone
        XCTAssertFalse(w.asked.contains { $0.localizedCaseInsensitiveContains("blue") || $0.localizedCaseInsensitiveContains("red") })
        XCTAssertEqual(AudioSourceResolver.names("Ada & Ben, Cy"), ["Ada & Ben, Cy", "Ada"])
    }

    // MARK: plan
    func testPlanCountsAndDeduplicates() {
        let single = song("Blue Sky", album: "Blue Sky - Single", id: 1, albumId: 10, count: 1), album = song("Blue Sky", id: 2, albumId: 20, count: 12)
        let red = song("Red", id: 3, albumId: 20, count: 12), owned = song("Mine", id: 4, albumId: 20, count: 12), queued = song("Soon", id: 5, albumId: 20, count: 12), none = song("Nowhere", id: 6, albumId: 20, count: 12)
        var q = DownloadQueue(); q.add([.init(item: queued, status: .available(file("Soon")))])
        let t = Track(fileName: "a", title: "Mine", artist: "Ada", durationMs: 200_000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1)
        let p = DownloadPlan.make(scope: .artist, title: "Ada", songs: [single, album, red, owned, queued, none], candidates: [file("Blue Sky", size: 500), file("Red", id: "r")], owned: OwnedSongs([t]), queue: q)
        XCTAssertEqual(p.entries.map(\.status), [.duplicate, .available(file("Blue Sky", size: 500)), .available(file("Red", id: "r")), .inLibrary(t.id), .inQueue, .unavailable])
        XCTAssertEqual([p.albumCount, p.songCount, p.available.count, p.inLibrary, p.inQueue, p.duplicates, p.unavailable.count], [2, 5, 2, 1, 1, 1, 1])
        XCTAssertEqual(p.knownBytes, 500); XCTAssertEqual(p.unknownSizes, 1); XCTAssertEqual(p.estimatedBytes, 500 + 200 * 40_000)
    }
    func testLargeDiscographyIsPlannedQuickly() {
        let songs = (0..<2000).map { song("Song \($0 % 1500)", album: "Album \($0 / 12)", id: $0, albumId: $0 / 12, count: 12) }
        let lib = (0..<10_000).map { Track(fileName: "\($0)", title: "Song \($0)", artist: $0 < 500 ? "Ada" : "Other", durationMs: 200_000, format: "MP3", sampleRate: 1, channels: 2, fileSize: 1) }
        let start = Date()
        let p = DownloadPlan.make(scope: .artist, title: "Ada", songs: songs, candidates: (0..<1000).map { file("Song \($0)", id: "\($0)") }, owned: OwnedSongs(lib), queue: DownloadQueue())
        XCTAssertEqual(p.duplicates, 500); XCTAssertEqual(p.inLibrary, 500); XCTAssertEqual(p.available.count, 500); XCTAssertEqual(p.unavailable.count, 500)
        XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    }

    // MARK: queue
    private func queue(_ n: Int) -> (DownloadQueue, [UUID]) {
        var q = DownloadQueue()
        let ids = q.add((1...n).map { .init(item: song("S\($0)", id: $0), status: .available(file("S\($0)", id: "\($0)"))) })
        return (q, ids)
    }
    func testQueueOrderLimitAndDuplicates() {
        var (q, ids) = queue(4)
        XCTAssertEqual(q.next(limit: 2).map(\.id), Array(ids[0..<2]))
        q.started(ids[0]); q.started(ids[1])
        XCTAssertTrue(q.next(limit: 2).isEmpty)
        XCTAssertTrue(q.add([.init(item: song("S1", id: 1), status: .available(file("S1")))]).isEmpty, "already queued")
        q.moveUpcoming(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(q.upcoming.map(\.id), [ids[3], ids[2]]); XCTAssertEqual(q.items.map(\.id), [ids[0], ids[1], ids[3], ids[2]])
        q.importing(ids[0]); q.completed(ids[0], format: "MP3", fileSize: 5)
        XCTAssertEqual(q.next(limit: 2).map(\.id), [ids[3]])
        q.pauseAll(); XCTAssertTrue(q.next(limit: 9).isEmpty)
        q.resumeAll(); XCTAssertEqual(q.next(limit: 9).count, 3)
        q.clearCompleted(); XCTAssertNil(q[ids[0]])
    }
    func testAlbumProgress() {
        var q = DownloadQueue()
        let l = (1...3).map { n in DownloadPlan.Entry(item: song("S\(n)", id: n, albumId: 7), status: .available(file("S\(n)", id: "\(n)"))) } + [.init(item: song("Alone", id: 9, albumId: 8), status: .available(file("Alone", id: "9")))]
        let ids = q.add(l)
        q.started(ids[0]); q.completed(ids[0], format: "AAC", fileSize: 1); q.started(ids[1]); q.failed(ids[1], .gone)
        XCTAssertEqual(q.albums.map { [$0.total, $0.completed, $0.failed] }, [[3, 1, 1]])
        q.started(ids[2]); q.completed(ids[2], format: "AAC", fileSize: 1)
        XCTAssertTrue(q.albums.isEmpty, "nothing is left to do")
    }
    func testRetryRules() {
        var (q, ids) = queue(1); let id = ids[0], t0 = Date(timeIntervalSince1970: 1000)
        for wait in [5.0, 30, 120] {
            q.started(id); q.failed(id, .offline, now: t0)
            XCTAssertEqual(q[id]?.state, .waiting); XCTAssertEqual(q.nextRetry(after: t0), t0.addingTimeInterval(wait))
            XCTAssertNil(q.nextRetry(after: t0.addingTimeInterval(wait)), "due already: it waits for a free place")
            XCTAssertTrue(q.next(limit: 1, now: t0).isEmpty); XCTAssertEqual(q.next(limit: 1, now: t0.addingTimeInterval(wait)).count, 1)
        }
        q.started(id); q.failed(id, .offline, now: t0)
        XCTAssertEqual(q[id]?.state, .failed)
        q.retry(id); XCTAssertEqual(q[id]?.state, .waiting); XCTAssertEqual(q[id]?.attempts, 0)
        q.started(id); q.failed(id, .preview); XCTAssertEqual(q[id]?.state, .failed, "trying again would not help")
        q.failed(id, .offline); XCTAssertEqual(q[id]?.failure, .preview, "a late report changes nothing")
    }
    func testPauseResumeCancel() {
        var (q, ids) = queue(2)
        q.started(ids[0]); q.progress(ids[0], received: 50, total: 100, resumable: true); q.pause(ids[0])
        XCTAssertEqual(q[ids[0]]?.fraction, 0.5); XCTAssertEqual(q.active.map(\.id), [ids[0]])
        q.progress(ids[0], received: 70, total: 100); XCTAssertEqual(q[ids[0]]?.received, 50)
        q.resume(ids[0]); XCTAssertEqual(q[ids[0]]?.state, .waiting); XCTAssertEqual(q[ids[0]]?.received, 50)
        q.remove(ids[1]); XCTAssertEqual(q.items.count, 1)
    }
    func testOneSongGoesOnAfterPauseAll() {
        var (q, ids) = queue(4)
        q.started(ids[3]); q.failed(ids[3], .gone)
        q.pauseAll(); q.resume(ids[1])
        XCTAssertEqual(q.next(limit: 9).map(\.id), [ids[1]]); XCTAssertEqual(q[ids[0]]?.state, .paused, "the others stay paused")
        q.pauseAll(); q.retry(ids[3]); XCTAssertEqual(q.next(limit: 9).map(\.id), [ids[3]])
        q.pauseAll(); q.resume(ids[3]); q.pauseAll(); q.retry(ids[0]); XCTAssertTrue(q.held, "nothing failed there, so nothing starts")
        let new = q.add([.init(item: song("New", id: 99), status: .available(file("New", id: "99")))])
        XCTAssertEqual(q.next(limit: 9).map(\.id), new)
        XCTAssertTrue(q.add([.init(item: song("New", id: 99), status: .available(file("New", id: "99")))]).isEmpty)
    }
    func testRecoveryAfterTermination() throws {
        var (q, ids) = queue(5)
        q.started(ids[0]); q.started(ids[1]); q.started(ids[2]); q.importing(ids[2]); q.started(ids[3]); q.importing(ids[3]); q.pause(ids[4])
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try DownloadQueueFile.save(q, to: u)
        var r = DownloadQueueFile.load(u)
        XCTAssertEqual(r, q)
        r.recover(running: [ids[0]]) { $0 == ids[2] ? ("FLAC", 9) : nil }
        XCTAssertEqual(r.items.map(\.state), [.downloading, .waiting, .completed, .waiting, .paused])
        // the same file was being checked again when the app ended
        r.importing(ids[3]); r.recover(running: []) { _ in nil }
        XCTAssertEqual(r[ids[3]]?.state, .failed); r.retry(ids[3]); XCTAssertEqual(r[ids[3]]?.state, .waiting); XCTAssertNil(r[ids[3]]?.cutOff)
        // imported, but the app ended before the queue file said so
        var late = DownloadQueueFile.load(u)
        late.recover(running: [ids[1]]) { $0 == ids[1] ? ("MP3", 3) : nil }
        XCTAssertEqual(late[ids[1]]?.state, .completed)
        try Data("broken".utf8).write(to: u)
        XCTAssertTrue(DownloadQueueFile.load(u).items.isEmpty)
    }
    func testOneUnreadableEntryDoesNotLoseTheQueue() throws {
        let (q, _) = queue(2)
        var o = try JSONSerialization.jsonObject(with: JSONEncoder.seemless.encode(q)) as! [String: Any]
        var items = o["items"] as! [[String: Any]]; items[0]["state"] = "future"; o["items"] = items
        let r = try JSONDecoder.seemless.decode(DownloadQueue.self, from: JSONSerialization.data(withJSONObject: o))
        XCTAssertEqual(r.items, [q.items[1]])
    }

    // MARK: metadata
    func testDownloadedSongGetsCatalogueDataAndKeepsTheFilesOwn() throws {
        var t = Track(fileName: "a", title: "track01", artist: "ADA", album: nil, genre: "misc", durationMs: 1, format: "FLAC", sampleRate: 1, channels: 2, fileSize: 1)
        var i = song("Blue Sky", id: 5, albumId: 6); i.trackNumber = 3; i.discNumber = 1; i.releaseDate = "2019-05-01T07:00:00Z"
        var c = file("Blue Sky"); c.license = "CC BY 4.0"
        t.applyDownload(i, from: c)
        XCTAssertEqual([t.title, t.artist, t.album, t.albumArtist, t.genre], ["Blue Sky", "Ada", "First", "Ada", "misc"])
        XCTAssertEqual([t.trackNumber, t.discNumber, t.year], [3, 1, 2019])
        XCTAssertEqual(t.originalTags?.title, "track01"); XCTAssertEqual(t.provenance["genre"], "File"); XCTAssertEqual(t.provenance["title"], "Apple iTunes catalogue")
        XCTAssertEqual(t.catalogue?.trackId, 5); XCTAssertEqual(t.catalogue?.releaseDate, "2019-05-01T07:00:00Z"); XCTAssertEqual(t.download?.license, "CC BY 4.0")
        XCTAssertEqual(try JSONDecoder.seemless.decode(Track.self, from: JSONEncoder.seemless.encode(t)).download, t.download)
    }
    func testOriginalAndEditionDatesStayApart() throws {
        func track() -> Track { Track(fileName: "a", title: "x", durationMs: 1, format: "AAC", sampleRate: 1, channels: 2, fileSize: 1) }
        var i = song("Blue Sky"); i.releaseDate = "1973-03-01T08:00:00Z"; i.albumReleaseDate = "2011-09-26T07:00:00Z"
        var t = track(); t.applyDownload(i, from: file("Blue Sky"))
        XCTAssertEqual(t.dates, SongDates(original: "1973-03-01", release: "2011-09-26")); XCTAssertEqual(t.year, 2011)
        var k = SongCredits(source: "MusicBrainz"); k.originalDate = "1973-02-10"; k.composers = ["Ben", "Cy"]
        t = track(); t.applyDownload(i, from: file("Blue Sky"), credits: k)
        XCTAssertEqual(t.dates.original, "1973-02-10"); XCTAssertEqual(t.composer, "Ben, Cy"); XCTAssertEqual(t.provenance["originalDate"], "MusicBrainz")
        XCTAssertEqual(try JSONDecoder.seemless.decode(Track.self, from: JSONEncoder.seemless.encode(t)).catalogue?.credits, k)
        // a date after this edition cannot be its original release
        k.originalDate = "2015"; i.releaseDate = i.albumReleaseDate
        t = track(); t.applyDownload(i, from: file("Blue Sky"), credits: k)
        XCTAssertNil(t.dates.original)
    }
}
