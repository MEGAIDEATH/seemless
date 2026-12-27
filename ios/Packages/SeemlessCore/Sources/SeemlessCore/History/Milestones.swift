import Foundation

/// Long-term listening goals. Each series has tiers that get harder; the date of a milestone is the day
/// its goal was really reached, and one that was earned is never taken back or moved.
///
/// Everything is counted from genuine listens (`ListenRecord.genuine`): at least 30 seconds or half of
/// the song, not skipped, not a repetition made by a loop, each listen once. The size of the library does
/// not count: it is shown as a statistic. Documented in ios/MILESTONES.md.
public enum MilestoneSeries: String, CaseIterable, Codable, Sendable {
    case time, songs, artists, albums, completedAlbums, dedication, plays, days, streak, genres, loops, loopPasses

    public var title: String {
        switch self {
        case .time: return "Listening Time"
        case .songs: return "Music Explorer"
        case .artists: return "Artist Explorer"
        case .albums: return "Album Explorer"
        case .completedAlbums: return "Album Completion"
        case .dedication: return "Dedicated Listener"
        case .plays: return "Songs Played"
        case .days: return "Days of Music"
        case .streak: return "Unbroken"
        case .genres: return "Genre Explorer"
        case .loops: return "Loop Maker"
        case .loopPasses: return "Round and Round"
        }
    }
    /// The word under a badge's number.
    public var unit: String {
        switch self {
        case .time: return "Minutes"
        case .songs: return "Songs"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .completedAlbums: return "Full Albums"
        case .dedication: return "Loyal Artists"
        case .plays: return "Plays"
        case .days: return "Days"
        case .streak: return "Days in a Row"
        case .genres: return "Genres"
        case .loops: return "Loops"
        case .loopPasses: return "Repetitions"
        }
    }
    /// What counts, in plain words.
    public var explanation: String {
        switch self {
        case .time: return "Minutes of music heard, without repetitions made by a loop."
        case .songs: return "Different songs you really listened to."
        case .artists: return "Different artists you really listened to."
        case .albums: return "Albums you heard at least three songs of."
        case .completedAlbums: return "Albums in your library, of four songs or more, that you heard from the first song to the last."
        case .dedication: return "Artists you came back to in at least three different months."
        case .plays: return "Songs played for at least 30 seconds or half their length."
        case .days: return "Days with music."
        case .streak: return "Days with music, one after the other."
        case .genres: return "Different genres you really listened to."
        case .loops: return "Songs you saved a seamless loop for."
        case .loopPasses: return "Times a seamless loop went round."
        }
    }
    /// Ids that existed as achievements keep their id, so what was earned then counts here.
    var prefix: String {
        switch self {
        case .time: return "min"; case .songs: return "trk"; case .artists: return "art"; case .albums: return "albx"; case .completedAlbums: return "full"
        case .dedication: return "loyal"; case .plays: return "play"; case .days: return "day"; case .streak: return "streak"; case .genres: return "gen"
        case .loops: return "loop"; case .loopPasses: return "pass"
        }
    }
    var targets: [Int] {
        switch self {
        case .time: return [2_500, 10_000, 25_000, 50_000, 100_000, 150_000, 250_000]
        case .songs: return [250, 500, 1_000, 2_500, 5_000, 7_500, 10_000]
        case .artists: return [50, 100, 250, 500, 1_000, 1_500, 2_000]
        case .albums: return [10, 25, 50, 100, 250, 500, 1_000]
        case .completedAlbums: return [1, 10, 25, 50, 100, 250, 500]
        case .dedication: return [5, 10, 25, 50, 100, 200]
        case .plays: return [1_000, 2_500, 5_000, 10_000, 20_000, 50_000]
        case .days: return [30, 100, 365, 730, 1_095]
        case .streak: return [7, 30, 100, 365]
        case .genres: return [10, 25, 50]
        case .loops: return [10, 50, 100, 500]
        case .loopPasses: return [1_000, 10_000]
        }
    }
}

public struct Milestone: Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let series: MilestoneSeries
    public let target: Int
    /// 0 for the first goal of its series.
    public let tier: Int
    public var number: String { Milestones.format(target) }
    /// "1,000 Songs".
    public var label: String { "\(number) \(target == 1 ? series.unit.replacingOccurrences(of: "Albums", with: "Album") : series.unit)" }
}

public struct MilestoneState: Equatable, Identifiable, Sendable {
    public let milestone: Milestone
    public let progress: Int
    public let reachedOn: LocalDate?
    public var id: String { milestone.id }
    public var reached: Bool { reachedOn != nil }
    public var fraction: Double { reached ? 1 : min(max(Double(progress) / Double(milestone.target), 0), 1) }
}

/// An achievement from an earlier version that is no longer a goal. Those already earned stay.
public struct EarlierMilestone: Equatable, Identifiable, Sendable {
    public let id: String, title: String, reachedOn: LocalDate
}

public struct MilestoneInputs: Sendable {
    public var records: [ListenRecord]
    /// Album key → the keys of its songs in the library.
    public var libraryAlbums: [String: Set<String>]
    /// The day each seamless loop was saved (one per song).
    public var loopDates: [LocalDate]
    public init(records: [ListenRecord], libraryAlbums: [String: Set<String>] = [:], loopDates: [LocalDate] = []) {
        self.records = records; self.libraryAlbums = libraryAlbums; self.loopDates = loopDates
    }
    /// Songs of each album in the library, keyed as listens are.
    public static func albums(_ tracks: [Track]) -> [String: Set<String>] {
        var m: [String: Set<String>] = [:]
        for t in tracks {
            guard let k = TextKey.album(t.albumArtist ?? t.artist, t.album) else { continue }
            m[k, default: []].insert(TextKey.track(t.artist ?? t.albumArtist, t.title))
        }
        return m
    }
}

public enum Milestones {
    public static let all: [Milestone] = MilestoneSeries.allCases.flatMap { s in
        s.targets.enumerated().map { Milestone(id: "\(s.prefix)-\($1)", series: s, target: $1, tier: $0) }
    }

    /// Titles of achievements that are not goals any more.
    static let earlier: [String: String] = [
        "min-5000": "5,000 Minutes", "min-75000": "75,000 Minutes", "play-250": "First Discovery", "play-500": "Rising Listener", "play-15000": "Veteran",
        "trk-100": "Hundred Songs", "alb-10": "Ten Albums", "alb-25": "Crate Digger", "alb-50": "Record Shelf", "alb-100": "Hundred Albums",
        "gen-5": "Genre Curious", "day-7": "A Week of Music", "rec-day": "Dear Diary", "rec-week": "First Week Recap", "rec-month": "First Month Recap",
        "rec-year": "First Year Recap", "rec-compare": "Then and Now", "loop-1": "First Loop", "lib-100": "Starter Shelf", "lib-500": "Growing Collection",
        "lib-1000": "Thousand-Song Library", "lib-5000": "Archive",
    ]

    public static func format(_ n: Int) -> String {
        var s = "", d = String(n)
        while d.count > 3 { s = "," + d.suffix(3) + s; d.removeLast(3) }
        return d + s
    }

    /// Earned earlier, newest first.
    public static func earlier(_ stored: [String: LocalDate]) -> [EarlierMilestone] {
        stored.compactMap { id, d in earlier[id].map { EarlierMilestone(id: id, title: $0, reachedOn: d) } }
            .sorted { $0.reachedOn != $1.reachedOn ? $0.reachedOn > $1.reachedOn : $0.id < $1.id }
    }

    /// A readable name for any stored id (recaps list what was reached in a period).
    public static func title(_ id: String) -> String? { all.first { $0.id == id }.map { "\($0.series.title): \($0.label)" } ?? earlier[id] }

    public static func evaluate(_ i: MilestoneInputs, stored: [String: LocalDate]) -> [MilestoneState] {
        // for each series: the days on which its count went up by one (or, for time, how far it was)
        var firstSong: [String: LocalDate] = [:], firstArtist: [String: LocalDate] = [:], firstGenre: [String: LocalDate] = [:]
        var albumSongs: [String: [String: LocalDate]] = [:], artistMonths: [String: [Int: LocalDate]] = [:]
        var perDay: [LocalDate: Int64] = [:], plays: [LocalDate] = [], passes: [LocalDate] = []
        var seen = Set<String>()
        func first(_ m: inout [String: LocalDate], _ k: String, _ d: LocalDate) { m[k] = min(m[k] ?? d, d) }
        for r in i.records where seen.insert(r.id).inserted {
            let d = r.localDate
            if r.loopPass > 0 { if r.completed { passes.append(d) }; continue }
            perDay[d, default: 0] += r.listenedMs
            guard r.genuine else { continue }
            plays.append(d)
            first(&firstSong, r.trackKey, d)
            if let k = r.genreKey { first(&firstGenre, k, d) }
            if let k = r.albumKey { first(&albumSongs[k, default: [:]], r.trackKey, d) }
            if let k = r.artistKey {
                first(&firstArtist, k, d)
                let c = d.components, month = c.year * 12 + c.month
                artistMonths[k, default: [:]][month] = min(artistMonths[k]?[month] ?? d, d)
            }
        }
        let explored = albumSongs.compactMap { k, songs -> LocalDate? in
            let need = min(3, max(1, i.libraryAlbums[k]?.count ?? 3))
            let dates = songs.values.sorted()
            return dates.count >= need ? dates[need - 1] : nil
        }
        let completed = i.libraryAlbums.compactMap { k, songs -> LocalDate? in
            guard songs.count >= 4, let heard = albumSongs[k] else { return nil }
            let dates = songs.compactMap { heard[$0] }
            return dates.count == songs.count ? dates.max() : nil
        }
        let loyal = artistMonths.values.compactMap { m -> LocalDate? in m.count >= 3 ? m.values.sorted()[2] : nil }
        let days = perDay.filter { $0.value >= 60_000 }.keys.sorted()
        let (longest, streakDays) = streaks(days)
        var sum: Int64 = 0
        let minutes = perDay.sorted { $0.key < $1.key }.map { d, ms -> (LocalDate, Int) in sum += ms; return (d, Int(sum / 60_000)) }

        let events: [MilestoneSeries: [LocalDate]] = [
            .songs: Array(firstSong.values), .artists: Array(firstArtist.values), .albums: explored, .completedAlbums: completed, .dedication: loyal,
            .plays: plays, .days: days, .genres: Array(firstGenre.values), .loops: i.loopDates, .loopPasses: passes,
        ].mapValues { $0.sorted() }
        return all.map { m in
            let progress: Int, on: LocalDate?
            switch m.series {
            case .time: progress = minutes.last?.1 ?? 0; on = minutes.first { $0.1 >= m.target }?.0
            case .streak: progress = longest; on = streakDays[m.target]
            default: let e = events[m.series] ?? []; progress = e.count; on = e.count >= m.target ? e[m.target - 1] : nil
            }
            return MilestoneState(milestone: m, progress: progress, reachedOn: stored[m.id] ?? on)
        }
    }

    /// Longest run so far and, for each run length, the first day it was reached.
    static func streaks(_ days: [LocalDate]) -> (Int, [Int: LocalDate]) {
        var first: [Int: LocalDate] = [:]
        var run = 0, best = 0
        var prev: LocalDate?
        for d in days {
            run = (prev.map { $0.plusDays(1) == d } ?? false) ? run + 1 : 1
            if run > best { for k in (best + 1)...run where first[k] == nil { first[k] = d }; best = run }
            prev = d
        }
        return (best, first)
    }

    /// Reached and not stored yet: insert-only, so a milestone is never earned twice or moved.
    public static func newlyReached(_ states: [MilestoneState], stored: [String: LocalDate]) -> [MilestoneState] {
        states.filter { $0.reached && stored[$0.id] == nil }
    }

    /// For Account: what was reached last, then what is closest, `count` in all.
    public static func featured(_ states: [MilestoneState], count: Int = 8) -> [MilestoneState] {
        // of each series only the highest badge
        var best: [MilestoneSeries: MilestoneState] = [:]
        for s in states where s.reached { if (best[s.milestone.series]?.milestone.tier ?? -1) < s.milestone.tier { best[s.milestone.series] = s } }
        let reached = best.values.sorted { a, b in a.reachedOn! != b.reachedOn! ? a.reachedOn! > b.reachedOn! : a.milestone.target > b.milestone.target }
        return Array((reached + next(states)).prefix(count))
    }

    /// The next goal of each series, closest first.
    public static func next(_ states: [MilestoneState]) -> [MilestoneState] {
        var open: [MilestoneSeries: MilestoneState] = [:]
        for s in states where !s.reached && open[s.milestone.series] == nil { open[s.milestone.series] = s }
        return open.values.sorted { a, b in a.fraction != b.fraction ? a.fraction > b.fraction : a.id < b.id }
    }
}
