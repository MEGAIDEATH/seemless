import Foundation

/// Loop statistics from what was actually recorded — nothing estimated or invented.
///
/// Every pass of a seamless loop is stored as its own listen (`loopPass` 0 is the first play to the
/// loop's end, 1, 2… are repetitions), with the time really heard. So repetitions and time spent in
/// repetitions are known for all history. Which loop played, and whether it was a manual or a detected
/// loop, is recorded from Seemless 1.2.1+ (schema 3) on; older repetitions count as "not recorded".
public struct LoopStatistics: Equatable, Sendable {
    public struct Song: Equatable, Sendable, Identifiable {
        public var id: String { trackKey }
        public let trackKey: String
        public let title: String
        public let artist: String?
        public let localTrackId: UUID?
        public let repetitions: Int
        public let loopedMs: Int64
        public let lastLoopedAt: Int64
    }
    public struct Bucket: Equatable, Sendable, Identifiable {
        public var id: LocalDate { start }
        public let start: LocalDate
        public let label: String
        public let repetitions: Int
        public let loopedMs: Int64
    }

    public var repetitions = 0
    public var loopedMs: Int64 = 0
    public var songsLooped = 0
    public var daysWithLoops = 0
    public var mostLooped: [Song] = []
    public var recentlyLooped: [Song] = []
    /// Mean time heard per repetition.
    public var averageRepetitionMs: Int64?
    /// Mean repetitions on a day with loops.
    public var averageRepetitionsPerDay: Double?
    public var manualRepetitions = 0
    public var detectedRepetitions = 0
    public var unrecordedSourceRepetitions = 0
    public var daily: [Bucket] = []
    public var weekly: [Bucket] = []
    public var monthly: [Bucket] = []
    /// The first day of listening history, and the first day loop sources were recorded.
    public var historyStarts: LocalDate?
    public var sourceTrackingStarts: LocalDate?
    // saved loops
    public var savedLoops = 0
    public var savedManual = 0
    public var savedDetected = 0
    public var averageSavedLoopMs: Int64?
    public var longestSavedLoopMs: Int64?

    public init() {}

    public static func compute(records: [ListenRecord], loops: [SavedLoop], today: LocalDate, days: Int = 14, weeks: Int = 12, months: Int = 12) -> LoopStatistics {
        var s = LoopStatistics()
        s.historyStarts = records.map(\.localDate).min()
        let reps = records.filter { $0.loopPass > 0 && $0.listenedMs > 0 }
        s.repetitions = reps.count
        s.loopedMs = reps.reduce(0) { $0 + $1.listenedMs }
        s.sourceTrackingStarts = reps.filter { $0.loopSource != nil }.map(\.localDate).min()
        let loopsById = Dictionary(loops.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for r in reps {
            let source: String = r.loopSource ?? r.loopId.flatMap({ loopsById[$0] }).map({ $0.origin == .manual ? "manual" : "detected" }) ?? "unknown"
            switch source {
            case "manual": s.manualRepetitions += 1
            case "detected": s.detectedRepetitions += 1
            default: s.unrecordedSourceRepetitions += 1
            }
        }
        var bySong: [String: (r: ListenRecord, n: Int, ms: Int64, last: Int64)] = [:]
        for r in reps {
            if let x = bySong[r.trackKey] {
                bySong[r.trackKey] = (r.startedAt > x.last ? r : x.r, x.n + 1, x.ms + r.listenedMs, max(x.last, r.startedAt))
            } else { bySong[r.trackKey] = (r, 1, r.listenedMs, r.startedAt) }
        }
        let songs = bySong.map { k, v in Song(trackKey: k, title: v.r.title, artist: v.r.artist, localTrackId: v.r.localTrackId, repetitions: v.n, loopedMs: v.ms, lastLoopedAt: v.last) }
        s.songsLooped = songs.count
        s.mostLooped = Array(songs.sorted { $0.repetitions != $1.repetitions ? $0.repetitions > $1.repetitions : $0.trackKey < $1.trackKey }.prefix(10))
        s.recentlyLooped = Array(songs.sorted { $0.lastLoopedAt != $1.lastLoopedAt ? $0.lastLoopedAt > $1.lastLoopedAt : $0.trackKey < $1.trackKey }.prefix(10))
        if !reps.isEmpty { s.averageRepetitionMs = s.loopedMs / Int64(reps.count) }
        var perDay: [LocalDate: (Int, Int64)] = [:]
        for r in reps { let d = r.localDate; let x = perDay[d] ?? (0, 0); perDay[d] = (x.0 + 1, x.1 + r.listenedMs) }
        s.daysWithLoops = perDay.count
        if !perDay.isEmpty { s.averageRepetitionsPerDay = Double(reps.count) / Double(perDay.count) }

        func sum(_ from: LocalDate, _ to: LocalDate) -> (Int, Int64) {
            var n = 0, ms: Int64 = 0
            for (d, v) in perDay where d >= from && d < to { n += v.0; ms += v.1 }
            return (n, ms)
        }
        let fmtDay: (LocalDate) -> String = { String(format: "%02ld/%02ld", $0.day, $0.month) }
        s.daily = (0..<days).reversed().map { i in
            let d = today.plusDays(-i); let v = sum(d, d.plusDays(1))
            return Bucket(start: d, label: fmtDay(d), repetitions: v.0, loopedMs: v.1)
        }
        let monday = today.plusDays(-(today.dayOfWeek - 1))
        s.weekly = (0..<weeks).reversed().map { i in
            let d = monday.plusDays(-7 * i); let v = sum(d, d.plusDays(7))
            return Bucket(start: d, label: fmtDay(d), repetitions: v.0, loopedMs: v.1)
        }
        let first = LocalDate(today.year, today.month, 1)
        s.monthly = (0..<months).reversed().map { i in
            let d = first.plusMonths(-i); let v = sum(d, d.plusMonths(1))
            return Bucket(start: d, label: String(format: "%02ld/%04ld", d.month, d.year), repetitions: v.0, loopedMs: v.1)
        }
        s.savedLoops = loops.count
        s.savedManual = loops.filter { $0.origin == .manual }.count
        s.savedDetected = loops.count - s.savedManual
        let lengths = loops.filter { $0.sampleRate > 0 && $0.endFrame > $0.startFrame }.map { ($0.endFrame - $0.startFrame) * 1000 / Int64($0.sampleRate) }
        if !lengths.isEmpty { s.averageSavedLoopMs = lengths.reduce(0, +) / Int64(lengths.count); s.longestSavedLoopMs = lengths.max() }
        return s
    }
}
