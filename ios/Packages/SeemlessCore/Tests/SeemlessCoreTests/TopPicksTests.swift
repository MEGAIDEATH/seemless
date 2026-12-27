import XCTest
@testable import SeemlessCore

final class TopPicksTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    var tracks: [Track] = []

    override func setUp() {
        tracks = []
        // ten artists with one album of four songs each, all with artwork, added long ago
        for a in 0..<10 { for n in 1...4 {
            var t = Track(fileName: "\(a)-\(n)", title: "Song \(n)", artist: "Artist \(a)", album: "Album \(a)", genre: nil, durationMs: 200_000, format: "FLAC",
                          sampleRate: 44_100, channels: 2, fileSize: 1, addedAt: now.addingTimeInterval(-400 * 86_400))
            t.trackNumber = n; t.hasArtwork = true
            tracks.append(t)
        } }
    }
    private func songs(_ artist: Int) -> [Track] { tracks.filter { $0.artist == "Artist \(artist)" } }
    private func listens(_ ts: [Track], times: Int, daysAgo: Double) -> [ListenRecord] {
        ts.flatMap { t in (0..<times).map { i in
            ListenRecord(trackKey: t.title, title: t.title, artist: t.artist, album: t.album, albumArtist: nil, genre: nil,
                         startedAt: Int64((now.timeIntervalSince1970 - daysAgo * 86_400) * 1000) - Int64(i) * 600_000, utcOffsetSeconds: 0,
                         listenedMs: 200_000, durationMs: 200_000, completed: true, skipped: false, localTrackId: t.id)
        } }
    }
    private func input(_ history: [ListenRecord], playlists: [Playlist] = [], mixes: [Mix] = [], at date: Date? = nil) -> TopPicks.Input {
        let index = LibraryIndex(tracks: tracks)
        var byId: [UUID: Track] = [:]
        for t in tracks { byId[t.id] = t }
        return TopPicks.Input(albums: Array(index.albums.values), artists: Array(index.artists.values), playlists: playlists, mixes: mixes, tracks: byId, history: history, now: date ?? now)
    }

    func testWhatIsPlayedOftenComesFirstAndPicksAreVaried() {
        let history = listens(songs(3), times: 6, daysAgo: 5) + listens(songs(7), times: 3, daysAgo: 8)
        let mix = Mix(id: "daily", kind: .daily, title: "Daily Mix", generatedTitle: "Daily Mix", subtitle: "", trackIds: songs(3).map(\.id))
        let lists = [Playlist(name: "A", trackIds: songs(8).map(\.id), createdAt: now), Playlist(name: "B", trackIds: songs(9).map(\.id), createdAt: now)]
        let picks = TopPicks.pick(input(history, playlists: lists, mixes: [mix]), utcOffsetSeconds: 0)
        XCTAssertEqual(picks.count, 8)
        XCTAssertTrue(picks.contains { $0.kind == .mix }, "a mix is included")
        let first = picks.first { $0.kind != .mix }!
        XCTAssertTrue(first.reason.contains("Artist 3") || first.itemId.contains("artist 3"), "\(first)")
        // one pick per artist, at most three of a kind
        for k in [TopPicks.Kind.album, .artist, .playlist] { XCTAssertLessThanOrEqual(picks.filter { $0.kind == k }.count, 3) }
        XCTAssertEqual(picks.filter { $0.itemId.contains("artist 3") }.count, 1, "\(picks.map(\.id))")
    }

    func testSameDaySamePicksAndTheyEvolveOverDays() {
        let history = listens(songs(1), times: 2, daysAgo: 4)
        let a = TopPicks.pick(input(history), utcOffsetSeconds: 0).map(\.id)
        XCTAssertEqual(a, TopPicks.pick(input(history, at: now.addingTimeInterval(60)), utcOffsetSeconds: 0).map(\.id), "stable within a day")
        var changed = false
        for d in 1...7 where TopPicks.pick(input(history, at: now.addingTimeInterval(Double(d) * 86_400)), utcOffsetSeconds: 0).map(\.id) != a { changed = true }
        XCTAssertTrue(changed, "the order changes from day to day")
        // and it is not random: the most played artist stays among the picks every day
        for d in 0...7 { XCTAssertTrue(TopPicks.pick(input(history, at: now.addingTimeInterval(Double(d) * 86_400)), utcOffsetSeconds: 0).contains { $0.itemId.contains("artist 1") }) }
    }

    func testJustHeardGivesWayToRediscover() throws {
        for i in tracks.indices where tracks[i].artist == "Artist 2" { tracks[i].favorite = true }
        let history = listens(songs(2), times: 3, daysAgo: 90) + listens(songs(5), times: 3, daysAgo: 0.2)
        let picks = TopPicks.pick(input(history), utcOffsetSeconds: 0)
        let old = try XCTUnwrap(picks.first { $0.itemId.contains("artist 2") })
        XCTAssertEqual(old.reason, "Rediscover")
        let fresh = picks.firstIndex { $0.itemId.contains("artist 5") } ?? picks.count
        XCTAssertLessThan(picks.firstIndex(of: old)!, fresh, "the album heard an hour ago ranks below the one to rediscover")
    }

    func testANewLibraryWithoutHistoryStillGetsPicks() {
        tracks[0].addedAt = now.addingTimeInterval(-86_400)
        let p = Playlist(name: "Road", trackIds: songs(4).map(\.id), createdAt: now)
        let picks = TopPicks.pick(input([], playlists: [p]), utcOffsetSeconds: 0)
        XCTAssertEqual(picks.count, 8)
        XCTAssertTrue(picks.contains { $0.reason == "New in your library" })
        XCTAssertTrue(picks.contains { $0.kind == .playlist })
    }
}
