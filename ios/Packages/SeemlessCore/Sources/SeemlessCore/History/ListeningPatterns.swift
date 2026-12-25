import Foundation

// Port of core/stats/ListeningStats.kt (DayPart, ListeningPatternAnalyzer): on-device discovery of
// time-of-day and weekday listening habits, with a cold start until there is enough history.

public enum DayPart: String, CaseIterable, Sendable {
    case morning, afternoon, evening, lateNight
    public var title: String {
        switch self { case .morning: return "Your Morning Music"; case .afternoon: return "Afternoon Favorites"; case .evening: return "Your Usual Evening Tracks"; case .lateNight: return "Late Night Listening" }
    }
    public static func of(hour: Int) -> DayPart {
        switch hour { case 5...11: return .morning; case 12...16: return .afternoon; case 17...20: return .evening; default: return .lateNight }
    }
}

public struct HistoryEntry: Sendable {
    public let trackId: UUID, timestamp: Int64, offsetSeconds: Int, listenedMs: Int64, completed: Bool, skipped: Bool
    public init(trackId: UUID, timestamp: Int64, offsetSeconds: Int, listenedMs: Int64, completed: Bool, skipped: Bool) {
        self.trackId = trackId; self.timestamp = timestamp; self.offsetSeconds = offsetSeconds; self.listenedMs = listenedMs; self.completed = completed; self.skipped = skipped
    }
}

public struct ContextualSection: Equatable, Sendable { public let key: String, title: String, subtitle: String, trackIds: [UUID] }

public enum PatternResult: Equatable, Sendable {
    case ready([ContextualSection])
    case insufficientData(meaningfulListens: Int, needed: Int, progress: Float)
}

public struct ListeningPatternAnalyzer: Sendable {
    public var halfLifeDays = 30.0, minDistinctDays = 3, minLift = 1.3, minTracksPerSection = 3, minMeaningfulListens = 20, maxTracksPerSection = 25
    public init() {}

    private static let weekdays = ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY"]

    public func analyze(_ history: [HistoryEntry], now: Int64) -> PatternResult {
        let meaningful = history.filter { !$0.skipped && ($0.completed || $0.listenedMs >= 30_000) }
        if meaningful.count < minMeaningfulListens {
            return .insufficientData(meaningfulListens: meaningful.count, needed: minMeaningfulListens, progress: Float(meaningful.count) / Float(minMeaningfulListens))
        }
        struct Key: Hashable { let track: UUID; let ctx: String }
        var weight: [Key: Double] = [:], days: [Key: Set<Int>] = [:], trackTotal: [UUID: Double] = [:], ctxTotal: [String: Double] = [:]
        var grand = 0.0
        for e in history {
            let age = max(0, Double(now - e.timestamp) / 86_400_000)
            let decay = pow(0.5, age / halfLifeDays)
            let base: Double = e.skipped ? -0.5 : (e.completed || e.listenedMs >= 30_000) ? 1 : 0
            let value = base * decay
            if value == 0 { continue }
            let date = LocalDate.of(epochMs: e.timestamp, offsetSeconds: e.offsetSeconds)
            let hour = LocalDate.hourOf(epochMs: e.timestamp, offsetSeconds: e.offsetSeconds)
            for ctx in ["part:" + DayPart.of(hour: hour).rawValue, "dow:" + Self.weekdays[date.dayOfWeek - 1]] {
                let k = Key(track: e.trackId, ctx: ctx)
                weight[k, default: 0] += value
                if value > 0 { days[k, default: []].insert(date.epochDay); ctxTotal[ctx, default: 0] += value }
            }
            if value > 0 { trackTotal[e.trackId, default: 0] += value; grand += value }
        }
        if grand <= 0 { return .insufficientData(meaningfulListens: meaningful.count, needed: minMeaningfulListens, progress: 1) }
        var sections: [ContextualSection] = []
        let contexts = DayPart.allCases.map { "part:" + $0.rawValue } + Self.weekdays.map { "dow:" + $0 }
        for ctx in contexts {
            let ctxShare = (ctxTotal[ctx] ?? 0) / grand
            if ctxShare <= 0 { continue }
            var scored: [(UUID, Double)] = []
            for (track, total) in trackTotal {
                let k = Key(track: track, ctx: ctx)
                guard let w = weight[k], w > 0, (days[k]?.count ?? 0) >= minDistinctDays else { continue }
                let share = (w + ctxShare) / (total + 1)
                let lift = share / ctxShare
                if lift >= minLift { scored.append((track, w * lift)) }
            }
            guard scored.count >= minTracksPerSection else { continue }
            let ids = scored.sorted { $0.1 > $1.1 }.prefix(maxTracksPerSection).map(\.0)
            if ctx.hasPrefix("dow:") {
                let name = String(ctx.dropFirst(4)).lowercased().capitalized
                sections.append(ContextualSection(key: ctx, title: "Your \(name)s", subtitle: "What you keep coming back to on \(name)s", trackIds: Array(ids)))
            } else {
                let p = DayPart(rawValue: String(ctx.dropFirst(5)))!
                let sub: String
                switch p {
                case .morning: sub = "Tracks you reach for between 5 and 11 am"
                case .afternoon: sub = "Your midday and afternoon regulars"
                case .evening: sub = "What usually plays from 5 to 9 pm"
                case .lateNight: sub = "Your after-9 pm listening"
                }
                sections.append(ContextualSection(key: ctx, title: p.title, subtitle: sub, trackIds: Array(ids)))
            }
        }
        return .ready(sections)
    }
}
