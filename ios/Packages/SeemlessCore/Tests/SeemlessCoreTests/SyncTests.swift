import XCTest
@testable import SeemlessCore

/// Two (or three) iPhones that share a folder, without files: documents are handed over directly.
private final class Phone {
    var s = SyncState(snapshot: LibrarySnapshot())
    var ledger: SyncLedger
    var published: [String: SyncDocument] = [:]
    var report = SyncReport()
    init(_ name: String) { ledger = SyncLedger(device: name) }

    @discardableResult func sync(with others: [Phone], at t: Int64, allow: Bool = false) throws -> SyncReport {
        // through JSON, as the files would
        let docs = try others.flatMap { try $0.published.values.map { try SyncDocument.decode($0.encoded()) } }
        switch SyncEngine.sync(s, ledger: ledger, remote: docs, deviceName: ledger.device, appVersion: "1.3", now: Date(timeIntervalSince1970: TimeInterval(t)), allowDeletions: allow) {
        case .merged(let state, let l, let d, let r):
            s = state; published = d; report = r
            ledger = try JSONDecoder.seemless.decode(SyncLedger.self, from: JSONEncoder.seemless.encode(l))
            return r
        case .unexpectedDeletions(let n): throw Refused(count: n)
        }
    }
    struct Refused: Error { let count: Int }

    @discardableResult func add(_ title: String, hash: String? = nil, artist: String = "Band", album: String = "LP", size: Int64 = 1000, ms: Int64 = 200_000) -> UUID {
        var t = Track(fileName: "\(title).flac", title: title, artist: artist, album: album, durationMs: ms, format: "FLAC", sampleRate: 44_100, channels: 2, fileSize: size, addedAt: Date(timeIntervalSince1970: 1))
        t.contentHash = hash ?? "hash-\(title)"
        s.snapshot.tracks.append(t); return t.id
    }
    func id(_ title: String) -> UUID { s.snapshot.tracks.first { $0.title == title }!.id }
    func edit(_ title: String, _ change: (inout Track) -> Void) { let i = s.snapshot.tracks.firstIndex { $0.title == title }!; change(&s.snapshot.tracks[i]) }
    func titles(_ p: Playlist?) -> [String] { (p?.trackIds ?? []).map { id in s.snapshot.tracks.first { $0.id == id }?.title ?? "?" } }
    var list: Playlist? { get { s.snapshot.playlists.first } set { s.snapshot.playlists = newValue.map { [$0] } ?? [] } }
    func listen(_ title: String, at t: Int64, id: String? = nil) {
        let k = self.id(title)
        s.history.append(ListenRecord(id: id ?? "\(ledger.device)-\(t)", trackKey: TextKey.track("Band", title), title: title, artist: "Band", album: "LP", albumArtist: nil, genre: nil, startedAt: t * 1000,
                                      utcOffsetSeconds: 0, listenedMs: 200_000, durationMs: 200_000, completed: true, skipped: false, localTrackId: k))
        edit(title) { $0.playCount += 1 }
    }
}

final class SyncTests: XCTestCase {
    private func pair(_ titles: [String] = ["One", "Two", "Three", "Four"]) throws -> (Phone, Phone) {
        let a = Phone("A"), b = Phone("B")
        for t in titles { a.add(t); b.add(t) }
        return (a, b)
    }
    /// Syncs until nothing changes any more; fails when it never settles.
    private func settle(_ phones: [Phone], from t: Int64, file: StaticString = #filePath, line: UInt = #line) throws {
        var t = t
        for _ in 0..<6 {
            var busy = false
            for p in phones { let r = try p.sync(with: phones.filter { $0 !== p }, at: t); t += 1; if r.received + r.sent + r.newListens + r.newSongs > 0 { busy = true } }
            if !busy { return }
        }
        XCTFail("the iPhones never agree", file: file, line: line)
    }

    func testEverythingArrivesAndSettles() throws {
        let (a, b) = try pair()
        a.edit("One") { $0.favorite = true; $0.favoritedAt = Date(timeIntervalSince1970: 50); $0.rating = 4; $0.userLyrics = "la"; $0.userLyricsSource = .externalLrc }
        let loop = SavedLoop(trackId: a.id("Two"), startFrame: 10, endFrame: 90_000, sampleRate: 44_100, crossfadeMs: 20, correlation: 0.9, origin: .manual, createdAt: Date(timeIntervalSince1970: 9), trackTitle: "Two", trackArtist: nil)
        a.s.snapshot.loops = [loop]; a.edit("Two") { $0.selectedLoopId = loop.id }
        var p = Playlist(name: "Mix", trackIds: [a.id("Three"), a.id("One"), a.id("Three")], createdAt: Date(timeIntervalSince1970: 5)); p.details = "Notes"
        a.list = p
        a.s.snapshot.smartPlaylists = [SmartPlaylist(id: "s1", name: "Rock", matchAll: true, rules: [])]
        a.s.snapshot.followedArtists = [FollowedArtist(name: "Band", catalogueId: 7, followedAt: Date(timeIntervalSince1970: 3))]
        a.s.snapshot.favoriteAlbums = [FavoriteAlbum(key: LibraryIdentity.albumId(a.s.snapshot.tracks[0]).raw, title: "LP", artist: "Band", favoritedAt: Date(timeIntervalSince1970: 3))]
        a.s.snapshot.favoriteArtists = [FavoriteArtist(key: "band", name: "Band", favoritedAt: Date(timeIntervalSince1970: 3))]
        a.s.snapshot.rotation.excludedTrackIds = [a.id("Four")]
        a.s.snapshot.mixPreferences.excludedArtistKeys = ["x"]
        a.s.snapshot.milestones = ["songs-100": LocalDate(2026, 3, 1)]
        a.s.snapshot.settings.profileName = "Me"; a.s.snapshot.settings.theme = .ocean; a.s.snapshot.settings.shuffle = true; a.s.snapshot.settings.onlineLyrics = true
        a.s.artistInfo.profiles["band"] = ArtistProfile(key: "band", name: "Band", fetchedAt: Date(timeIntervalSince1970: 4))
        a.s.photo = "photo1"
        try settle([a, b], from: 1000)
        let o = b.s.snapshot.tracks.first { $0.title == "One" }!
        XCTAssertTrue(o.favorite); XCTAssertEqual(o.favoritedAt, Date(timeIntervalSince1970: 50)); XCTAssertEqual(o.rating, 4); XCTAssertEqual(o.userLyrics, "la"); XCTAssertEqual(o.userLyricsSource, .externalLrc)
        XCTAssertEqual(b.s.snapshot.loops.first?.trackId, b.id("Two")); XCTAssertEqual(b.s.snapshot.loops.first?.startFrame, 10)
        XCTAssertEqual(b.s.snapshot.tracks.first { $0.title == "Two" }?.selectedLoopId, loop.id)
        XCTAssertEqual(b.titles(b.list), ["Three", "One", "Three"]); XCTAssertEqual(b.list?.details, "Notes")
        XCTAssertEqual(b.s.snapshot.smartPlaylists, a.s.snapshot.smartPlaylists); XCTAssertEqual(b.s.snapshot.followedArtists, a.s.snapshot.followedArtists)
        XCTAssertEqual(b.s.snapshot.favoriteAlbums.map(\.title), ["LP"], "a favourite album arrives too")
        XCTAssertEqual(b.s.snapshot.favoriteArtists, a.s.snapshot.favoriteArtists)
        XCTAssertEqual(b.s.snapshot.rotation.excludedTrackIds, [b.id("Four")]); XCTAssertEqual(b.s.snapshot.mixPreferences.excludedArtistKeys, ["x"])
        XCTAssertEqual(b.s.snapshot.milestones, a.s.snapshot.milestones)
        XCTAssertEqual(b.s.snapshot.settings.profileName, "Me"); XCTAssertEqual(b.s.snapshot.settings.theme, .ocean)
        XCTAssertFalse(b.s.snapshot.settings.shuffle, "the player's mode is each iPhone's own"); XCTAssertFalse(b.s.snapshot.settings.onlineLyrics, "going online is allowed per iPhone")
        XCTAssertEqual(b.s.artistInfo.profiles["band"]?.name, "Band"); XCTAssertEqual(b.ledger.pending["photo"], "photo1")
        XCTAssertEqual(b.s.snapshot.tracks.count, 4, "no song twice")
        XCTAssertEqual(a.ledger.conflicts, []); XCTAssertEqual(b.ledger.conflicts, [])
    }

    func testChangesToDifferentThingsOnBothSidesAreBothKept() throws {
        let (a, b) = try pair(); try settle([a, b], from: 1000)
        a.edit("One") { $0.rating = 5 }; a.s.snapshot.settings.theme = .oled
        b.edit("One") { $0.favorite = true }; b.s.snapshot.settings.gapless = false
        try settle([a, b], from: 2000)
        for p in [a, b] {
            let t = p.s.snapshot.tracks.first { $0.title == "One" }!
            XCTAssertEqual(t.rating, 5); XCTAssertTrue(t.favorite)
            XCTAssertEqual(p.s.snapshot.settings.theme, .oled); XCTAssertFalse(p.s.snapshot.settings.gapless)
        }
        // back to the default is a change as well
        a.s.snapshot.settings.gapless = true; a.edit("One") { $0.favorite = false; $0.favoritedAt = nil }
        try settle([a, b], from: 3000)
        XCTAssertTrue(b.s.snapshot.settings.gapless); XCTAssertFalse(b.s.snapshot.tracks.first { $0.title == "One" }!.favorite)
    }

    func testTheNewerOfTwoChangesWinsOnBothAndTheUserIsTold() throws {
        let (a, b) = try pair(); a.edit("One") { $0.rating = 1 }; try settle([a, b], from: 1000)
        a.edit("One") { $0.rating = 2 }; try a.sync(with: [], at: 2000)
        b.edit("One") { $0.rating = 3 }; try b.sync(with: [], at: 2010)      // neither has seen the other's change
        try settle([a, b], from: 2020)
        XCTAssertEqual(a.s.snapshot.tracks[0].rating, 3); XCTAssertEqual(b.s.snapshot.tracks[0].rating, 3)
        XCTAssertEqual(a.ledger.conflicts.count + b.ledger.conflicts.count >= 1, true)
        XCTAssertTrue((a.ledger.conflicts + b.ledger.conflicts).allSatisfy { $0.what.contains("One") })
    }

    func testAPlaylistChangedOnBothKeepsBothSidesSongs() throws {
        let (a, b) = try pair(["One", "Two", "Three", "Four", "Five"])
        a.list = Playlist(name: "Mix", trackIds: [a.id("One"), a.id("Two"), a.id("Three")], createdAt: Date(timeIntervalSince1970: 5))
        try settle([a, b], from: 1000)
        a.list!.trackIds = [a.id("One"), a.id("Three"), a.id("Four")]        // removed Two, added Four
        b.list!.trackIds = [b.id("Three"), b.id("One"), b.id("Two"), b.id("Five")]   // moved, added Five
        try a.sync(with: [], at: 2000); try b.sync(with: [], at: 2001)
        try settle([a, b], from: 2010)
        XCTAssertEqual(Set(a.titles(a.list)), ["One", "Three", "Four", "Five"]); XCTAssertEqual(a.titles(a.list).count, 4)
        XCTAssertEqual(a.titles(a.list), b.titles(b.list), "both end with the same order")
    }

    /// Every iPhone updates a saved mix itself: the newer list counts, the two are never put together.
    func testASavedMixStaysAMixAndDoesNotGrow() throws {
        let (a, b) = try pair()
        var p = Playlist(name: "Chill Mix", trackIds: [a.id("One"), a.id("Two")]); p.mix = MixLink(id: "chill", given: p.trackIds)
        a.s.snapshot.playlists.append(p)
        try settle([a, b], from: 5_000)
        XCTAssertEqual(b.s.snapshot.playlists.first { $0.id == p.id }?.mix?.id, "chill")
        XCTAssertEqual(b.s.snapshot.playlists.first { $0.id == p.id }?.mix?.given, [b.id("One"), b.id("Two")])
        func change(_ x: Phone, _ t: String, _ at: Double) {
            let i = x.s.snapshot.playlists.firstIndex { $0.id == p.id }!
            XCTAssertTrue(x.s.snapshot.playlists[i].update(from: [x.id(t)])); x.s.snapshot.playlists[i].updatedAt = Date(timeIntervalSince1970: at)
        }
        change(a, "Three", 20); change(b, "Four", 30)
        try settle([a, b], from: 40_000)
        XCTAssertEqual(a.titles(a.s.snapshot.playlists.first { $0.id == p.id }).count, 1)
        XCTAssertEqual(a.titles(a.s.snapshot.playlists.first { $0.id == p.id }), b.titles(b.s.snapshot.playlists.first { $0.id == p.id }))
    }

    func testBothMergingAtTheSameMomentStillSettles() throws {
        let (a, b) = try pair(["One", "Two", "Three", "Four", "Five", "Six"])
        a.list = Playlist(name: "Mix", trackIds: [a.id("One")], createdAt: Date(timeIntervalSince1970: 5)); try settle([a, b], from: 1000)
        a.list!.trackIds.append(a.id("Two")); b.list!.trackIds.append(b.id("Three"))
        for round in 0..<3 {       // both read the folder before either has written
            let pa = Phone("A"), pb = Phone("B"); pa.published = a.published; pb.published = b.published
            try a.sync(with: [pb], at: 2000 + Int64(round)); try b.sync(with: [pa], at: 2000 + Int64(round))
            if round == 0 { a.list!.trackIds.append(a.id("Four")); b.list!.trackIds.append(b.id("Five")) }
        }
        try settle([a, b], from: 2100)
        XCTAssertEqual(Set(a.titles(a.list)), ["One", "Two", "Three", "Four", "Five"]); XCTAssertEqual(a.titles(a.list), b.titles(b.list))
        XCTAssertEqual(a.titles(a.list).count, 5)
    }

    func testDeletedThingsDoNotComeBackFromAnIPhoneThatWasOffline() throws {
        let (a, b) = try pair()
        a.list = Playlist(name: "Mix", trackIds: [a.id("One")], createdAt: Date(timeIntervalSince1970: 5)); try settle([a, b], from: 1000)
        a.list = nil; try a.sync(with: [b], at: 2000)
        try b.sync(with: [], at: 900_000)                 // offline for days, republishes what it has
        try settle([a, b], from: 1_000_000)
        XCTAssertNil(a.list); XCTAssertNil(b.list)
    }

    func testRemovingASongKeepsTheOthersMusicAndPlaylists() throws {
        let (a, b) = try pair()
        a.list = Playlist(name: "Mix", trackIds: [a.id("One"), a.id("Two"), a.id("Three")], createdAt: Date(timeIntervalSince1970: 5)); try settle([a, b], from: 1000)
        let gone = a.id("Two"); a.s.snapshot.tracks.removeAll { $0.id == gone }; a.list!.trackIds.removeAll { $0 == gone }
        try settle([a, b], from: 2000)
        XCTAssertEqual(b.s.snapshot.tracks.count, 4, "the music on B stays"); XCTAssertEqual(b.titles(b.list), ["One", "Two", "Three"])
        XCTAssertEqual(a.titles(a.list), ["One", "Three"]); XCTAssertEqual(a.s.snapshot.tracks.count, 3, "and does not come back on A")
        // the song is imported again on A
        a.add("Two"); try settle([a, b], from: 3000)
        XCTAssertEqual(a.s.snapshot.tracks.filter { $0.title == "Two" }.count, 1); XCTAssertEqual(b.s.snapshot.tracks.count, 4)
    }

    func testASongOnlyOneIPhoneHasIsListedWithoutMusicUntilImported() throws {
        let a = Phone("A"), b = Phone("B")
        a.add("Solo"); a.edit("Solo") { $0.favorite = true }; a.list = Playlist(name: "Mix", trackIds: [a.id("Solo")], createdAt: Date(timeIntervalSince1970: 5))
        a.edit("Solo") { $0.hasArtwork = true; $0.brokenAt = Date(timeIntervalSince1970: 9) }
        try settle([a, b], from: 1000)
        let t = try XCTUnwrap(b.s.snapshot.tracks.first)
        XCTAssertTrue(t.isPlaceholder); XCTAssertTrue(t.favorite); XCTAssertEqual(b.titles(b.list), ["Solo"])
        XCTAssertFalse(t.hasArtwork, "songs' pictures are not synchronized"); XCTAssertTrue(b.ledger.pending.isEmpty); XCTAssertFalse(t.broken, "a broken file is this iPhone's matter")
        // the file arrives: the same song, with everything known about it
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(directory: dir); store.replaceSnapshot(b.s.snapshot)
        var file = Track(fileName: "new.mp3", title: "Solo", artist: "Band", album: "LP", durationMs: 201_000, format: "MP3", sampleRate: 48_000, channels: 2, fileSize: 77); file.contentHash = "other"
        let got = try XCTUnwrap(store.attachAudio(file, isMissing: { $0.isPlaceholder }))
        XCTAssertEqual(got.id, t.id); XCTAssertEqual(got.fileName, "new.mp3"); XCTAssertTrue(got.favorite); XCTAssertEqual(got.format, "MP3"); XCTAssertEqual(store.tracks.count, 1)
        b.s.snapshot = store.snapshot
        try settle([a, b], from: 2000)
        XCTAssertEqual(a.s.snapshot.tracks.count, 1); XCTAssertEqual(a.s.snapshot.tracks[0].format, "FLAC"); XCTAssertFalse(a.s.snapshot.tracks[0].isPlaceholder)
        // a song it does not know is not attached to anything
        var other = file; other.title = "Else"; other.contentHash = "else"
        XCTAssertNil(store.attachAudio(other, isMissing: { _ in true }))
        // removed on A: the entry without music would go from B, but B has the music now
        a.s.snapshot.tracks = []; a.list = nil; try settle([a, b], from: 3000)
        XCTAssertEqual(b.s.snapshot.tracks.count, 1)
    }

    func testPicturesAnEarlierVersionSynchronizedAreForgottenWithoutDeletingThem() throws {
        let (a, b) = try pair()
        try settle([a, b], from: 500)
        let k = try XCTUnwrap(a.ledger.songKeys[a.id("One").uuidString]), n = "song/\(k)/artwork"
        a.ledger.entries[n] = .init(v: .init(5, "A"), knows: ["A": 5], digest: "x"); a.ledger.pending[a.id("One").uuidString] = "old"
        a.list = Playlist(name: "Mix", trackIds: [a.id("One")], createdAt: Date(timeIntervalSince1970: 5)); let art = UUID(); a.list!.artworkId = art; a.s.pictures[art] = "chosen"
        try settle([a, b], from: 1000)
        XCTAssertNil(a.ledger.entries[n]); XCTAssertTrue(a.ledger.pending.isEmpty)
        XCTAssertFalse(b.ledger.entries.keys.contains(n)); XCTAssertEqual(Array(b.ledger.pending.values), ["chosen"], "a playlist's own picture still travels")
    }

    func testAnUnavailableSongGoesWhenItsOnlyMusicIsDeleted() throws {
        let a = Phone("A"), b = Phone("B"); a.add("Solo"); try settle([a, b], from: 1000)
        XCTAssertEqual(b.s.snapshot.tracks.count, 1)
        a.s.snapshot.tracks = []; try settle([a, b], from: 2000)
        XCTAssertEqual(b.s.snapshot.tracks.count, 0); XCTAssertEqual(a.s.snapshot.tracks.count, 0)
    }

    func testDifferentFilesOfTheSameRecordingAreOneSong() throws {
        let a = Phone("A"), b = Phone("B")
        a.add("One", hash: "zzz", size: 5); b.add("One", hash: "aaa", size: 9, ms: 200_900); b.add("One", hash: "live", album: "Live", size: 9)
        a.edit("One") { $0.favorite = true }
        try settle([a, b], from: 1000)
        XCTAssertEqual(b.s.snapshot.tracks.count, 2); XCTAssertEqual(b.s.snapshot.tracks.filter(\.favorite).map(\.album), ["LP"])
        XCTAssertEqual(a.s.snapshot.tracks.count, 2, "the live version is another song"); XCTAssertEqual(a.s.snapshot.tracks.filter(\.isPlaceholder).map(\.album), ["Live"])
    }

    func testEditedTagsTravelFieldByFieldAndCanBeTakenBack() throws {
        let (a, b) = try pair()
        a.edit("One") { $0.originalTags = $0.tagSnapshot; $0.year = 1999; $0.libraryOnlyFields = ["year"] }
        b.edit("One") { $0.originalTags = $0.tagSnapshot; $0.genre = "Jazz"; $0.provenance["genre"] = Track.manual }
        a.edit("Two") { $0.setOriginalDate("1970-05-01") }
        try settle([a, b], from: 1000)
        for p in [a, b] {
            let t = p.s.snapshot.tracks.first { $0.title == "One" }!
            XCTAssertEqual(t.year, 1999); XCTAssertEqual(t.genre, "Jazz"); XCTAssertTrue(t.editedByUser(.year)); XCTAssertFalse(t.editedByUser(.album))
            XCTAssertEqual(p.s.snapshot.tracks.first { $0.title == "Two" }?.dates.original, "1970-05-01")
        }
        a.edit("One") { $0.year = nil; $0.libraryOnlyFields = []; $0.provenance["year"] = nil }
        try settle([a, b], from: 2000)
        XCTAssertNil(b.s.snapshot.tracks[0].year); XCTAssertFalse(b.s.snapshot.tracks[0].editedByUser(.year)); XCTAssertEqual(b.s.snapshot.tracks[0].genre, "Jazz")
    }

    func testListensAreMergedOnceAndCountsAddUp() throws {
        let (a, b) = try pair()
        a.listen("One", at: 100, id: "same"); b.listen("One", at: 100, id: "same")         // both restored from one backup
        a.listen("One", at: 200); a.listen("Two", at: 300); b.listen("One", at: 400)
        try settle([a, b], from: 1000)
        for p in [a, b] {
            XCTAssertEqual(p.s.history.map(\.startedAt), [100_000, 200_000, 300_000, 400_000])
            XCTAssertEqual(p.s.snapshot.tracks.first { $0.title == "One" }?.playCount, 3)
            XCTAssertTrue(p.s.history.allSatisfy { $0.localTrackId == p.id($0.title) })
        }
        XCTAssertEqual(a.s.history.filter { $0.device == "B" }.map(\.startedAt), [400_000])
        XCTAssertEqual(a.published.values.flatMap(\.listens).filter { $0.startedAt == 400_000 }.count, 0, "each iPhone publishes its own listens only")
        // cleared on A: gone on B, and not back from B
        a.s.history = []; a.s.snapshot.historyClearedAt = 350_000
        try settle([a, b], from: 2000)
        XCTAssertEqual(a.s.history.map(\.startedAt), [400_000]); XCTAssertEqual(b.s.history.map(\.startedAt), [400_000])
    }

    func testMilestonesKeepTheEarlierDay() throws {
        let (a, b) = try pair()
        a.s.snapshot.milestones = ["x": LocalDate(2026, 5, 1), "y": LocalDate(2026, 1, 1)]; b.s.snapshot.milestones = ["x": LocalDate(2026, 4, 1), "z": LocalDate(2026, 2, 2)]
        try settle([a, b], from: 1000)
        for p in [a, b] { XCTAssertEqual(p.s.snapshot.milestones, ["x": LocalDate(2026, 4, 1), "y": LocalDate(2026, 1, 1), "z": LocalDate(2026, 2, 2)]) }
    }

    func testAnEmptiedLibraryDoesNotEmptyTheOtherWithoutAsking() throws {
        let (a, b) = try pair()
        for i in 0..<12 { a.s.snapshot.playlists.append(Playlist(name: "P\(i)", trackIds: [a.id("One")], createdAt: Date(timeIntervalSince1970: 5))) }
        try settle([a, b], from: 1000)
        XCTAssertEqual(b.s.snapshot.playlists.count, 12)
        a.s.snapshot = LibrarySnapshot()
        XCTAssertThrowsError(try a.sync(with: [b], at: 2000)) { XCTAssertEqual(($0 as? Phone.Refused)?.count, 12) }
        XCTAssertEqual(a.published.values.flatMap(\.entries).filter { $0.value.deleted == true && $0.key.hasPrefix("playlist/") }.count, 0, "nothing was published")
        // "bring everything back"
        a.ledger = SyncEngine.forgetting(a.ledger); try settle([a, b], from: 2100)
        XCTAssertEqual(a.s.snapshot.playlists.count, 12); XCTAssertEqual(b.s.snapshot.playlists.count, 12)
        // or: it was meant
        a.s.snapshot.playlists = []; try a.sync(with: [b], at: 3000, allow: true); try settle([a, b], from: 3100)
        XCTAssertEqual(b.s.snapshot.playlists.count, 0)
    }

    func testAReinstalledIPhoneGetsItsThingsBackAndThreeAgree() throws {
        let (a, b) = try pair()
        a.list = Playlist(name: "Mix", trackIds: [a.id("One")], createdAt: Date(timeIntervalSince1970: 5)); a.listen("One", at: 100)
        try settle([a, b], from: 1000)
        let new = Phone("C")            // a reinstalled A: another device id, nothing in it; A's old files are still in the folder
        try settle([new, b, a], from: 2000)
        XCTAssertEqual(new.titles(new.list), ["One"]); XCTAssertEqual(new.s.history.count, 1); XCTAssertEqual(b.s.history.count, 1); XCTAssertEqual(new.s.snapshot.tracks.filter(\.isPlaceholder).count, 4)
    }

    func testAWrongClockDoesNotLoseChanges() throws {
        let (a, b) = try pair(); a.edit("One") { $0.rating = 1 }; try settle([a, b], from: 5_000_000)   // both clocks were ahead
        b.edit("One") { $0.rating = 2 }; try settle([b, a], from: 1000)                                   // now right again
        XCTAssertEqual(a.s.snapshot.tracks[0].rating, 2)
    }

    func testFilesFromNewerVersionsAreRefusedAndUnknownNamesAreLeftAlone() throws {
        var d = SyncDocument(device: "B", deviceName: "B", appVersion: "9"); d.version = 9
        XCTAssertThrowsError(try SyncDocument.decode(d.encoded())) { XCTAssertTrue($0.localizedDescription.contains("newer")) }
        XCTAssertThrowsError(try SyncDocument.decode(Data("{".utf8)))
        let a = Phone("A"); a.add("One"); let b = Phone("B"); d.version = 1
        d.entries["hologram/1"] = SyncEntry(v: .init(5, "B"), knows: ["B": 5], deleted: nil, value: "1"); b.published = ["x": d]
        try a.sync(with: [b], at: 1000)
        XCTAssertNil(a.ledger.entries["hologram/1"]); XCTAssertEqual(a.s.snapshot.tracks.count, 1)
    }

    func testALargeLibrarySyncsQuickly() throws {
        let a = Phone("A"), b = Phone("B")
        for i in 0..<3000 { a.add("Song \(i)", artist: "Artist \(i % 200)"); if i % 3 != 0 { b.add("Song \(i)", artist: "Artist \(i % 200)") } }
        for i in 0..<100 { a.s.snapshot.playlists.append(Playlist(name: "P\(i)", trackIds: a.s.snapshot.tracks[(i * 10)..<(i * 10 + 30)].map(\.id), createdAt: Date(timeIntervalSince1970: 5))) }
        let start = Date()
        try settle([a, b], from: 1000)
        XCTAssertEqual(b.s.snapshot.tracks.count, 3000); XCTAssertEqual(b.s.snapshot.playlists.count, 100)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
        print("sync of 3000 songs:", Date().timeIntervalSince(start), "s for all rounds")
    }
}
