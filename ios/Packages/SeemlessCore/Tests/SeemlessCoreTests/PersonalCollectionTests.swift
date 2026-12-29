import XCTest
@testable import SeemlessCore

private let dayMs: Int64 = 86_400_000

private func song(_ i: Int, artist: String, album: String, plays: Int = 0, favorite: Bool = false, added: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> Track {
    var t = Track(fileName: "\(i).mp3", title: "Song \(i)", artist: artist, album: album, albumArtist: artist, durationMs: 200_000, format: "MP3",
                  sampleRate: 44_100, channels: 2, fileSize: 1_000, addedAt: added)
    t.playCount = plays; t.favorite = favorite
    return t
}

private func listen(_ t: Track, at ms: Int64, heard: Int64 = 200_000, skipped: Bool = false, pass: Int = 0, id: String = UUID().uuidString) -> ListenRecord {
    ListenRecord(id: id, trackKey: TextKey.track(t.artist, t.title), title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre,
                 startedAt: ms, utcOffsetSeconds: 0, listenedMs: heard, durationMs: t.durationMs, completed: heard >= 180_000, skipped: skipped,
                 localTrackId: t.id, loopPass: pass)
}

final class RotationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }
    private var today: LocalDate { .of(epochMs: nowMs, offsetSeconds: 0) }

    /// 30 artists with 2 albums of 6 songs.
    private lazy var library: [Track] = (0..<360).map { i in song(i, artist: "Artist \(i / 12)", album: "Album \(i / 6)") }
    private func input(_ tracks: [Track], _ h: [ListenRecord], plusDays d: Int = 0, prefs: ForYouPreferences = .init(), available: Set<UUID>? = nil) -> Rotation.Input {
        .init(tracks: tracks, history: h, preferences: prefs, available: available ?? Set(tracks.map(\.id)), now: now.addingTimeInterval(Double(d) * 86_400), today: today.plusDays(d))
    }
    /// Artist 0 to 14: every song played in the last days, artist 0 far more often.
    private func history() -> [ListenRecord] {
        var h: [ListenRecord] = []
        for i in 0..<180 { for k in 0..<(i < 12 ? 8 : 2) { h.append(listen(library[i], at: nowMs - Int64(k + 1) * dayMs - Int64(i) * 300_000)) } }
        return h
    }

    func testFollowsListeningWithDiversity() {
        let s = Rotation.update(.init(), input(library, history()))
        XCTAssertEqual(s.trackIds.count, Rotation.size)
        XCTAssertEqual(Set(s.trackIds).count, Rotation.size, "no song twice")
        let byId = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        let ts = s.trackIds.map { byId[$0]! }
        XCTAssertLessThanOrEqual(Dictionary(grouping: ts, by: { $0.artist! }).values.map(\.count).max()!, 3)
        XCTAssertLessThanOrEqual(Dictionary(grouping: ts, by: { $0.album! }).values.map(\.count).max()!, 2)
        XCTAssertTrue(ts.allSatisfy { Int($0.artist!.dropFirst(7))! < 15 }, "only artists that are heard, as nobody named others")
        XCTAssertFalse(zip(ts, ts.dropFirst()).contains { $0.artist == $1.artist }, "no artist twice in a row")
        XCTAssertEqual(s, Rotation.update(.init(), input(library, history().reversed())), "the same listening gives the same Rotation")
    }

    func testChangesGraduallyAndNoSongStaysForEver() {
        var h = history()
        var s = Rotation.update(.init(), input(library, h))
        let start = Set(s.trackIds)
        // two days later the user is into artists 20 to 24
        for i in 240..<300 { for k in 0..<4 { h.append(listen(library[i], at: nowMs + 2 * dayMs - Int64(i + 60 * k) * 200_000)) } }
        s = Rotation.update(s, input(library, h, plusDays: 2))
        let kept = start.intersection(s.trackIds).count
        XCTAssertGreaterThanOrEqual(kept, Rotation.size * 2 / 3 - 1); XCTAssertLessThan(kept, Rotation.size)
        XCTAssertTrue(s.trackIds.contains { id in library[240..<300].contains { $0.id == id } }, "what is new comes in")
        for d in 3...30 where d % 3 == 0 { s = Rotation.update(s, input(library, h, plusDays: d)) }
        XCTAssertTrue(s.enteredOn.values.allSatisfy { today.epochDay + 30 - $0 < Rotation.longestStay + 3 })
    }

    func testRespectsChoicesAndMissingFiles() {
        var tracks = library
        tracks[0].disliked = true
        var state = RotationState(); state.excludedTrackIds = [tracks[1].id]
        var prefs = ForYouPreferences(); prefs.excludedTrackIds = [tracks[2].id]; prefs.excludedArtistKeys = [PrimaryArtist.key("Artist 1")]
        let missing = Set(tracks[24..<36].map(\.id))
        let s = Rotation.update(state, input(tracks, history(), prefs: prefs, available: Set(tracks.map(\.id)).subtracting(missing)))
        let banned = missing.union(tracks[0...2].map(\.id)).union(tracks[12..<24].map(\.id))
        XCTAssertTrue(banned.isDisjoint(with: s.trackIds)); XCTAssertFalse(s.trackIds.isEmpty)
        // a dislike after the update takes effect at once, without a new Rotation
        let id = s.trackIds[0]
        let shown = Rotation.current(s, tracks: { x in tracks.first { $0.id == x }.map { var t = $0; if x == id { t.disliked = true }; return t } }, preferences: prefs, artistKey: { PrimaryArtist.key($0.artist ?? "") })
        XCTAssertEqual(shown.map(\.id), Array(s.trackIds.dropFirst()))
    }

    /// The user's rule: only artist, genre and tempo. Plays, skips and favourites change nothing.
    func testPlaysSkipsAndFavouritesDoNotCount() {
        var other = library; for i in other.indices { other[i].favorite = i % 2 == 0 }
        let h = history()
        let a = Rotation.update(.init(), input(library, h))
        XCTAssertEqual(a.trackIds, Rotation.update(.init(), input(other, h)).trackIds, "favourites")
        var skips = h
        for k in 0..<6 { skips.append(listen(library[60], at: nowMs - Int64(k) * 3_600_000, heard: 4_000, skipped: true)) }
        XCTAssertEqual(a.trackIds, Rotation.update(.init(), input(library, skips)).trackIds, "skips")
    }

    func testTempoDecidesBetweenSongsOfTheSameArtists() {
        var i = input(library, history())
        // everything heard runs at 120, odd songs are far from it, every fourth is half time of it
        for (n, t) in library.enumerated() { i.tempo[t.id] = n % 2 == 1 ? 97 : n % 4 == 0 ? 60 : 121 }
        var heard: [ListenRecord] = []
        for n in stride(from: 0, to: 180, by: 2) { heard.append(listen(library[n], at: nowMs - Int64(n + 1) * 600_000)) }
        i.history = heard
        let s = Rotation.update(.init(), i), odd = Set(library.enumerated().filter { $0.offset % 2 == 1 }.map(\.element.id))
        XCTAssertEqual(s.trackIds.count, Rotation.size); XCTAssertTrue(odd.isDisjoint(with: s.trackIds))
        XCTAssertEqual(Rotation.tempoFit(140, 70), 1, accuracy: 1e-9); XCTAssertLessThan(Rotation.tempoFit(100, 115), 0.2)
    }

    private func catalogue(_ artist: String, _ n: Int, genre: String? = nil, id: Int) -> [Rotation.Candidate] {
        (0..<n).map { k in
            var c = CatalogueItem(kind: .track, name: "\(artist) tune \(k)")
            c.artist = artist; c.album = "\(artist) record \(k)"; c.trackId = id + k; c.genre = genre; c.durationMs = 180_000
            return .init(item: c, bpm: 120)
        }
    }

    func testHalfIsMissingFromSimilarArtistsAndIsTracked() throws {
        var i = input(library, history())
        i.similar = Dictionary(uniqueKeysWithValues: (0..<15).map { (PrimaryArtist.key("Artist \($0)"), [PrimaryArtist.key("Near \($0)")]) })
        i.catalogue = (0..<15).flatMap { catalogue("Near \($0)", 4, id: 1000 + $0 * 10) } + catalogue("Stranger", 9, id: 9000)
        var s = Rotation.update(.init(), i)
        XCTAssertEqual(s.missing.count, Rotation.missingSize); XCTAssertEqual(s.trackIds.count, Rotation.size - Rotation.missingSize)
        XCTAssertFalse(s.missing.contains { $0.item.artist == "Stranger" }, "nobody named them as similar")
        XCTAssertLessThanOrEqual(Dictionary(grouping: s.missing, by: { $0.item.artist! }).values.map(\.count).max()!, 2)
        XCTAssertTrue(s.missing.allSatisfy { $0.reason.hasPrefix("Similar to Artist") })
        XCTAssertEqual(try JSONDecoder.seemless.decode(RotationState.self, from: JSONEncoder.seemless.encode(s)), s)
        // spread between the songs that play, the first of which starts
        let byId = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        var shown = Rotation.entries(s, songs: s.trackIds.map { byId[$0]! }, find: { _ in nil })
        XCTAssertEqual(shown.count, Rotation.size)
        if case .missing = shown[0] { XCTFail("starts with a song that plays") }
        let kinds = shown.map { if case .missing = $0 { return true }; return false }
        XCTAssertFalse(kinds.indices.dropFirst(3).contains { kinds[$0] && kinds[$0 - 1] && kinds[$0 - 2] })
        XCTAssertEqual(s.wanted.count, Rotation.missingSize); XCTAssertTrue(s.wanted.allSatisfy { $0.foundOn == nil })

        // one of them is imported: it plays in its place at once, and is ticked off with the next update
        let m = s.missing[3].item
        let got = Track(fileName: "x.mp3", title: m.name, artist: m.artist, album: m.album, durationMs: 180_500, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1)
        shown = Rotation.entries(s, songs: s.trackIds.map { byId[$0]! }, find: { $0.id == m.id ? got : nil })
        XCTAssertTrue(shown.contains(.song(got))); XCTAssertEqual(shown.count, Rotation.size)
        s.refused = [s.missing[0].id]
        let refused = s.missing[0].id
        i.tracks.append(got); i.available.insert(got.id); i.catalogue = []
        let t = Rotation.update(s, i)
        XCTAssertNotNil(t.wanted.first { $0.id == m.id }?.foundOn); XCTAssertFalse(t.missing.contains { $0.id == m.id || $0.id == refused })
        XCTAssertGreaterThan(t.missing.count, 10, "without the catalogue the others stay")
    }

    func testArtistsToAskAreNeighboursInTurn() {
        var i = input(library, history())
        i.similar = [PrimaryArtist.key("Artist 0"): Set((0..<30).map { "n\($0)" }), PrimaryArtist.key("Artist 3"): ["m1", "artist 5"]]
        let a = Rotation.artistsToAsk(i, state: .init())
        XCTAssertEqual(a.similar.count, 14); XCTAssertTrue(a.similar.contains("m1")); XCTAssertFalse(a.similar.contains("artist 5"), "heard already")
        XCTAssertEqual(a.heard.first, PrimaryArtist.key("Artist 0"))
    }

    func testUpdatedOnlyWhenThereIsSomethingNew() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        var s = RotationState()
        XCTAssertTrue(Rotation.isDue(s, listens: 0, now: now, calendar: utc))
        s.trackIds = [UUID()]; s.updatedAt = now; s.listensSeen = 100
        XCTAssertFalse(Rotation.isDue(s, listens: 110, now: now.addingTimeInterval(60), calendar: utc), "not at every look")
        XCTAssertTrue(Rotation.isDue(s, listens: 125, now: now.addingTimeInterval(60), calendar: utc))
        XCTAssertFalse(Rotation.isDue(s, listens: 101, now: now.addingTimeInterval(86_400), calendar: utc))
        XCTAssertTrue(Rotation.isDue(s, listens: 105, now: now.addingTimeInterval(86_400), calendar: utc))
        XCTAssertTrue(Rotation.isDue(s, listens: 100, now: now.addingTimeInterval(8 * 86_400), calendar: utc))
    }

    func testTooLittleListeningGivesNoRotationAndStateSurvivesSaving() throws {
        XCTAssertTrue(Rotation.update(.init(), input(library, [])).trackIds.isEmpty)
        let s = Rotation.update(.init(), input(library, history()))
        XCTAssertEqual(try JSONDecoder.seemless.decode(RotationState.self, from: JSONEncoder.seemless.encode(s)), s)
    }
}

final class ReplayTests: XCTestCase {
    private let songs = (0..<40).map { song($0, artist: "Artist \($0 / 4)", album: "Album \($0 / 4)") }
    private func ms(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Int64 { Int64(LocalDate(y, m, d).epochDay) * dayMs + Int64(hour) * 3_600_000 }

    func testMonthsAndYearFromGenuineListens() {
        var h: [ListenRecord] = []
        for d in 1...10 { h.append(listen(songs[0], at: ms(2026, 3, d))) }                                   // ten different days
        for k in 0..<12 { h.append(listen(songs[1], at: ms(2026, 3, 20) + Int64(k) * 200_000)) }              // on repeat one evening
        for k in 0..<50 { h.append(listen(songs[2], at: ms(2026, 3, 21) + Int64(k) * 10_000, heard: 5_000, skipped: true)) }
        for k in 0..<50 { h.append(listen(songs[3], at: ms(2026, 3, 22) + Int64(k) * 200_000, pass: k)) }     // a loop left running
        h += h                                                                                               // the same listens twice
        for i in 4..<14 { h.append(listen(songs[i], at: ms(2026, 4, i))) }
        let all = Replays.all(h, today: LocalDate(2026, 5, 2))
        XCTAssertEqual(all.map(\.id), ["2026", "2026-04", "2026-03"]); XCTAssertEqual(all.map(\.title), ["Replay 2026", "April 2026", "March 2026"])
        XCTAssertEqual(all.map(\.finished), [false, true, true])
        let march = all[2]
        XCTAssertEqual(march.songs.map(\.title), ["Song 0", "Song 1", "Song 3"], "returning to a song counts more than repeating it, skips do not count")
        XCTAssertEqual(march.songs.map(\.plays), [10, 12, 1]); XCTAssertEqual(march.songs.map(\.sessions), [10, 1, 1])
        XCTAssertEqual(march.plays, 23); XCTAssertEqual(march.differentSongs, 3); XCTAssertEqual(march.activeDays, 13)
        XCTAssertEqual(march.topArtists.first?.label, "Artist 0"); XCTAssertEqual(march.topArtists.first?.plays, 23)
        XCTAssertEqual(march.topAlbums.first?.label, "Album 0"); XCTAssertEqual(march.topAlbums.first?.sub, "Artist 0")
    }

    func testFinishedReplayStaysAsItWas() {
        let h = (0..<12).map { listen(songs[$0], at: ms(2026, 1, $0 + 1), id: "\($0)") }
        let first = Replays.all(h, today: LocalDate(2026, 2, 1))
        let kept = Replays.finished(first)
        XCTAssertEqual(Set(kept.keys), ["2026-01"])
        var renamed = h; for i in renamed.indices { renamed[i].title = "Renamed"; renamed[i].localTrackId = nil }
        XCTAssertEqual(Replays.all(renamed, today: LocalDate(2026, 3, 1), stored: kept).first { $0.id == "2026-01" }, kept["2026-01"])
        XCTAssertEqual(Replays.all([], today: LocalDate(2027, 3, 1), stored: kept).map(\.id), ["2026-01"], "older ones are not lost")
        // listens from the other iPhone for that month are taken in
        let more = h + (0..<5).map { listen(songs[20], at: ms(2026, 1, 20 + $0), id: "other\($0)") }
        XCTAssertEqual(Replays.all(more, today: LocalDate(2026, 3, 1), stored: kept).first { $0.id == "2026-01" }?.songs.first?.title, "Song 20")
    }

    func testTooLittleListeningAndLibraryLookup() {
        XCTAssertTrue(Replays.all((0..<2).map { listen(songs[$0], at: ms(2026, 1, 1)) }, today: LocalDate(2026, 2, 1)).isEmpty)
        let h = (0..<5).map { listen(songs[$0], at: ms(2026, 1, $0 + 1)) }
        let r = Replays.all(h, today: LocalDate(2026, 1, 9))[0]
        // song 1 was deleted and imported again, song 2 is gone
        var again = songs[1]; again.id = UUID()
        let here = [songs[0], again, songs[3], songs[4]]
        let found = Replays.tracks(r, byId: { id in here.first { $0.id == id } }, byKey: Dictionary(uniqueKeysWithValues: here.map { (TextKey.track($0.artist, $0.title), $0.id) }))
        XCTAssertEqual(Set(found.compactMap { $0.track?.id }), Set(here.map(\.id))); XCTAssertEqual(found.filter { $0.track == nil }.map(\.song.title), ["Song 2"])
    }
}

final class MilestoneTests: XCTestCase {
    private let base = Int64(LocalDate(2025, 1, 1).epochDay) * dayMs
    private func state(_ id: String, _ s: [MilestoneState]) -> MilestoneState { s.first { $0.id == id }! }

    func testIdsAreUniqueAndGoalsGetHarder() {
        XCTAssertEqual(Set(Milestones.all.map(\.id)).count, Milestones.all.count)
        XCTAssertTrue(Set(Milestones.earlier.keys).isDisjoint(with: Milestones.all.map(\.id)))
        for s in MilestoneSeries.allCases { XCTAssertEqual(s.targets, s.targets.sorted(), s.rawValue) }
        XCTAssertEqual(Milestones.all.first { $0.id == "trk-10000" }?.label, "10,000 Songs"); XCTAssertEqual(Milestones.all.first { $0.id == "full-1" }?.label, "1 Full Album")
        // every achievement of the earlier version is still known by name
        for id in ["min-2500", "min-5000", "art-100", "alb-25", "lib-1000", "loop-1", "rec-year", "streak-7", "pass-1000"] { XCTAssertNotNil(Milestones.title(id), id) }
    }

    func testALargeLibraryAloneEarnsNothing() {
        let albums = MilestoneInputs.albums((0..<12_000).map { song($0, artist: "A\($0 / 12)", album: "B\($0 / 12)") })
        XCTAssertTrue(Milestones.evaluate(.init(records: [], libraryAlbums: albums), stored: [:]).allSatisfy { !$0.reached && $0.progress == 0 })
    }

    func testCountsGenuineListensOnce() {
        let ts = (0..<300).map { song($0, artist: "Artist \($0 / 3)", album: "Album \($0 / 3)") }
        var h = ts.enumerated().map { listen($1, at: base + Int64($0) * dayMs / 10) }
        h += h                                                                                // duplicates
        h += ts.map { listen($0, at: base, heard: 3_000, skipped: true) }                       // skips
        h += (1...500).map { listen(ts[0], at: base + Int64($0) * 1000, pass: $0) }             // a loop
        let s = Milestones.evaluate(.init(records: h), stored: [:])
        XCTAssertEqual(state("trk-250", s).progress, 300); XCTAssertEqual(state("trk-250", s).reachedOn, LocalDate(2025, 1, 25)); XCTAssertFalse(state("trk-500", s).reached)
        XCTAssertEqual(state("play-1000", s).progress, 300); XCTAssertEqual(state("min-2500", s).progress, 1_015, "loops add no minutes")
        XCTAssertEqual(state("art-100", s).reachedOn, LocalDate(2025, 1, 30)); XCTAssertEqual(state("albx-100", s).progress, 100)
        XCTAssertEqual(state("pass-1000", s).progress, 500); XCTAssertEqual(state("streak-30", s).reachedOn, LocalDate(2025, 1, 30))
    }

    func testAlbumsAndLoyalArtists() {
        let album = (0..<5).map { song($0, artist: "One", album: "Whole") }, other = (5..<11).map { song($0, artist: "Two", album: "Part") }
        var h = album.enumerated().map { listen($1, at: base + Int64($0) * dayMs) } + other.prefix(5).map { listen($0, at: base) }
        let albums = MilestoneInputs.albums(album + other)
        var s = Milestones.evaluate(.init(records: h, libraryAlbums: albums), stored: [:])
        XCTAssertEqual(state("full-1", s).reachedOn, LocalDate(2025, 1, 5), "the day the last song was heard"); XCTAssertEqual(state("full-10", s).progress, 1)
        XCTAssertEqual(state("loyal-5", s).progress, 0)
        h.append(listen(album[0], at: base + 40 * dayMs)); h.append(listen(album[0], at: base + 70 * dayMs))
        s = Milestones.evaluate(.init(records: h, libraryAlbums: albums), stored: [:])
        XCTAssertEqual(state("loyal-5", s).progress, 1)
    }

    func testEarnedMilestonesStay() {
        let stored = ["art-100": LocalDate(2024, 5, 5), "lib-5000": LocalDate(2024, 1, 1), "day-7": LocalDate(2024, 2, 2)]
        let s = Milestones.evaluate(.init(records: []), stored: stored)
        XCTAssertEqual(state("art-100", s).reachedOn, LocalDate(2024, 5, 5)); XCTAssertTrue(Milestones.newlyReached(s, stored: stored).isEmpty)
        XCTAssertEqual(Milestones.earlier(stored).map(\.title), ["A Week of Music", "Archive"])
        XCTAssertEqual(Milestones.featured(s).first?.id, "art-100")
        XCTAssertEqual(Set(Milestones.next(s).map(\.milestone.series)).count, MilestoneSeries.allCases.count)
    }

    func testOldLibraryDocumentKeepsItsAchievements() throws {
        let old = Data(#"{"schemaVersion":4,"achievements":{"min-2500":"2025-03-01"},"settings":{},"playlists":[{"id":"6F1C1F0E-0000-4000-8000-000000000001","name":"P","trackIds":[],"createdAt":"2025-01-01T00:00:00Z","updatedAt":"2025-01-01T00:00:00Z"}]}"#.utf8)
        let s = try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: old)
        XCTAssertEqual(s.milestones, ["min-2500": LocalDate(2025, 3, 1)]); XCTAssertNil(s.playlists[0].artworkId); XCTAssertEqual(s.rotation, RotationState())
        XCTAssertEqual(try JSONDecoder.seemless.decode(LibrarySnapshot.self, from: JSONEncoder.seemless.encode(s)), s)
    }
}

final class GenreTests: XCTestCase {
    private func g(_ s: String) -> Genre { GenreTaxonomy.genre(s)! }

    func testSpellingsOfOneGenreAreTheSame() {
        for s in ["Dark Ambient", "dark-ambient", "DARK AMBIENT ", "Ambient/Dark"] { XCTAssertEqual(g(s).name, "Dark Ambient", s) }
        for s in ["Hip-Hop/Rap", "Rap", "hip hop", "HipHop", "Rap & Hip-Hop"] { XCTAssertEqual(g(s).name, "Hip-Hop", s) }
        XCTAssertEqual(g("R&B/Soul").name, "R&B"); XCTAssertEqual(g("Drum'n'Bass").name, "Drum & Bass"); XCTAssertEqual(g("Lo-fi").name, "Lo-Fi")
        XCTAssertEqual(g("Norwegian Black Metal").family, .metal, "an unknown name that ends in a known one")
        XCTAssertNil(GenreTaxonomy.genre("Music")); XCTAssertNil(GenreTaxonomy.genre(" ")); XCTAssertNil(GenreTaxonomy.genre("Unknown"))
        let own = g("Zeuhl"); XCTAssertEqual(own.name, "Zeuhl"); XCTAssertEqual(own.family, .other)
        XCTAssertEqual(GenreTaxonomy.genre(id: own.id), own)
    }

    func testAmbientGoesWithItsNeighboursOnly() {
        for s in ["Dark Ambient", "Drone", "Ambient Electronic", "New Age"] { XCTAssertEqual(GenreTaxonomy.relation(g("Ambient"), g(s)), .related, s) }
        for s in ["Rap", "Metal", "Dance", "House", "Techno", "Pop", "Trap", "Rock", "Black Metal", "Electronic"] {
            XCTAssertEqual(GenreTaxonomy.relation(g("Ambient"), g(s)), .unrelated, s)
            XCTAssertEqual(GenreTaxonomy.compatibility(g(s), g("Ambient")), 0, s)
        }
        XCTAssertEqual(GenreTaxonomy.relation(g("Ambient"), g("ambient")), .same)
        XCTAssertGreaterThan(GenreTaxonomy.compatibility(g("Ambient"), g("Drone")), GenreTaxonomy.compatibility(g("Ambient"), g("Post-Rock")))
        XCTAssertEqual(GenreTaxonomy.relation(g("Zeuhl"), g("Gnawa")), .unrelated, "unknown genres match only themselves")
    }

    func testTheSongsOwnGenreDecides() {
        let a = g("Ambient")
        XCTAssertEqual(GenreProfile(own: ["Rap"], around: ["Ambient"])!.fit(a).relation, .unrelated, "a rap song on an ambient artist's album stays rap")
        XCTAssertEqual(GenreProfile(own: ["Electronic"], around: ["Dark Ambient"])!.fit(a).relation, .related, "a broad tag lets the artist's genre speak")
        XCTAssertEqual(GenreProfile(own: ["Electronic"], around: ["Techno"])!.fit(a).relation, .unrelated)
        XCTAssertEqual(GenreProfile(own: ["Electronic", "Ambient"])!.primary, a, "the exact one of two tags is the primary genre")
        XCTAssertEqual(GenreProfile(own: [], around: ["Drone"])!.fit(a).relation, .related)
        XCTAssertNil(GenreProfile(own: ["Music"]))
    }
}

final class RotationGenreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }
    private func make(_ range: Range<Int>, _ genre: String?, artist: String) -> [Track] {
        range.map { i in var t = song(i, artist: "\(artist) \(i / 8)", album: "\(artist) album \(i / 4)", plays: 1); t.genre = genre; return t }
    }
    private func input(_ tracks: [Track], _ h: [ListenRecord], plusDays d: Int = 0) -> Rotation.Input {
        .init(tracks: tracks, history: h, available: Set(tracks.map(\.id)), now: now.addingTimeInterval(Double(d) * 86_400), today: LocalDate.of(epochMs: nowMs, offsetSeconds: 0).plusDays(d))
    }
    private func played(_ ts: [Track], times: Int, daysAgo: Int = 1) -> [ListenRecord] {
        ts.enumerated().flatMap { i, t in (0..<times).map { k in listen(t, at: nowMs - Int64(daysAgo + k) * dayMs - Int64(i) * 250_000) } }
    }

    func testOtherGenresNeverGetIn() {
        let ambient = make(0..<24, "Ambient", artist: "A"), dark = make(100..<116, "Dark Ambient", artist: "D")
        let rap = make(200..<260, "Hip-Hop/Rap", artist: "R"), metal = make(300..<330, "Metal", artist: "M"), untagged = make(400..<410, nil, artist: "U")
        var all = ambient + dark + rap + metal + untagged
        // loved and much played, still another genre
        for i in all.indices where all[i].genre == "Metal" { all[i].favorite = true }
        let s = Rotation.update(.init(), input(all, played(ambient, times: 6) + played(Array(rap.prefix(20)), times: 1)))
        XCTAssertEqual(s.direction, "ambient")
        let fits = Set((ambient + dark).map(\.id))
        XCTAssertFalse(s.trackIds.isEmpty); XCTAssertTrue(Set(s.trackIds).isSubset(of: fits))
        XCTAssertTrue(s.trackIds.contains { id in dark.contains { $0.id == id } }, "close neighbours belong")
        XCTAssertEqual(s.fitting, 40)
    }

    func testShortRatherThanMixedAndSaysSo() {
        let ambient = make(0..<9, "Ambient", artist: "A"), rap = make(200..<280, "Rap", artist: "R")
        let s = Rotation.update(.init(), input(ambient + rap, played(ambient, times: 9)))
        XCTAssertEqual(s.direction, "ambient"); XCTAssertTrue(Set(s.trackIds).isSubset(of: Set(ambient.map(\.id))))
        XCTAssertLessThanOrEqual(s.trackIds.count, 9)
        XCTAssertTrue(Rotation.explanation(s)!.contains("9 songs in your library fit Ambient"))
    }

    func testDirectionIsStable() {
        let ambient = make(0..<48, "Ambient", artist: "A"), rap = make(200..<260, "Rap", artist: "R")
        let all = ambient + rap
        var h = played(ambient, times: 3)
        var s = Rotation.update(.init(), input(all, h))
        XCTAssertEqual(s.direction, "ambient")
        // a few songs of something else change nothing
        h += played(Array(rap.prefix(10)), times: 1, daysAgo: 0)
        s = Rotation.update(s, input(all, h)); XCTAssertEqual(s.direction, "ambient")
        // three weeks later nearly everything heard is rap
        for i in 0..<30 { h.append(listen(rap[i], at: nowMs + 20 * dayMs - Int64(i) * 300_000)) }
        s = Rotation.update(s, input(all, h, plusDays: 21))
        XCTAssertEqual(s.direction, "hip hop"); XCTAssertTrue(Set(s.trackIds).isSubset(of: Set(rap.map(\.id))), "and no ambient song is left over")
    }

    func testTheUsersChoiceStays() {
        let ambient = make(0..<48, "Ambient", artist: "A"), rap = make(200..<260, "Rap", artist: "R"), all = ambient + rap
        var s = RotationState(); s.direction = "ambient"; s.directionChosen = true
        let h = played(rap, times: 5)
        s = Rotation.update(s, input(all, h)); XCTAssertEqual(s.direction, "ambient")
        XCTAssertTrue(Set(s.trackIds).isSubset(of: Set(ambient.map(\.id))))
        // back to automatic: too much rap to stay with ambient
        s.directionChosen = false
        XCTAssertEqual(Rotation.update(s, input(all, h)).direction, "hip hop")
        XCTAssertEqual(Rotation.directions(tracks: all).map(\.genre.name), ["Hip-Hop", "Ambient"])
    }

    func testADirectionWithoutSongsIsLeftAndOldRotationsAreRemade() throws {
        let rap = make(200..<260, "Rap", artist: "R")
        var s = RotationState(); s.direction = "ambient"
        XCTAssertEqual(Rotation.update(s, input(rap, played(rap, times: 2))).direction, "hip hop")
        s = Rotation.update(.init(), input(rap, played(rap, times: 2)))
        let back = try JSONDecoder.seemless.decode(RotationState.self, from: JSONEncoder.seemless.encode(s))
        XCTAssertEqual(back, s); XCTAssertFalse(Rotation.isDue(back, listens: s.listensSeen, now: now))
        // stored before there were directions
        var old = try JSONSerialization.jsonObject(with: JSONEncoder.seemless.encode(s)) as! [String: Any]
        old["rules"] = nil; old["direction"] = nil
        XCTAssertTrue(Rotation.isDue(try JSONDecoder.seemless.decode(RotationState.self, from: JSONSerialization.data(withJSONObject: old)), listens: s.listensSeen, now: now))
    }
}
