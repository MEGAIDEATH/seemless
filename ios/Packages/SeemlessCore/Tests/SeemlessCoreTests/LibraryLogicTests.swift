import XCTest
@testable import SeemlessCore

/// Lyrics, shuffle/repeat, smart playlists and duplicates — the same cases as the Kotlin core tests.
final class LyricsTests: XCTestCase {
    func testLrcMultipleTagsOffsetMetadataAndWordTags() {
        let text = "\u{FEFF}[ar:Artist]\r\n[ti:Song]\r\n[offset:500]\r\n[00:12.00][01:30.50]Chorus <00:12.50>word\r\n[00:05.1]Intro\r\nno tag line\r\n[1:02:03.456]Late"
        let d = LrcParser.parse(text)
        XCTAssertTrue(d.synced)
        XCTAssertEqual(d.metadata["ar"], "Artist"); XCTAssertEqual(d.metadata["offset"], "500")
        XCTAssertEqual(d.lines.map(\.timeMs), [4_600, 11_500, 90_000, 3_722_956])
        XCTAssertEqual(d.lines[1].text, "Chorus word")
        XCTAssertEqual(d.lines[0].text, "Intro")
    }

    func testIndexAtFollowsSourcePosition() {
        let d = LrcParser.parse("[00:02.00]First line\n[00:04.00]Second line")
        XCTAssertEqual(d.indexAt(0), -1); XCTAssertEqual(d.indexAt(2_000), 0); XCTAssertEqual(d.indexAt(3_999), 0); XCTAssertEqual(d.indexAt(60_000), 1)
    }

    func testPlainTextKeepsStanzaBreaks() {
        let d = LrcParser.parse("Line one\n\n\n\nLine two\nLine three")
        XCTAssertFalse(d.synced); XCTAssertEqual(d.source, .externalTxt)
        XCTAssertEqual(d.lines.map(\.text), ["Line one", "", "Line two", "Line three"])
    }

    func testFormatRoundTrip() {
        let d = LrcParser.parse("[00:02.00]A\n[01:04.50]B")
        XCTAssertEqual(LrcParser.parse(LrcParser.format(d)).lines, d.lines)
    }

    func testWordTimesAreReadAndKept() {
        let d = LrcParser.parse("[offset:0]\n[00:10.00]<00:10.00>Hold <00:10.50>me <00:11.00>now<00:12.00>\n[00:14.00]Then <00:14.80>go\n[00:20.00]Plain line")
        XCTAssertTrue(d.hasWordTimes)
        XCTAssertEqual(d.lines[0].text, "Hold me now")
        XCTAssertEqual(d.lines[0].words, [.init(startMs: 10_000, endMs: 10_500, text: "Hold "), .init(startMs: 10_500, endMs: 11_000, text: "me "), .init(startMs: 11_000, endMs: 12_000, text: "now")])
        XCTAssertEqual(d.words(1).map(\.startMs), [14_000, 14_800]); XCTAssertNil(d.lines[2].words)
        XCTAssertEqual(d.words(0)[0].sung(10_250), 0.5); XCTAssertEqual(d.words(0)[0].sung(0), 0); XCTAssertEqual(d.words(0)[0].sung(99_000), 1)
        XCTAssertEqual(LrcParser.parse(LrcParser.format(d)).lines, d.lines, "word times survive an export")
        // times that run backwards are not believed
        XCTAssertNil(LrcParser.parse("[00:10.00]<00:12.00>a <00:11.00>b").lines[0].words)
        XCTAssertEqual(LrcParser.parse("[offset:500]\n[00:10.00]<00:10.00>a <00:11.00>b").words(0).map(\.startMs), [9_500, 10_500])
    }

    func testWordTimesAreEstimated() {
        let d = LrcParser.parse("[00:10.00]Beautiful day, it is\n[00:12.00]أحب هذه الأغنية\n[00:40.00]君の名は\n[00:41.00]\n[00:42.00]End")
        let w = d.words(0)
        XCTAssertEqual(w.map(\.text).joined(), "Beautiful day, it is"); XCTAssertEqual(w.count, 4)
        XCTAssertEqual(w[0].startMs, 10_000); XCTAssertLessThanOrEqual(w[3].endMs, 12_000)
        XCTAssertGreaterThan(w[0].endMs - w[0].startMs, w[1].endMs - w[1].startMs, "a longer word lasts longer")
        for (a, b) in zip(w, w.dropFirst()) { XCTAssertLessThanOrEqual(a.endMs, b.startMs) }
        XCTAssertEqual(d.words(1).count, 3); XCTAssertLessThan(d.words(1)[2].endMs, 20_000, "a long pause after the line is not sung")
        XCTAssertEqual(d.words(2).count, 4); XCTAssertTrue(d.words(3).isEmpty)
        XCTAssertEqual(d.words(4).first?.startMs, 42_000); XCTAssertTrue(d.words(9).isEmpty)
        XCTAssertTrue(LrcParser.parse("no times").words(0).isEmpty)
    }

    func testSylt() {
        var body: [UInt8] = [3, 0x65, 0x6E, 0x67, 2, 1, 0] // UTF-8, eng, ms, lyrics, empty descriptor
        body += Array("Hello".utf8) + [0, 0, 0, 0x07, 0xD0] // 2000 ms
        body += Array("World".utf8) + [0, 0, 0, 0x0F, 0xA0] // 4000 ms
        let d = SyltDecoder.decode(body)!
        XCTAssertEqual(d.lines, [LyricLine(timeMs: 2000, text: "Hello"), LyricLine(timeMs: 4000, text: "World")])
        XCTAssertNil(SyltDecoder.decode([3, 0, 0, 0, 1, 1, 0])) // MPEG-frame timestamps are not supported
    }

    func testRtlDetectionAndPriority() {
        XCTAssertTrue(Bidi.isPredominantlyRtl("أحب هذه الأغنية"))
        XCTAssertFalse(Bidi.isPredominantlyRtl("I love this song ١٢٣"))
        XCTAssertEqual(LyricsPriority.choose([.embeddedPlain, .externalLrc], preferred: nil), .externalLrc)
        XCTAssertEqual(LyricsPriority.choose([.embeddedPlain, .externalLrc], preferred: .embeddedPlain), .embeddedPlain)
    }
}

final class ShuffleRepeatTests: XCTestCase {
    private func items(_ n: Int) -> [ShuffleItem] { (0..<n).map { ShuffleItem(id: UUID(), artist: "A\($0 % 5)", album: "Al\($0 % 7)") } }

    func testShuffleIsAPermutationWithFirstKept() {
        var e = ShuffleEngine(random: SeededShuffleRandom(seed: 1))
        let list = items(50)
        for mode in ShuffleMode.allCases {
            var s = ShuffleSettings(); s.mode = mode
            let out = e.shuffle(list + list.prefix(3), s, first: list[10].id, now: 0)
            XCTAssertEqual(out.count, 50); XCTAssertEqual(Set(out.map(\.id)), Set(list.map(\.id))); XCTAssertEqual(out.first?.id, list[10].id)
        }
    }

    func testSkippedTracksTendLaterButAreNeverExcluded() {
        let skipped = ShuffleItem(id: UUID(), artist: "S", album: nil, skipCount: 20, playCount: 0)
        var e = ShuffleEngine(random: SeededShuffleRandom(seed: 7))
        var s = ShuffleSettings(); s.skipBiasStrength = 1; s.diversityStrength = 0
        var positions = 0
        for _ in 0..<200 {
            let out = e.shuffle(items(19) + [skipped], s, now: 0)
            positions += out.firstIndex { $0.id == skipped.id }!
        }
        XCTAssertGreaterThan(Double(positions) / 200, 12, "mean position of a heavily skipped track is late")
        XCTAssertGreaterThanOrEqual(e.weightOf(skipped, s, now: 0), 0.02)
        XCTAssertEqual(ShuffleEngine(random: SystemShuffleRandom()).skipScore(ShuffleItem(id: UUID(), artist: nil, album: nil)), 0)
    }

    func testRecencyWeight() {
        let e = ShuffleEngine(random: SeededShuffleRandom(seed: 0))
        let s = ShuffleSettings()
        let now: Int64 = 100_000_000
        XCTAssertEqual(e.weightOf(ShuffleItem(id: UUID(), artist: nil, album: nil, lastPlayedAt: now), s, now: now), 0.35, accuracy: 1e-9)
        XCTAssertEqual(e.weightOf(ShuffleItem(id: UUID(), artist: nil, album: nil, lastPlayedAt: now - 48 * 3_600_000), s, now: now), 1)
    }

    func testDiversityAvoidsSameArtistBackToBack() {
        let a = (0..<4).map { _ in ShuffleItem(id: UUID(), artist: "X", album: nil) }
        let b = (0..<4).map { _ in ShuffleItem(id: UUID(), artist: "Y", album: nil) }
        let out = ShuffleEngine<SeededShuffleRandom>.diversify(a + b, 1, nil)
        for i in 1..<out.count { XCTAssertNotEqual(out[i].artist, out[i - 1].artist) }
    }

    func testRepeatPolicy() {
        let looped = LoopStatus(unloopable: false, loopApplied: true), unl = LoopStatus(unloopable: true, loopApplied: true)
        XCTAssertEqual(RepeatPolicy.behavior(seamlessEnabled: true, looped), .seamlessLoop)
        XCTAssertEqual(RepeatPolicy.behavior(seamlessEnabled: false, looped), .playThrough)
        XCTAssertEqual(RepeatPolicy.behavior(seamlessEnabled: true, unl), .playThrough)
        XCTAssertEqual(RepeatPolicy.nextIndex(after: 2, count: 3, repeat: .off, status: looped), nil)
        XCTAssertEqual(RepeatPolicy.nextIndex(after: 2, count: 3, repeat: .all, status: looped), 0)
        XCTAssertEqual(RepeatPolicy.nextIndex(after: 1, count: 3, repeat: .one, status: looped), 1)
        XCTAssertEqual(RepeatPolicy.nextIndex(after: 1, count: 3, repeat: .one, status: unl), 2, "repeat-one never repeats an unloopable song")
    }

    func testLoopableShuffleSelection() {
        let ids = (0..<4).map { _ in UUID() }
        let sel = LoopableShuffle.select([.init(trackId: ids[0], unloopable: false, hasValidLoop: true), .init(trackId: ids[1], unloopable: true, hasValidLoop: true),
                                          .init(trackId: ids[2], unloopable: false, hasValidLoop: false), .init(trackId: ids[3], unloopable: false, hasValidLoop: true),
                                          .init(trackId: ids[0], unloopable: false, hasValidLoop: true)])
        XCTAssertEqual(sel.eligible, [ids[0], ids[3]]); XCTAssertTrue(sel.enough)
        XCTAssertEqual(sel.summary, "2 of 4 songs can loop seamlessly (1 without a loop, 1 marked unloopable left out).")
    }
}


final class SmartPlaylistAndDuplicateTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000
    private func fact(_ title: String, artist: String? = "Artist", format: String = "MP3", plays: Int = 0, skips: Int = 0,
                      fav: Bool = false, addedDaysAgo: Int64 = 100, loop: LoopState = .awaiting, lyrics: Bool? = nil) -> TrackFacts {
        TrackFacts(id: UUID(), title: title, artist: artist, album: "Album", albumArtist: nil, genre: "Rock", format: format, sampleRate: 44_100, bitDepth: 16,
                   favorite: fav, disliked: false, playCount: plays, skipCount: skips, dateAdded: now - addedDaysAgo * 86_400_000,
                   lastPlayedAt: nil, loopStatus: loop, hasLyrics: lyrics, hasArtwork: false)
    }

    func testBuiltInPlaylists() {
        let t = [fact("b", plays: 3, fav: true, addedDaysAgo: 2, loop: .loopable), fact("a", format: "FLAC", plays: 9), fact("c", skips: 4, lyrics: false)]
        func run(_ id: String) -> [String] { SmartPlaylists.evaluate(SmartPlaylists.builtIn.first { $0.id == id }!, t, now: now).map(\.title) }
        XCTAssertEqual(run("b:fav"), ["b"]); XCTAssertEqual(run("b:loopable"), ["b"]); XCTAssertEqual(run("b:never"), ["c"])
        XCTAssertEqual(run("b:recent"), ["b"]); XCTAssertEqual(run("b:most"), ["a", "b"]); XCTAssertEqual(run("b:least"), ["c", "b", "a"])
        XCTAssertEqual(run("b:skipped"), ["c"]); XCTAssertEqual(run("b:flac"), ["a"])
        XCTAssertEqual(run("b:nolyrics"), ["c"], "unknown lyrics status never matches")
        XCTAssertEqual(SmartPlaylists.builtIn.count, 13)
    }

    func testTextRulesFoldAccentsAndOrMatching() {
        let t = [fact("x", artist: "Björk"), fact("y", artist: "Daft Punk")]
        let p = SmartPlaylist(id: "u", name: "U", matchAll: false, rules: [SmartRule(.artist, .is, "bjork"), SmartRule(.title, .contains, "Y")])
        XCTAssertEqual(SmartPlaylists.evaluate(p, t, now: now).map(\.title), ["x", "y"])
        XCTAssertTrue(SmartPlaylists.evaluate(SmartPlaylist(id: "n", name: "N", matchAll: true, rules: [SmartRule(.playCount, .gt, "abc")]), t, now: now).isEmpty)
    }

    func testJsonIsCompatibleWithKotlinNamesAndLenient() throws {
        let json = #"{"name":"Mine","matchAll":false,"sort":"MOST_PLAYED","limit":5,"rules":[{"field":"GENRE","op":"CONTAINS","value":"rock"},{"field":"BOGUS","op":"IS","value":"x"}]}"#
        let p = try JSONDecoder().decode(SmartPlaylist.self, from: Data(json.utf8))
        XCTAssertEqual(p.rules, [SmartRule(.genre, .contains, "rock")]); XCTAssertEqual(p.sort, .mostPlayed); XCTAssertEqual(p.limit, 5); XCTAssertFalse(p.matchAll)
        let back = try JSONDecoder().decode(SmartPlaylist.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }

    /// Playlists saved while songs had stars still open.
    func testRulesOnRatingsAreDropped() throws {
        func read(_ rules: String) throws -> SmartPlaylist { try JSONDecoder().decode(SmartPlaylist.self, from: Data(#"{"name":"Old","sort":"RATING","rules":[\#(rules)]}"#.utf8)) }
        let stars = #"{"field":"RATING","op":"GTE","value":"4"}"#
        let p = try read(stars + #",{"field":"ARTIST","op":"IS","value":"Air"}"#)
        XCTAssertEqual(p.rules, [SmartRule(.artist, .is, "Air")]); XCTAssertEqual(p.sort, .title)
        XCTAssertEqual(try read(stars).rules, [SmartRule(.favorite, .is, "true")], "not the whole library")
        XCTAssertEqual(try read("").rules, [])
    }

    func testDuplicatesKeepBestQualityAndNeverMergeDifferentVersions() {
        func c(_ title: String, _ dur: Int64, codec: String, size: Int64, hash: String? = nil, bitrate: Int? = nil) -> DupCandidate {
            DupCandidate(id: UUID(), title: title, artist: "A", durationMs: dur, sizeBytes: size, quickHash: hash, codec: codec, sampleRate: 44_100, bitDepth: codec == "FLAC" ? 16 : nil, bitrate: bitrate)
        }
        let flac = c("Song", 200_000, codec: "FLAC", size: 30_000_000), mp3 = c("Song", 201_000, codec: "MP3", size: 5_000_000, bitrate: 320)
        let live = c("Song", 260_000, codec: "MP3", size: 6_000_000)
        let copy1 = c("Other", 100_000, codec: "MP3", size: 10, hash: "h"), copy2 = c("Other", 100_000, codec: "MP3", size: 10, hash: "h")
        let groups = Duplicates.find([mp3, flac, live, copy1, copy2])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].kind, .identicalFile); XCTAssertEqual(groups[0].tracks.count, 2)
        XCTAssertEqual(groups[1].kind, .sameSong); XCTAssertEqual(groups[1].keep, flac.id); XCTAssertEqual(Set(groups[1].tracks.map(\.id)), [flac.id, mp3.id])
    }
}
