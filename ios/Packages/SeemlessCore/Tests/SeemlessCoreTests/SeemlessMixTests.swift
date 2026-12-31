import XCTest
@testable import SeemlessCore

final class SeemlessMixTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000), dayMs: Int64 = 86_400_000
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// 20 artists with 12 songs: quiet folk, loud electronic and hip-hop, with tempos and loudness to match.
    private lazy var library: [Track] = (0..<240).map { i in
        let a = i / 12, kind = a % 3
        var t = Track(fileName: "\(i).mp3", title: "Song \(i)", artist: "Artist \(a)", album: "Album \(i / 6)", albumArtist: "Artist \(a)", durationMs: 200_000, format: "MP3",
                      sampleRate: 44_100, channels: 2, fileSize: 1, addedAt: now.addingTimeInterval(-400 * 86_400))
        t.genre = ["Folk", "Electronic", "Hip-Hop/Rap"][kind]
        t.loudness = LoudnessResult(integratedLufs: [-17, -7, -8][kind], truePeakDb: -1, samplePeakDb: -1, sampleRate: 44_100, channels: 2, measuredSeconds: 200)
        t.favorite = i % 9 == 0
        return t
    }
    private var tempo: [UUID: Double] { Dictionary(uniqueKeysWithValues: library.enumerated().map { ($1.id, [84.0, 128, 92][$0 / 12 % 3]) }) }
    private func listen(_ t: Track, month: Int, hour: Int, n: Int) -> ListenRecord {
        let at = Int64(utc.date(from: DateComponents(year: 2026, month: month, day: 10, hour: hour, minute: n))!.timeIntervalSince1970 * 1000)
        return ListenRecord(id: UUID().uuidString, trackKey: t.title, title: t.title, artist: t.artist, album: nil, albumArtist: nil, genre: nil, startedAt: at, utcOffsetSeconds: 0, listenedMs: 200_000,
                            durationMs: 200_000, completed: true, skipped: false, localTrackId: t.id, loopPass: 0)
    }
    private func input(_ h: [ListenRecord] = [], days: Int = 0) -> SeemlessMix.Input {
        .init(tracks: library, history: h, available: Set(library.map(\.id)), tempo: tempo, now: now.addingTimeInterval(Double(days) * 86_400), calendar: utc)
    }

    func testMoodsHoldWhatTheirNameSays() {
        library[0].brokenAt = now; library[14].addedAt = now.addingTimeInterval(-86_400)
        for i in 15..<22 { library[i].addedAt = now.addingTimeInterval(-Double(i) * 86_400) }
        let night = library[24..<48].flatMap { t in (0..<3).map { listen(t, month: 1, hour: 23, n: $0) } }
        let m = SeemlessMix.make(input(night)), byId = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        func songs(_ x: SeemlessMix) -> [Track] { (m[x.rawValue] ?? []).map { byId[$0]! } }
        XCTAssertEqual(Set(m.keys), Set(SeemlessMix.allCases.map(\.rawValue)))
        XCTAssertTrue(songs(.chill).allSatisfy { $0.genre == "Folk" }); XCTAssertTrue(songs(.energy).allSatisfy { $0.genre == "Electronic" })
        XCTAssertTrue(songs(.favorites).allSatisfy(\.favorite)); XCTAssertEqual(Set(songs(.newMusic).map(\.title)).count, 6)
        XCTAssertGreaterThan(songs(.lateNight).filter { library[24..<48].contains($0) }.count, 4)
        XCTAssertFalse(m.values.contains { $0.contains(library[0].id) }, "a broken song is in no mix")
        XCTAssertGreaterThan(songs(.winter).filter { $0.genre == "Folk" }.count, songs(.summer).filter { $0.genre == "Folk" }.count)
        XCTAssertGreaterThan(songs(.summer).filter { $0.genre == "Electronic" }.count, songs(.winter).filter { $0.genre == "Electronic" }.count)
        for (id, l) in m { XCTAssertEqual(Set(l).count, l.count, id); XCTAssertLessThanOrEqual(l.count, SeemlessMix.size) }
        XCTAssertEqual(SeemlessMix.make(input(night)), m, "the same day gives the same mixes")
    }

    func testMixesChangeALittleEveryDay() {
        var last = SeemlessMix.make(input())["chill"]!, first = Set(last)
        for d in 1...7 {
            let next = SeemlessMix.make(input(days: d))["chill"]!
            XCTAssertGreaterThan(Set(last).intersection(next).count, next.count / 2, "it stays the same mix")
            last = next
        }
        first.subtract(last)
        XCTAssertGreaterThan(first.count, 4, "after a week it has moved on")
    }

    func testMoreRotationsKeepToTheirOwnMusic() {
        let h = (0..<60).map { listen(library[$0], month: 9, hour: 12, n: $0 % 60) }
        var i = Rotation.Input(tracks: library, history: h, available: Set(library.map(\.id)), tempo: tempo, now: now, today: .today(now: now))
        let main = Rotation.update(.init(), i), more = Rotation.more(main, [:], i), byId = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        let genres = more.filter { $0.key.hasPrefix(SeemlessMix.genreRotation) }
        XCTAssertFalse(genres.isEmpty)
        for (id, s) in genres { XCTAssertNotEqual(s.direction, main.direction); XCTAssertEqual(Set(s.trackIds.map { byId[$0]!.genre }).count, 1, id); XCTAssertNotNil(SeemlessMix.name(id)) }
        for (id, r) in [(SeemlessMix.fastRotation, 122.0...260), (SeemlessMix.slowRotation, 40...98)] {
            for t in more[id]?.trackIds ?? [] { XCTAssertTrue(r.contains(tempo[t]!), id) }
        }
        XCTAssertEqual(Rotation.more(main, more, i), more, "nothing new, nothing changes")
        var other = main; other.excludedTrackIds = [genres.first!.value.trackIds[0]]
        i.now = now.addingTimeInterval(60)
        XCTAssertFalse(Rotation.more(other, more, i)[genres.first!.key]!.trackIds.contains(genres.first!.value.trackIds[0]), "taken out of all of them")
    }

    func testAMixNobodyOpensMakesRoom() throws {
        let order = MixShelf.order(rotations: ["rotation", "rotation:fast"], others: ["daily", "onRepeat", "rediscover"], season: .winter)
        XCTAssertEqual(Array(order.prefix(3)), ["rotation", "favorites", "winter"]); XCTAssertEqual(Set(order).count, order.count)
        XCTAssertEqual(order.count, 14)
        var s = MixShelf()
        let first = s.show(order, day: 100)
        XCTAssertEqual(first, Array(order.prefix(MixShelf.size)))
        // the app is opened several times a day: that counts once
        for d in 101...102 { s.opened("chill"); XCTAssertEqual(s.show(order, day: d), first); XCTAssertEqual(s.show(order, day: d), first) }
        s.opened("chill")
        let later = s.show(order, keep: ["favorites"], day: 103)
        XCTAssertTrue(Set(["rotation", "favorites", "chill"]).isSubset(of: later), "Rotation, a saved mix and one that is opened stay")
        XCTAssertFalse(later.contains("winter")); XCTAssertTrue(later.contains(order[10]), "others take their places")
        XCTAssertEqual(Set(s.resting(order)), Set(first).subtracting(["rotation", "favorites", "chill"]))
        s.bringBack("winter")
        XCTAssertTrue(s.show(order, day: 103).contains("winter"))
        XCTAssertEqual(try JSONDecoder.seemless.decode(MixShelf.self, from: JSONEncoder.seemless.encode(s)), s)
        // weeks without the app count for nothing, and what rested comes back
        XCTAssertTrue(s.show(order, day: 130).contains("chill"))
        XCTAssertTrue(s.resting(order).isEmpty || !s.resting(order).contains("daily"))
    }

    func testASavedMixKeepsUpdatingAndRespectsTheUser() throws {
        let ids = (0..<8).map { _ in UUID() }
        var p = Playlist(name: "Chill Mix", trackIds: Array(ids[0..<4]))
        XCTAssertFalse(p.update(from: ids), "an ordinary playlist never changes by itself")
        p.mix = MixLink(id: "chill", given: p.trackIds)
        XCTAssertFalse(p.update(from: Array(ids[0..<4]))); XCTAssertFalse(p.update(from: []), "an empty mix empties nothing")
        XCTAssertTrue(p.update(from: Array(ids[1..<5]))); XCTAssertEqual(p.trackIds, Array(ids[1..<5]))
        // the user takes one out and adds one
        p.trackIds.removeAll { $0 == ids[2] }; p.trackIds.append(ids[7])
        XCTAssertTrue(p.update(from: Array(ids[1..<6])))
        XCTAssertEqual(p.trackIds, [ids[1], ids[3], ids[4], ids[5], ids[7]])
        XCTAssertFalse(p.update(from: Array(ids[1..<6])))
        XCTAssertTrue(p.update(from: [ids[2], ids[6]])); XCTAssertEqual(p.trackIds, [ids[6], ids[7]], "what was taken out stays out")
        XCTAssertEqual(try JSONDecoder.seemless.decode(Playlist.self, from: JSONEncoder.seemless.encode(p)), p)
        let old = Data(#"{"id":"\#(ids[0])","name":"Old","trackIds":[],"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#.utf8)
        XCTAssertNil(try JSONDecoder.seemless.decode(Playlist.self, from: old).mix)
    }

    /// The planet's round ends where it began, and something moves on the way.
    func testPlanetsGoRoundWithoutASeam() {
        for id in SeemlessMix.allCases.map(\.rawValue) + [SeemlessMix.rotation, "daily", "onRepeat", "rediscover", "discoveries", "genre.rock"] {
            let start = MixCoverArt.render(id, size: 48, place: .page)
            XCTAssertEqual(start, MixCoverArt.render(id, size: 48, place: .page, time: 1), id)
            XCTAssertNotEqual(start, MixCoverArt.render(id, size: 48, place: .page, time: 0.3), id)
        }
    }

    func testEveryCoverIsItsOwn() {
        let ids = SeemlessMix.allCases.map(\.rawValue) + ["rotation", "rotation:fast", "rotation:slow", "rotation:genre:pop", "daily", "onRepeat"]
        let all = ids.map { MixCoverArt.render($0, size: 24) }
        XCTAssertEqual(Set(all).count, ids.count); XCTAssertTrue(all.allSatisfy { $0.count == 24 * 24 * 4 })
        XCTAssertEqual(all[0], MixCoverArt.render("favorites", size: 24))
        // the world stands elsewhere on the page and beside a long name
        for id in ids { XCTAssertEqual(Set([MixCoverArt.Place.cover, .longName, .page].map { MixCoverArt.render(id, size: 24, place: $0) }).count, 3, id) }
    }
}
