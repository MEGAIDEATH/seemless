import XCTest
@testable import SeemlessCore

/// What the app works out again after a change must stay small in a big library: twice iOS ended the app because it did
/// this over and over in the background (reports of 2026-12-30).
final class WorkloadTests: XCTestCase {
    static func library(_ n: Int) -> [Track] {
        let genres = ["Deep House", "Black Metal", "Pop", "Khaleeji", "K-Pop", "Jazz", "Hip-Hop/Rap", "Soundtrack", "Ambient", "Norwegian Folk"]
        return (0..<n).map { i in
            let a = i / 12, artist = a % 3 == 0 ? "Björk Ünder \(a)" : a % 3 == 1 ? "The Artist \(a)" : "فنان \(a)"
            var t = Track(fileName: "\(i).mp3", title: "Song Nº\(i) (Remastered)", artist: i % 5 == 0 ? "\(artist) feat. Guest \(i % 40)" : artist, album: "Album \(a)", genre: genres[a % genres.count],
                          durationMs: 200_000, format: "MP3", sampleRate: 44_100, channels: 2, fileSize: 1)
            t.playCount = i % 7
            return t
        }
    }
    static func seconds(_ f: () -> Void) -> Double { let s = Date(); f(); return Date().timeIntervalSince(s) }

    /// The short way for plain text and the remembered answers must say exactly what the long way says.
    func testFoldingIsTheSameTheShortWay() {
        let pieces = ["The", "Beatles", "&", "  ", "A&B", "feat. X", "(Live)", "_", "-", "AC/DC", "\t", "\n", "99", "!!!", "'n'", "Björk", "ﬁ", "فَنّان", "東京", "\u{0}", ""]
        for a in pieces { for b in pieces { for c in ["", "&", " z "] {
            let s = a + b + c
            XCTAssertEqual(TextKey.fold(s), TextKey.foldAny(s), s.debugDescription); XCTAssertEqual(TextKey.fold(s), TextKey.foldAny(s))
        } } }
    }

    func testRepeatedWorkIsCheap() {
        let l = Self.library(4_000), input = Rotation.Input(tracks: l, history: [], available: Set(l.map(\.id)))
        var states: [String: RotationState] = [:]
        let first = Self.seconds { states = Rotation.more(RotationState(), states, input) }
        let again = Self.seconds { states = Rotation.more(RotationState(), states, input) }
        XCTAssertLessThan(again, first / 2, "nothing new: only the look whether there is")
    }

    /// Without enough songs a Rotation cannot be made. It was tried again after every change, for the whole library each time.
    func testARotationThatCannotBeMadeIsNotTriedAgainAndAgain() {
        let l = Self.library(400)
        var i = Rotation.Input(tracks: l, history: [], available: Set(l.map(\.id)))
        let first = Rotation.more(RotationState(), [:], i)
        let fast = first[SeemlessMix.fastRotation]
        XCTAssertEqual(fast?.trackIds, [], "no tempo is known"); XCTAssertNotNil(fast?.updatedAt)
        i.now = i.now.addingTimeInterval(1)
        if Calendar.current.isDate(i.now, inSameDayAs: first.values.first!.updatedAt!) { XCTAssertTrue(Rotation.more(RotationState(), first, i) == first) }
        i.now = i.now.addingTimeInterval(86_400)
        XCTAssertNotEqual(Rotation.more(RotationState(), first, i)[SeemlessMix.fastRotation]?.updatedAt, fast?.updatedAt, "another day it is tried again")
    }

    func testWorkIsPaced() {
        var p = WorkPace(); let t = Date()
        XCTAssertEqual(p.next(now: t, interval: 120, allowed: true), .nothing)
        for _ in 0..<50 { p.ask() }
        XCTAssertEqual(p.next(now: t, interval: 120, allowed: false), .nothing, "nobody can see it")
        XCTAssertEqual(p.next(now: t, interval: 120, allowed: true), .run)
        p.ask()
        XCTAssertEqual(p.next(now: t.addingTimeInterval(500), interval: 120, allowed: true), .nothing, "never twice at once")
        p.finished()
        XCTAssertEqual(p.next(now: t.addingTimeInterval(20), interval: 120, allowed: true), .wait(100))
        XCTAssertEqual(p.next(now: t.addingTimeInterval(120), interval: 120, allowed: true), .run)
        p.finished()
        XCTAssertEqual(p.next(now: t.addingTimeInterval(900), interval: 120, allowed: true), .nothing, "50 changes were one")
        p.ask()
        XCTAssertEqual(p.next(now: t.addingTimeInterval(-900), interval: 120, allowed: true), .run, "the clock was set back")
    }

    func testScansWaitWhileNobodyLooks() {
        let q = BackgroundWorkQueue(), lock = NSLock(); var done: [String] = []
        func all() -> [String] { lock.lock(); defer { lock.unlock() }; return done }
        func add(_ k: String, _ p: BackgroundWorkQueue.Priority) { q.submit(key: k, priority: p) { _ in lock.lock(); done.append(k); lock.unlock(); return true } }
        q.setHoldsScans(true)
        add("scan", .scan); add("next", .next); add("asked", .requested)
        let end = Date().addingTimeInterval(5)
        while all().count < 2, Date() < end { usleep(2_000) }
        usleep(50_000)
        XCTAssertEqual(Set(all()), ["next", "asked"])
        q.setHoldsScans(false)
        while all().count < 3, Date() < end { usleep(2_000) }
        XCTAssertEqual(all().last, "scan")
    }
}
