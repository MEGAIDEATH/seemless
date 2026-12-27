import Foundation

// Port of core/recap/Recaps.kt, ListeningCalendar.kt, ListenTracker.kt and stats/ListeningStats.kt
// (EndReason, skip rule). Listen records are the single source of truth for statistics, recaps,
// milestones and scrobbling.

/// How a track stopped being the current track.
public enum EndReason: String, Codable, Sendable { case userNext, userPrevious, userSelected, completed, stopped }

/// Leaving a song counts as a skip only with Next within the first 20 s heard.
public enum SkipRule { public static let thresholdMs: Int64 = 20_000 }

public enum MeaningfulListen {
    public static func thresholdMs(_ durationMs: Int64) -> Int64 { durationMs > 0 ? min(30_000, durationMs / 2) : 30_000 }
}

/// One stretch of listening to one track. Time is UTC plus the UTC offset when listening started, so
/// the local day never moves after a time-zone or daylight-saving change.
public struct ListenRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var trackKey: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var genre: String?
    public var startedAt: Int64
    public var utcOffsetSeconds: Int
    /// Time actually heard: pauses excluded, seeking adds nothing.
    public var listenedMs: Int64
    public var durationMs: Int64
    public var completed: Bool
    public var skipped: Bool
    /// The library track (for artwork); nil once removed.
    public var localTrackId: UUID?
    /// Which pass of a seamless loop this was (0 for ordinary playback).
    public var loopPass: Int
    /// The saved loop that was playing (recorded from schema 3 on; nil for older records and detected loops).
    public var loopId: UUID?
    /// "manual" or "detected": which kind of loop was playing (recorded from schema 3 on; nil before).
    public var loopSource: String?
    /// The iPhone it was recorded on, when it came from another one (nil: this one).
    public var device: String?

    public init(id: String = UUID().uuidString, trackKey: String, title: String, artist: String?, album: String?, albumArtist: String?, genre: String?,
                startedAt: Int64, utcOffsetSeconds: Int, listenedMs: Int64, durationMs: Int64, completed: Bool, skipped: Bool,
                localTrackId: UUID? = nil, loopPass: Int = 0, loopId: UUID? = nil) {
        self.id = id; self.trackKey = trackKey; self.title = title; self.artist = artist; self.album = album; self.albumArtist = albumArtist
        self.genre = genre; self.startedAt = startedAt; self.utcOffsetSeconds = utcOffsetSeconds; self.listenedMs = listenedMs
        self.durationMs = durationMs; self.completed = completed; self.skipped = skipped; self.localTrackId = localTrackId; self.loopPass = loopPass; self.loopId = loopId
    }

    /// A real listen: not skipped, and completed or heard for 30 s / half the track.
    public var meaningful: Bool { !skipped && (completed || listenedMs >= MeaningfulListen.thresholdMs(durationMs)) }
    public var localDate: LocalDate { LocalDate.of(epochMs: startedAt, offsetSeconds: utcOffsetSeconds) }
    public var localHour: Int { LocalDate.hourOf(epochMs: startedAt, offsetSeconds: utcOffsetSeconds) }
    public var artistKey: String? { TextKey.artist(artist ?? albumArtist) }
    public var albumKey: String? { TextKey.album(albumArtist ?? artist, album) }
    public var genreKey: String? { TextKey.genre(genre) }
}

/// Totals for one key (a track, artist, album or genre) within a period.
public struct Tally: Codable, Equatable, Sendable {
    public var key: String, label: String, sub: String?, ms: Int64, plays: Int, artTrackId: UUID?
    public static func + (a: Tally, o: Tally) -> Tally { Tally(key: a.key, label: a.label, sub: a.sub ?? o.sub, ms: a.ms + o.ms, plays: a.plays + o.plays, artTrackId: a.artTrackId ?? o.artTrackId) }
}

/// The stored daily recap; weekly, monthly and yearly recaps are sums of these.
public struct DaySummary: Codable, Equatable, Sendable {
    public var date: LocalDate
    public var listenedMs: Int64
    /// Meaningful listens.
    public var plays: Int
    public var tracks: [String: Tally]
    public var artists: [String: Tally]
    public var albums: [String: Tally]
    public var genres: [String: Tally]
    public var hourlyMs: [Int64]
    public var newArtists: [String]
    public var newTracks: Int
    public var hasListening: Bool { listenedMs >= 60_000 || plays > 0 }
}

public enum DayRecapBuilder {
    public static func build(_ date: LocalDate, records: [ListenRecord], firstHeardArtist: [String: LocalDate], firstHeardTrack: [String: LocalDate]) -> DaySummary {
        var seen = Set<String>()
        let day = records.filter { $0.localDate == date && seen.insert($0.id).inserted }
        var tracks: [String: Tally] = [:], artists: [String: Tally] = [:], albums: [String: Tally] = [:], genres: [String: Tally] = [:]
        var hourly = [Int64](repeating: 0, count: 24)
        var ms: Int64 = 0, plays = 0
        for r in day {
            ms += r.listenedMs
            hourly[r.localHour] += r.listenedMs
            let p = r.meaningful ? 1 : 0
            plays += p
            func add(_ m: inout [String: Tally], _ key: String?, _ label: String?, _ sub: String?) {
                guard let key, let label else { return }
                let t = Tally(key: key, label: label, sub: sub, ms: r.listenedMs, plays: p, artTrackId: r.localTrackId)
                m[key] = m[key].map { $0 + t } ?? t
            }
            add(&tracks, r.trackKey, r.title, r.artist)
            add(&artists, r.artistKey, r.artist ?? r.albumArtist, nil)
            add(&albums, r.albumKey, r.album, r.albumArtist ?? r.artist)
            add(&genres, r.genreKey, r.genre, nil)
        }
        let newArtists = artists.values.filter { firstHeardArtist[$0.key] == date }.sorted { $0.ms > $1.ms }.map(\.label)
        let newTracks = tracks.keys.filter { firstHeardTrack[$0] == date }.count
        return DaySummary(date: date, listenedMs: ms, plays: plays, tracks: tracks, artists: artists, albums: albums, genres: genres,
                          hourlyMs: hourly, newArtists: newArtists, newTracks: newTracks)
    }
}

public enum RecapPeriod: String, Codable, CaseIterable, Sendable { case day, week, month, year }

public struct PeriodChange: Equatable, Sendable {
    public var minutesBefore: Int64, minutesNow: Int64, artistsBefore: Int, artistsNow: Int, topArtistBefore: String?, topArtistNow: String?
    public var minutesPercent: Int? { minutesBefore > 0 ? Int(Double(minutesNow - minutesBefore) * 100.0 / Double(minutesBefore)) : nil }
}

public struct PeriodRecap: Equatable, Sendable {
    public var period: RecapPeriod
    public var start: LocalDate
    public var end: LocalDate
    public var listenedMs: Int64
    public var plays: Int
    public var topTracks: [Tally], topArtists: [Tally], topAlbums: [Tally], topGenres: [Tally]
    public var uniqueTracks: Int, uniqueArtists: Int, uniqueAlbums: Int, uniqueGenres: Int
    public var dailyMs: [(LocalDate, Int64)]
    public var monthlyMs: [Int64]
    public var hourlyMs: [Int64]
    public var activeDays: Int
    public var mostActiveDays: [(LocalDate, Int64)]
    public var newArtists: [String]
    public var newTracks: Int
    public var milestones: [String]
    public var change: PeriodChange?
    public var complete: Bool
    public var minutes: Int64 { listenedMs / 60_000 }
    public var hasListening: Bool { listenedMs >= 60_000 || plays > 0 }

    public static func == (a: PeriodRecap, b: PeriodRecap) -> Bool {
        a.period == b.period && a.start == b.start && a.end == b.end && a.listenedMs == b.listenedMs && a.plays == b.plays && a.topTracks == b.topTracks
    }
}

public enum PeriodRecaps {
    public static func weekOf(_ d: LocalDate) -> (LocalDate, LocalDate) { let s = d.plusDays(-(d.dayOfWeek - 1)); return (s, s.plusDays(6)) }
    public static func monthOf(_ d: LocalDate) -> (LocalDate, LocalDate) { let s = LocalDate(d.year, d.month, 1); return (s, s.plusMonths(1).plusDays(-1)) }
    public static func yearOf(_ d: LocalDate) -> (LocalDate, LocalDate) { (LocalDate(d.year, 1, 1), LocalDate(d.year, 12, 31)) }

    public static func range(_ p: RecapPeriod, _ d: LocalDate) -> (LocalDate, LocalDate) {
        switch p { case .day: return (d, d); case .week: return weekOf(d); case .month: return monthOf(d); case .year: return yearOf(d) }
    }

    public static func previous(_ p: RecapPeriod, _ start: LocalDate) -> LocalDate {
        switch p { case .day: return start.plusDays(-1); case .week: return start.plusDays(-7); case .month: return start.plusMonths(-1); case .year: return start.plusYears(-1) }
    }

    public static func build(_ period: RecapPeriod, anyDay: LocalDate, days: [DaySummary], today: LocalDate, previousDays: [DaySummary] = [],
                             unlocked: [(String, LocalDate)] = []) -> PeriodRecap {
        let (s, e) = range(period, anyDay)
        return span(period, s, e, days, today, previousDays, unlocked)
    }

    /// Statistics for any date range (all time or a custom range); no comparison.
    public static func buildRange(_ start: LocalDate, _ end: LocalDate, days: [DaySummary], today: LocalDate) -> PeriodRecap {
        span(.month, start, end, days, today, [], [])
    }

    private static func span(_ period: RecapPeriod, _ start: LocalDate, _ end: LocalDate, _ days: [DaySummary], _ today: LocalDate,
                             _ previousDays: [DaySummary], _ unlocked: [(String, LocalDate)]) -> PeriodRecap {
        let inside = days.filter { $0.date >= start && $0.date <= end }.sorted { $0.date < $1.date }
        func merge(_ sel: (DaySummary) -> [String: Tally]) -> [String: Tally] {
            var m: [String: Tally] = [:]
            for d in inside { for (k, t) in sel(d) { m[k] = m[k].map { $0 + t } ?? t } }
            return m
        }
        let tracks = merge(\.tracks), artists = merge(\.artists), albums = merge(\.albums), genres = merge(\.genres)
        let ms = inside.reduce(Int64(0)) { $0 + $1.listenedMs }
        var hourly = [Int64](repeating: 0, count: 24)
        for d in inside { for i in 0..<24 where i < d.hourlyMs.count { hourly[i] += d.hourlyMs[i] } }
        var byDay: [(LocalDate, Int64)] = []
        var cur = start
        while cur <= end { let c = cur; byDay.append((c, inside.first { $0.date == c }?.listenedMs ?? 0)); cur = cur.plusDays(1) }
        let monthly: [Int64] = period == .year ? (1...12).map { m in inside.filter { $0.date.month == m }.reduce(Int64(0)) { $0 + $1.listenedMs } } : []
        let active = inside.filter(\.hasListening).count
        let prev = previousDays.contains(where: \.hasListening) ? build(period, anyDay: previous(period, start), days: previousDays, today: today) : nil
        let topArtist = artists.values.max { $0.ms < $1.ms }?.label
        let change = prev.map { PeriodChange(minutesBefore: $0.minutes, minutesNow: ms / 60_000, artistsBefore: $0.uniqueArtists, artistsNow: artists.count,
                                             topArtistBefore: $0.topArtists.first?.label, topArtistNow: topArtist) }
        var milestones: [String] = []
        let minutes = ms / 60_000
        for m in [10_000, 5_000, 1_000, 500, 100] as [Int64] where minutes >= m {
            let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
            milestones.append("\(f.string(from: NSNumber(value: m)) ?? "\(m)") minutes of music"); break
        }
        if period == .week && active == 7 { milestones.append("Music every day this week") }
        if period == .month && active >= start.lengthOfMonth { milestones.append("Music every day this month") }
        var seenNew = Set<String>()
        let newArtists = inside.flatMap(\.newArtists).filter { seenNew.insert($0).inserted }
        if newArtists.count >= 5 { milestones.append("\(newArtists.count) new artists discovered") }
        for u in unlocked where u.1 >= start && u.1 <= end { milestones.append("Milestone: \(u.0)") }
        func top(_ m: [String: Tally], _ n: Int, byPlays: Bool) -> [Tally] {
            let order: (Tally, Tally) -> Bool = { a, b in
                if byPlays {
                    if a.plays != b.plays { return a.plays > b.plays }
                    if a.ms != b.ms { return a.ms > b.ms }
                    return a.key < b.key
                }
                if a.ms != b.ms { return a.ms > b.ms }
                if a.plays != b.plays { return a.plays > b.plays }
                // ties in a fixed order (dictionary order changed between redraws, so lists could swap places)
                return a.key < b.key
            }
            return Array(Array(m.values).stableSorted(by: order).prefix(n))
        }
        return PeriodRecap(period: period, start: start, end: end, listenedMs: ms, plays: inside.reduce(0) { $0 + $1.plays },
                           topTracks: top(tracks, 10, byPlays: true), topArtists: top(artists, 10, byPlays: false), topAlbums: top(albums, 10, byPlays: false),
                           topGenres: top(genres, 5, byPlays: false), uniqueTracks: tracks.count, uniqueArtists: artists.count, uniqueAlbums: albums.count,
                           uniqueGenres: genres.count, dailyMs: byDay, monthlyMs: monthly, hourlyMs: hourly, activeDays: active,
                           mostActiveDays: Array(byDay.filter { $0.1 > 0 }.stableSorted { $0.1 > $1.1 }.prefix(3)),
                           newArtists: newArtists, newTracks: inside.reduce(0) { $0 + $1.newTracks }, milestones: milestones, change: change,
                           complete: today > end)
    }
}

/// First time each artist, track, album, genre and day appears in the history. Only meaningful listens discover something.
public struct FirstHeard: Sendable {
    public var artists: [String: LocalDate] = [:]
    public var tracks: [String: LocalDate] = [:]
    public var albums: [String: LocalDate] = [:]
    public var genres: [String: LocalDate] = [:]
    public var days: Set<LocalDate> = []
    public init() {}

    public mutating func add(_ r: ListenRecord) {
        if r.listenedMs > 0 { days.insert(r.localDate) }
        guard r.meaningful else { return }
        let d = r.localDate
        func put(_ m: inout [String: LocalDate], _ k: String?) { if let k { m[k] = min(m[k] ?? d, d) } }
        put(&artists, r.artistKey); put(&tracks, r.trackKey); put(&albums, r.albumKey); put(&genres, r.genreKey)
    }

    public static func of<S: Sequence>(_ records: S) -> FirstHeard where S.Element == ListenRecord {
        var f = FirstHeard(); for r in records { f.add(r) }; return f
    }
}

/// One cell of the listening calendar: level 0 = nothing, 1–4 relative to the month's busiest day.
public struct CalendarDay: Equatable, Sendable { public let date: LocalDate; public let listenedMs: Int64; public let level: Int }

public struct CalendarMonth: Sendable { public let year: Int; public let month: Int; public let weeks: [[CalendarDay?]]; public let activeDays: Int; public let totalMs: Int64 }

public enum ListeningCalendar {
    public static func level(_ ms: Int64, _ maxMs: Int64) -> Int {
        if ms <= 0 || maxMs <= 0 { return 0 }
        return min(max(Int(1 + (ms * 4 - 1) / maxMs), 1), 4)
    }

    /// A month in weeks starting on Monday; nil cells pad the first and last week.
    public static func month(year: Int, month: Int, listenedMs: [LocalDate: Int64]) -> CalendarMonth {
        let days = (1...LocalDate.lengthOfMonth(year, month)).map { LocalDate(year, month, $0) }
        let mx = days.map { listenedMs[$0] ?? 0 }.max() ?? 0
        var cells: [CalendarDay?] = Array(repeating: nil, count: (days[0].dayOfWeek - 1 + 7) % 7)
        for d in days { let ms = listenedMs[d] ?? 0; cells.append(CalendarDay(date: d, listenedMs: ms, level: level(ms, mx))) }
        while cells.count % 7 != 0 { cells.append(nil) }
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
        return CalendarMonth(year: year, month: month, weeks: weeks, activeDays: days.filter { (listenedMs[$0] ?? 0) > 0 }.count,
                             totalMs: days.reduce(Int64(0)) { $0 + (listenedMs[$1] ?? 0) })
    }
}

/// What is known about the playing track when a listen starts.
public struct TrackSnapshot: Codable, Equatable, Sendable {
    public var trackId: UUID?, trackKey: String, title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, trackNumber: Int?, durationMs: Int64
    public init(trackId: UUID?, trackKey: String, title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, trackNumber: Int?, durationMs: Int64) {
        self.trackId = trackId; self.trackKey = trackKey; self.title = title; self.artist = artist; self.album = album
        self.albumArtist = albumArtist; self.genre = genre; self.trackNumber = trackNumber; self.durationMs = durationMs
    }
}

/// Turns playback events into listen records (port of ListenTracker.kt). Time accumulates only while
/// audio plays; each pass of a seamless loop is its own listen; the open listen can be checkpointed
/// so a killed app loses at most the time since the last checkpoint.
public final class ListenTracker {
    public struct Checkpoint: Codable, Equatable, Sendable {
        public var id: String, startedAt: Int64, offset: Int, listened: Int64, pass: Int, track: TrackSnapshot
    }
    private struct Open { let id: String; let track: TrackSnapshot; let startedAt: Int64; let offset: Int; var listened: Int64; var playingSince: Int64?; let loopPass: Int }

    private let clock: () -> Int64
    private let offset: (Int64) -> Int
    private var open: Open?

    public init(clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                offset: @escaping (Int64) -> Int = { TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: Double($0) / 1000)) }) {
        self.clock = clock; self.offset = offset
    }

    public var isOpen: Bool { open != nil }
    public var currentLoopPass: Int { open?.loopPass ?? 0 }
    public var currentTrackId: UUID? { open?.track.trackId }

    /// A new track starts: closes the previous listen with `previousEnd` and returns it.
    @discardableResult
    public func start(_ track: TrackSnapshot, playing: Bool, previousEnd: EndReason) -> ListenRecord? {
        let closed = close(previousEnd)
        open = newOpen(track, playing, 0)
        return closed
    }

    public func onPlayingChanged(_ playing: Bool) {
        guard var o = open else { return }
        let now = clock()
        if playing && o.playingSince == nil { o.playingSince = now }
        if !playing, let since = o.playingSince { o.listened += now - since; o.playingSince = nil }
        open = o
    }

    /// The loop jumped back to its start: the pass just heard is a complete listen.
    @discardableResult
    public func onLoopPass() -> ListenRecord? {
        guard let o = open else { return nil }
        let playing = o.playingSince != nil
        let closed = close(.completed)
        open = newOpen(o.track, playing, o.loopPass + 1)
        return closed
    }

    /// Closes the open listen; nil if nothing was heard.
    @discardableResult
    public func close(_ reason: EndReason) -> ListenRecord? {
        guard let o = open else { return nil }
        open = nil
        let listened = o.listened + (o.playingSince.map { clock() - $0 } ?? 0)
        if listened <= 0 { return nil }
        let dur = o.track.durationMs
        let completed = reason == .completed || (dur > 0 && listened >= dur * 9 / 10)
        // only Next within the first 20 s abandons the song as a skip
        let skipped = reason == .userNext && !completed && o.loopPass == 0 && listened < SkipRule.thresholdMs
        let t = o.track
        return ListenRecord(id: o.id, trackKey: t.trackKey, title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre,
                            startedAt: o.startedAt, utcOffsetSeconds: o.offset, listenedMs: listened, durationMs: dur, completed: completed,
                            skipped: skipped, localTrackId: t.trackId, loopPass: o.loopPass)
    }

    private func newOpen(_ track: TrackSnapshot, _ playing: Bool, _ pass: Int) -> Open {
        let now = clock()
        return Open(id: UUID().uuidString, track: track, startedAt: now, offset: offset(now), listened: 0, playingSince: playing ? now : nil, loopPass: pass)
    }

    /// The open listen (time heard so far included), or nil.
    public func checkpoint() -> Checkpoint? {
        guard let o = open else { return nil }
        let listened = o.listened + (o.playingSince.map { clock() - $0 } ?? 0)
        return Checkpoint(id: o.id, startedAt: o.startedAt, offset: o.offset, listened: listened, pass: o.loopPass, track: o.track)
    }

    /// A listen left open by an app that was killed, recorded with the time heard up to its checkpoint.
    public static func recover(_ c: Checkpoint) -> ListenRecord? {
        guard c.listened > 0 else { return nil }
        let dur = c.track.durationMs
        return ListenRecord(id: c.id, trackKey: c.track.trackKey, title: c.track.title, artist: c.track.artist, album: c.track.album,
                            albumArtist: c.track.albumArtist, genre: c.track.genre, startedAt: c.startedAt, utcOffsetSeconds: c.offset,
                            listenedMs: c.listened, durationMs: dur, completed: dur > 0 && c.listened >= dur * 9 / 10, skipped: false,
                            localTrackId: c.track.trackId, loopPass: c.pass)
    }
}
