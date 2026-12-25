import Foundation

// Port of core/recap/Achievements.kt: same ids, titles, descriptions, measures and targets. Each
// unlock date is the day the threshold was actually crossed, and a stored unlock never moves.

public enum AchievementCategory: String, CaseIterable, Codable, Sendable {
    case time, plays, artists, tracks, albums, genres, days, recaps, seamless, collection
    public var title: String {
        switch self {
        case .time: return "Listening time"
        case .plays: return "Songs played"
        case .artists: return "Artists"
        case .tracks: return "Songs explored"
        case .albums: return "Albums"
        case .genres: return "Genres"
        case .days: return "Listening days"
        case .recaps: return "Recaps"
        case .seamless: return "Seamless loops"
        case .collection: return "Collection"
        }
    }
}

public enum AchievementMeasure: String, Codable, Sendable {
    case minutes, plays, artists, tracks, albums, genres, days, streak
    case dayRecap, weekRecap, monthRecap, yearRecap, yearComparison
    case seamlessTracks, loopPasses, library
}

public struct AchievementDef: Equatable, Identifiable, Sendable {
    public let id: String, title: String, description: String, category: AchievementCategory, measure: AchievementMeasure, target: Int
}

public struct AchievementState: Equatable, Identifiable, Sendable {
    public let def: AchievementDef
    public let progress: Int
    public let unlockedAt: LocalDate?
    public var id: String { def.id }
    public var unlocked: Bool { unlockedAt != nil }
    public var fraction: Float { unlocked ? 1 : min(max(Float(progress) / Float(def.target), 0), 1) }
}

public struct AchievementInputs: Sendable {
    public var dailyMs: [LocalDate: Int64]
    public var firstHeard: FirstHeard
    /// Date each seamless loop was saved (one per track).
    public var seamlessSavedDates: [LocalDate]
    public var today: LocalDate
    public var dailyPlays: [LocalDate: Int]
    public var dailyLoopPasses: [LocalDate: Int]
    public var librarySize: Int
    public init(dailyMs: [LocalDate: Int64], firstHeard: FirstHeard, seamlessSavedDates: [LocalDate], today: LocalDate,
                dailyPlays: [LocalDate: Int] = [:], dailyLoopPasses: [LocalDate: Int] = [:], librarySize: Int = 0) {
        self.dailyMs = dailyMs; self.firstHeard = firstHeard; self.seamlessSavedDates = seamlessSavedDates; self.today = today
        self.dailyPlays = dailyPlays; self.dailyLoopPasses = dailyLoopPasses; self.librarySize = librarySize
    }

    /// Builds the inputs from listen records, as the Android DAO queries do.
    public static func from(records: [ListenRecord], seamlessSavedDates: [LocalDate], today: LocalDate, librarySize: Int) -> AchievementInputs {
        var ms: [LocalDate: Int64] = [:], plays: [LocalDate: Int] = [:], passes: [LocalDate: Int] = [:]
        for r in records {
            let d = r.localDate
            ms[d, default: 0] += r.listenedMs
            if r.meaningful { plays[d, default: 0] += 1 }
            if r.loopPass > 0 { passes[d, default: 0] += 1 }
        }
        return AchievementInputs(dailyMs: ms, firstHeard: FirstHeard.of(records), seamlessSavedDates: seamlessSavedDates, today: today,
                                 dailyPlays: plays, dailyLoopPasses: passes, librarySize: librarySize)
    }
}

public enum Achievements {
    private static func d(_ id: String, _ t: String, _ desc: String, _ c: AchievementCategory, _ m: AchievementMeasure, _ n: Int) -> AchievementDef {
        AchievementDef(id: id, title: t, description: desc, category: c, measure: m, target: n)
    }

    public static let all: [AchievementDef] = [
        d("min-2500", "First Steps", "Listen for 2,500 minutes", .time, .minutes, 2_500),
        d("min-5000", "Listener", "Listen for 5,000 minutes", .time, .minutes, 5_000),
        d("min-10000", "Dedicated", "Listen for 10,000 minutes", .time, .minutes, 10_000),
        d("min-25000", "Silver", "Listen for 25,000 minutes", .time, .minutes, 25_000),
        d("min-50000", "Gold", "Listen for 50,000 minutes", .time, .minutes, 50_000),
        d("min-75000", "Platinum", "Listen for 75,000 minutes", .time, .minutes, 75_000),
        d("min-100000", "Legendary", "Listen for 100,000 minutes", .time, .minutes, 100_000),
        d("play-250", "First Discovery", "Play 250 songs", .plays, .plays, 250),
        d("play-500", "Rising Listener", "Play 500 songs", .plays, .plays, 500),
        d("play-1000", "Regular Listener", "Play 1,000 songs", .plays, .plays, 1_000),
        d("play-2500", "Dedicated Listener", "Play 2,500 songs", .plays, .plays, 2_500),
        d("play-5000", "Collector", "Play 5,000 songs", .plays, .plays, 5_000),
        d("play-10000", "Enthusiast", "Play 10,000 songs", .plays, .plays, 10_000),
        d("play-15000", "Veteran", "Play 15,000 songs", .plays, .plays, 15_000),
        d("play-20000", "Legendary Player", "Play 20,000 songs", .plays, .plays, 20_000),
        d("art-100", "First Explorer", "Listen to 100 different artists", .artists, .artists, 100),
        d("art-250", "Explorer", "Listen to 250 artists", .artists, .artists, 250),
        d("art-500", "Adventurer", "Listen to 500 artists", .artists, .artists, 500),
        d("art-1000", "Connoisseur", "Listen to 1,000 artists", .artists, .artists, 1_000),
        d("art-1500", "Music Encyclopaedia", "Listen to 1,500 artists", .artists, .artists, 1_500),
        d("art-2000", "Legendary Explorer", "Listen to 2,000 artists", .artists, .artists, 2_000),
        d("trk-100", "Hundred Songs", "Listen to 100 different songs", .tracks, .tracks, 100),
        d("trk-500", "Deep Shelves", "Listen to 500 different songs", .tracks, .tracks, 500),
        d("trk-1000", "Thousand Songs", "Listen to 1,000 different songs", .tracks, .tracks, 1_000),
        d("trk-5000", "Bottomless Crate", "Listen to 5,000 different songs", .tracks, .tracks, 5_000),
        d("alb-10", "Ten Albums", "Explore 10 different albums", .albums, .albums, 10),
        d("alb-25", "Crate Digger", "Explore 25 albums", .albums, .albums, 25),
        d("alb-50", "Record Shelf", "Explore 50 albums", .albums, .albums, 50),
        d("alb-100", "Hundred Albums", "Explore 100 albums", .albums, .albums, 100),
        d("gen-5", "Genre Curious", "Listen to music from 5 genres", .genres, .genres, 5),
        d("gen-10", "Genre Explorer", "Listen to music from 10 genres", .genres, .genres, 10),
        d("gen-25", "Genre Atlas", "Listen to music from 25 genres", .genres, .genres, 25),
        d("day-7", "A Week of Music", "Listen on 7 different days", .days, .days, 7),
        d("day-30", "Thirty Days", "Listen on 30 different days", .days, .days, 30),
        d("day-100", "Hundred Days", "Listen on 100 different days", .days, .days, 100),
        d("day-365", "Year-Round", "Listen on 365 different days", .days, .days, 365),
        d("streak-7", "Seven Straight", "Listen on 7 days in a row", .days, .streak, 7),
        d("streak-30", "Unbroken", "Listen on 30 days in a row", .days, .streak, 30),
        d("streak-100", "Hundred in a Row", "Listen on 100 days in a row", .days, .streak, 100),
        d("rec-day", "Dear Diary", "Complete your first daily recap", .recaps, .dayRecap, 1),
        d("rec-week", "First Week Recap", "Complete your first weekly recap", .recaps, .weekRecap, 1),
        d("rec-month", "First Month Recap", "Complete your first monthly recap", .recaps, .monthRecap, 1),
        d("rec-year", "First Year Recap", "Complete your first yearly recap", .recaps, .yearRecap, 1),
        d("rec-compare", "Then and Now", "Complete two yearly recaps to compare", .recaps, .yearComparison, 2),
        d("loop-1", "First Loop", "Save your first seamless loop", .seamless, .seamlessTracks, 1),
        d("loop-10", "Endless", "Have seamless loops for 10 songs", .seamless, .seamlessTracks, 10),
        d("loop-50", "Loop Library", "Have seamless loops for 50 songs", .seamless, .seamlessTracks, 50),
        d("loop-100", "Infinite Shelf", "Have seamless loops for 100 songs", .seamless, .seamlessTracks, 100),
        d("loop-500", "Ouroboros", "Have seamless loops for 500 songs", .seamless, .seamlessTracks, 500),
        d("pass-1000", "Round and Round", "Hear 1,000 seamless loop passes", .seamless, .loopPasses, 1_000),
        d("lib-100", "Starter Shelf", "Build a library of 100 songs", .collection, .library, 100),
        d("lib-500", "Growing Collection", "Build a library of 500 songs", .collection, .library, 500),
        d("lib-1000", "Thousand-Song Library", "Build a library of 1,000 songs", .collection, .library, 1_000),
        d("lib-5000", "Archive", "Build a library of 5,000 songs", .collection, .library, 5_000),
    ]

    /// A day counts towards listening days when at least a minute was heard.
    private static let dayMs: Int64 = 60_000

    public static func evaluate(_ inputs: AchievementInputs, stored: [String: LocalDate]) -> [AchievementState] {
        let days = inputs.dailyMs.filter { $0.value >= dayMs }.keys.sorted()
        var cumulative: [(LocalDate, Int64)] = []
        var acc: Int64 = 0
        for (date, ms) in inputs.dailyMs.sorted(by: { $0.key < $1.key }) { acc += ms; cumulative.append((date, acc / 60_000)) }
        let totalMinutes = acc / 60_000
        func crossed(_ n: Int, _ dates: [LocalDate]) -> LocalDate? { let s = dates.sorted(); return n >= 1 && n <= s.count ? s[n - 1] : nil }
        func cumulativeCount(_ perDay: [LocalDate: Int], _ n: Int) -> (Int, LocalDate?) {
            var sum = 0; var at: LocalDate?
            for (date, k) in perDay.sorted(by: { $0.key < $1.key }) { sum += k; if at == nil && sum >= n { at = date } }
            return (sum, at)
        }
        let (streakNow, streakDates) = streaks(days)
        func recapDates(_ kind: AchievementMeasure) -> [LocalDate] {
            if kind == .dayRecap { return days.map { $0.plusDays(1) }.filter { $0 <= inputs.today } }
            var seen = Set<LocalDate>(), ends: [LocalDate] = []
            for day in days {
                let p: (LocalDate, LocalDate)
                switch kind {
                case .weekRecap: p = PeriodRecaps.weekOf(day)
                case .monthRecap: p = PeriodRecaps.monthOf(day)
                default: p = PeriodRecaps.yearOf(day)
                }
                if seen.insert(p.0).inserted { ends.append(p.1.plusDays(1)) }
            }
            return ends.filter { $0 <= inputs.today }
        }
        let fh = inputs.firstHeard
        return all.map { def in
            let progress: Int, reached: LocalDate?
            switch def.measure {
            case .minutes: progress = Int(totalMinutes); reached = cumulative.first { $0.1 >= Int64(def.target) }?.0
            case .artists: progress = fh.artists.count; reached = crossed(def.target, Array(fh.artists.values))
            case .tracks: progress = fh.tracks.count; reached = crossed(def.target, Array(fh.tracks.values))
            case .albums: progress = fh.albums.count; reached = crossed(def.target, Array(fh.albums.values))
            case .genres: progress = fh.genres.count; reached = crossed(def.target, Array(fh.genres.values))
            case .days: progress = days.count; reached = def.target <= days.count ? days[def.target - 1] : nil
            case .streak: progress = streakNow; reached = streakDates[def.target]
            case .dayRecap, .weekRecap, .monthRecap, .yearRecap: let r = recapDates(def.measure); progress = r.count; reached = r.min()
            case .yearComparison: let r = recapDates(.yearRecap); progress = r.count; reached = crossed(def.target, r)
            case .seamlessTracks: progress = inputs.seamlessSavedDates.count; reached = crossed(def.target, inputs.seamlessSavedDates)
            case .plays: (progress, reached) = cumulativeCount(inputs.dailyPlays, def.target)
            case .loopPasses: (progress, reached) = cumulativeCount(inputs.dailyLoopPasses, def.target)
            case .library: progress = inputs.librarySize; reached = inputs.librarySize >= def.target ? inputs.today : nil
            }
            return AchievementState(def: def, progress: progress, unlockedAt: stored[def.id] ?? reached)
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

    /// Unlocks not yet stored: insert-only, so an unlock is never duplicated or moved.
    public static func newUnlocks(_ states: [AchievementState], stored: [String: LocalDate]) -> [AchievementState] {
        states.filter { $0.unlocked && stored[$0.def.id] == nil }
    }
}
