import XCTest
@testable import SeemlessCore

final class SongListTests: XCTestCase {
    private func track(_ title: String, _ artist: String, ms: Int64 = 200_000, album: String? = "Álbum, \"One\"") -> Track {
        Track(fileName: "\(title).m4a", title: title, artist: artist, album: album, albumArtist: artist, durationMs: ms, format: "AAC", sampleRate: 44_100, channels: 2,
              fileSize: 1, addedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }
    private func read(_ s: String, _ name: String) throws -> SongList { try SongList.read(Data(s.utf8), fileName: name) }

    func testReadsTables() throws {
        let l = try read("\u{FEFF}Track URI,Track Name,Artist Name(s),Album Name,Duration (ms),ISRC\r\nx,\"Hello, \"\"World\"\"\",\"A;B\",\"Two\nLines\",215000,us-abc-20-12345\r\nx,,Nobody,,1,\r\n", "My Mix.csv")
        XCTAssertEqual(l.name, "My Mix"); XCTAssertEqual(l.skipped, 1)
        XCTAssertEqual(l.rows, [.init(title: "Hello, \"World\"", artist: "A, B", album: "Two Lines", isrc: "USABC2012345", durationMs: 215_000)])
        let semi = try read("title;artist;length\nSong;Someone;3:35\nOther;Someone;90\n", "a.csv")
        XCTAssertEqual(semi.rows.map(\.durationMs), [215_000, 90_000])
        XCTAssertEqual(try read("Title\tArtist\nSong\tSomeone", "a.tsv").rows.count, 1)
        XCTAssertThrowsError(try read("foo,bar\n1,2\n", "a.csv")) { XCTAssertEqual($0 as? SongList.Problem, .noTitles) }
        XCTAssertThrowsError(try read("", "a.csv")); XCTAssertThrowsError(try read("title,artist\n", "a.csv"))
    }

    func testReadsM3UAndRejectsBrokenFiles() throws {
        let l = try read("#EXTM3U\n#PLAYLIST:Night\n#EXTINF:215,Someone - Song - Live\nmusic/1.mp3\nmusic/2.mp3\n#EXTINF:-1 tvg-id=\"x\",Else - Two\nhttp://x/2\n", "x.m3u8")
        XCTAssertEqual(l.name, "Night"); XCTAssertEqual(l.skipped, 1)
        XCTAssertEqual(l.rows, [.init(title: "Song - Live", artist: "Someone", durationMs: 215_000), .init(title: "Two", artist: "Else")])
        for n in ["a.xspf", "a.json", "a.pdf"] { XCTAssertThrowsError(try read("<playlist><tra", n)) }
        XCTAssertThrowsError(try SongList.read(Data(count: SongList.maxBytes + 1), fileName: "a.csv")) { XCTAssertEqual($0 as? SongList.Problem, .tooLarge) }
    }

    func testWhatIsWrittenIsReadAndFoundAgain() throws {
        let songs = [track("Één & <Twee>", "Someone"), track("Song (Live)", "Älse feat. Guest", ms: 123_456, album: nil)]
        for f in SongList.Format.allCases where f != .txt {
            let l = try SongList.read(try SongList.write(songs, name: "Mix & More", as: f), fileName: "file.\(f.rawValue)")
            XCTAssertEqual(l.rows.map(\.title), songs.map(\.title), f.rawValue)
            XCTAssertEqual(l.name, f == .csv ? "file" : "Mix & More")
            XCTAssertEqual(l.matches(in: songs.reversed()), songs.map(\.id), f.rawValue)
        }
        XCTAssertEqual(String(decoding: try SongList.write([songs[1]], name: "N", as: .txt), as: UTF8.self), "N\n\n1. Älse feat. Guest - Song (Live) (2:03)\n")
    }

    func testMatchingDoesNotTakeAnotherVersion() {
        let live = track("Song (Live)", "Someone"), l = SongList(name: "x", rows: [.init(title: "Song", artist: "Someone"), .init(title: "Song (Live)", artist: "Someone", durationMs: 200_900)])
        XCTAssertEqual(l.matches(in: [live]), [nil, live.id])
    }

    func testHistoryOutlivesTheQueue() throws {
        let c = SourceCandidate(source: "audius", sourceName: "Audius", itemId: "1", title: "T", artist: "A", kind: .mp3, url: "https://x/1")
        var h = DownloadHistory()
        var ids: [UUID] = []
        for n in 0..<(DownloadHistory.limit + 5) { let i = DownloadItem(item: CatalogueItem(kind: .track, name: "S\(n)"), candidate: c); ids.append(i.id); h.add(i) }
        XCTAssertEqual(h.entries.count, DownloadHistory.limit); XCTAssertEqual(h.entries.first?.id, ids.last)
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: u) }
        try h.save(to: u)
        XCTAssertEqual(DownloadHistory.load(u), h)
        try Data("no".utf8).write(to: u); XCTAssertEqual(DownloadHistory.load(u), DownloadHistory())
    }

    func testSeveralLinksInOneText() {
        let l = AppleMusicLink.all(in: "See https://music.apple.com/us/album/x/123?i=456, https://example.com/album/1\n<https://music.apple.com/de/artist/y/789> https://music.apple.com/us/album/x/123?i=456")
        XCTAssertEqual(l.map(\.target), [.song(456, album: 123), .artist(789)])
        XCTAssertEqual(AppleMusicLink.all(in: "just words"), [])
    }
}
