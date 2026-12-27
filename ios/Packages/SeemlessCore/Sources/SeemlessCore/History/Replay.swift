import Foundation

extension ListenRecord {
    /// A listen that counts as one play: long enough, not skipped, and not a repetition made by a loop.
    public var genuine: Bool { meaningful && loopPass == 0 }
}

/// The songs, artists and albums of one month or year, from the listens recorded on the device.
public struct Replay: Codable, Equatable, Identifiable, Sendable {
    public struct Song: Codable, Equatable, Sendable, Identifiable {
        public var key: String
        public var title: String
        public var artist: String?
        public var album: String?
        public var trackId: UUID?
        public var plays: Int
        public var completed: Int
        /// Separate occasions the song was played (more than half an hour without music in between).
        public var sessions: Int
        public var listenedMs: Int64
        public var id: String { key }
    }
    public var year: Int
    /// 1…12, or nil for the whole year.
    public var month: Int?
    public var songs: [Song]
    public var topArtists: [Tally]
    public var topAlbums: [Tally]
    public var listenedMs: Int64
    public var plays: Int
    public var differentSongs: Int
    public var differentArtists: Int
    public var differentAlbums: Int
    public var activeDays: Int
    /// The period is over: the collection no longer changes with the library or the calendar.
    public var finished: Bool
    /// How many listens it was made from. A finished Replay is made again only when more turn up
    /// (from the other iPhone or a backup).
    public var listens: Int
    public var algorithm: Int

    public var id: String { Self.id(year, month) }
    public static func id(_ year: Int, _ month: Int?) -> String { month.map { String(format: "%04d-%02d", year, $0) } ?? String(format: "%04d", year) }
    public var isYear: Bool { month == nil }
    public var minutes: Int64 { listenedMs / 60_000 }
    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    /// "Replay 2026" or "March 2026".
    public var title: String { month.map { "\(Self.monthNames[$0 - 1]) \(year)" } ?? "Replay \(year)" }
    /// The same Replay with songs known here under other ids.
    func mapped(_ ids: [UUID: UUID]) -> Replay {
        func m(_ id: UUID?) -> UUID? { id.map { ids[$0] ?? $0 } }
        var r = self
        for i in r.songs.indices { r.songs[i].trackId = m(r.songs[i].trackId) }
        for i in r.topArtists.indices { r.topArtists[i].artTrackId = m(r.topArtists[i].artTrackId) }
        for i in r.topAlbums.indices { r.topAlbums[i].artTrackId = m(r.topAlbums[i].artTrackId) }
        return r
    }
    public var start: LocalDate { LocalDate(year, month ?? 1, 1) }
}

/// How a Replay is made (documented in ios/REPLAY.md; change `algorithm` when the ranking changes).
///
/// Only genuine listens count as plays: at least 30 seconds or half of the song, not skipped, and not a
/// repetition made by a loop; each stored listen once. A song's points are
///     plays + 0.5 × completed plays + 0.75 × sessions + 0.5 × min(minutes heard ÷ 3.5, 1.5 × plays)
/// so that a song returned to on many occasions ranks above one left on repeat for an evening. Artists
/// and albums get the points of their songs. Ties: more plays, then more time, then the name.
public enum Replays {
    public static let algorithm = 1
    static let sessionGapMs: Int64 = 30 * 60_000

    static func enough(plays: Int, songs: Int, year: Bool) -> Bool { year ? plays >= 25 && songs >= 10 : plays >= 5 && songs >= 3 }

    /// Every Replay there is enough listening for, newest first (a year before its months). `stored` are the
    /// finished ones kept earlier: they stay exactly as they were unless more listens for them turned up.
    public static func all(_ records: [ListenRecord], today: LocalDate, stored: [String: Replay] = [:]) -> [Replay] {
        var seen = Set<String>()
        var byMonth: [Int: [ListenRecord]] = [:]
        for r in records where seen.insert(r.id).inserted && seen.insert("\(r.trackKey)@\(r.startedAt)").inserted {
            let c = r.localDate.components
            byMonth[c.year * 12 + c.month - 1, default: []].append(r)
        }
        var out: [String: Replay] = stored.filter { $0.value.finished }
        func add(_ year: Int, _ month: Int?, _ list: @autoclosure () -> [ListenRecord], count: Int) {
            let id = Replay.id(year, month)
            let end = month.map { LocalDate(year, $0, 1).plusMonths(1) } ?? LocalDate(year + 1, 1, 1)
            if let kept = out[id], kept.listens >= count { return }
            out[id] = make(year: year, month: month, list(), finished: today >= end)
        }
        for (k, list) in byMonth { add(k / 12, k % 12 + 1, list, count: list.count) }
        for year in Set(byMonth.keys.map { $0 / 12 }) {
            let months = byMonth.filter { $0.key / 12 == year }
            add(year, nil, months.values.flatMap { $0 }, count: months.values.reduce(0) { $0 + $1.count })
        }
        return out.values.sorted { a, b in a.year != b.year ? a.year > b.year : (a.month ?? 13) > (b.month ?? 13) }
    }

    /// The finished ones worth keeping, by id.
    public static func finished(_ list: [Replay]) -> [String: Replay] {
        Dictionary(list.filter(\.finished).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Nil when there was too little listening. `records` are the period's listens, each once.
    static func make(year: Int, month: Int?, _ records: [ListenRecord], finished: Bool) -> Replay? {
        let list = records.sorted { $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.id < $1.id }
        var songs: [String: Replay.Song] = [:], lastSession: [String: Int] = [:]
        var artistOf: [String: (String, String)] = [:], albumOf: [String: (String, String, String?)] = [:]
        var session = 0, previousEnd: Int64 = .min, total: Int64 = 0, days = Set<Int>()
        for r in list {
            if previousEnd != .min, r.startedAt - previousEnd > sessionGapMs { session += 1 }
            previousEnd = max(previousEnd, r.startedAt + r.listenedMs)
            total += r.listenedMs
            if r.listenedMs > 0 { days.insert(r.localDate.epochDay) }
            guard r.genuine || songs[r.trackKey] != nil else { continue }
            var s = songs[r.trackKey] ?? Replay.Song(key: r.trackKey, title: r.title, artist: r.artist ?? r.albumArtist, album: r.album, trackId: nil,
                                                     plays: 0, completed: 0, sessions: 0, listenedMs: 0)
            // the newest listen has the newest names and the song's present place in the library
            s.title = r.title; s.artist = r.artist ?? r.albumArtist; s.album = r.album ?? s.album; s.trackId = r.localTrackId ?? s.trackId
            s.listenedMs += r.loopPass == 0 ? r.listenedMs : 0
            if r.genuine {
                s.plays += 1; if r.completed { s.completed += 1 }
                if lastSession[r.trackKey] != session { s.sessions += 1; lastSession[r.trackKey] = session }
            }
            songs[r.trackKey] = s
            if let k = r.artistKey { artistOf[r.trackKey] = (k, r.artist ?? r.albumArtist ?? "") }
            if let k = r.albumKey { albumOf[r.trackKey] = (k, r.album ?? "", r.albumArtist ?? r.artist) }
        }
        let plays = songs.values.reduce(0) { $0 + $1.plays }
        guard enough(plays: plays, songs: songs.count, year: month == nil) else { return nil }
        let ranked = songs.values.sorted { a, b in
            let x = points(a), y = points(b)
            if x != y { return x > y }
            if a.plays != b.plays { return a.plays > b.plays }
            if a.listenedMs != b.listenedMs { return a.listenedMs > b.listenedMs }
            return a.key < b.key
        }
        func top(_ group: (Replay.Song) -> (String, String, String?)?) -> [Tally] {
            var m: [String: (Tally, Double)] = [:]
            for s in ranked {
                guard let (k, label, sub) = group(s) else { continue }
                let t = Tally(key: k, label: label, sub: sub, ms: s.listenedMs, plays: s.plays, artTrackId: s.trackId)
                m[k] = m[k].map { ($0.0 + t, $0.1 + points(s)) } ?? (t, points(s))
            }
            return Array(m.values.sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                if a.0.plays != b.0.plays { return a.0.plays > b.0.plays }
                return a.0.key < b.0.key
            }.map(\.0).prefix(10))
        }
        return Replay(year: year, month: month, songs: Array(ranked.prefix(month == nil ? 100 : 50)),
                      topArtists: top { artistOf[$0.key].map { ($0.0, $0.1, nil) } }, topAlbums: top { albumOf[$0.key] },
                      listenedMs: total, plays: plays, differentSongs: songs.count,
                      differentArtists: Set(artistOf.values.map(\.0)).count, differentAlbums: Set(albumOf.values.map(\.0)).count,
                      activeDays: days.count, finished: finished, listens: records.count, algorithm: algorithm)
    }

    static func points(_ s: Replay.Song) -> Double {
        let minutes = Double(s.listenedMs) / 60_000
        return Double(s.plays) + 0.5 * Double(s.completed) + 0.75 * Double(s.sessions) + 0.5 * min(minutes / 3.5, 1.5 * Double(s.plays))
    }

    /// The library songs of a Replay in its order: by id, or, when a song was imported again, by title and artist.
    public static func tracks(_ r: Replay, byId: (UUID) -> Track?, byKey: [String: UUID]) -> [(song: Replay.Song, track: Track?)] {
        r.songs.map { s in (s, s.trackId.flatMap(byId) ?? byKey[s.key].flatMap(byId)) }
    }
}
