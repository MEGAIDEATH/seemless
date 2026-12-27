import Foundation

/// Listening history, the open (in-progress) listen and the scrobble queue, kept beside the library
/// in their own files so the library document stays small. Writes are atomic; an unreadable file is
/// kept aside, never overwritten. A record is stored once (by id), so recovery or repeated callbacks
/// cannot double-count a listen.
///
/// The history only grows, so writing all of it after every song would cost more every month. New
/// listens go into a small companion file at once; the full file is rewritten only now and then
/// (`fullSaveEvery` listens, when the app leaves the foreground, or before a backup).
public final class HistoryStore {
    public let directory: URL
    public private(set) var records: [ListenRecord] = []
    public private(set) var openListen: ListenTracker.Checkpoint?
    public var scrobbleQueue = ScrobbleQueue() { didSet { queueChanged = true } }
    private var ids = Set<String>()
    public static let fullSaveEvery = 50
    /// Listens that are not in the full history file yet.
    private var recent: [ListenRecord] = []
    private var needsFullSave = false
    private var queueChanged = false
    /// Set by a save job that failed: the next one writes everything again.
    private let lastSaveFailed = AtomicInt64(0)

    private var historyURL: URL { directory.appendingPathComponent("history.json") }
    private var recentURL: URL { directory.appendingPathComponent("history-recent.json") }
    private var openURL: URL { directory.appendingPathComponent("open-listen.json") }
    private var queueURL: URL { directory.appendingPathComponent("scrobble-queue.json") }

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        records = Self.load([ListenRecord].self, historyURL, directory) ?? []
        ids = Set(records.map(\.id))
        for r in Self.load([ListenRecord].self, recentURL, directory) ?? [] where ids.insert(r.id).inserted { records.append(r); recent.append(r) }
        openListen = Self.load(ListenTracker.Checkpoint.self, openURL, directory)
        scrobbleQueue = Self.load(ScrobbleQueue.self, queueURL, directory) ?? ScrobbleQueue()
        queueChanged = false
    }

    private static func load<T: Decodable>(_ t: T.Type, _ url: URL, _ dir: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try JSONDecoder.seemless.decode(T.self, from: data) } catch {
            try? FileManager.default.copyItem(at: url, to: dir.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            return nil
        }
    }

    /// Adds a finished listen; false when it was already stored.
    @discardableResult
    public func add(_ r: ListenRecord) -> Bool {
        guard r.listenedMs > 0, ids.insert(r.id).inserted else { return false }
        records.append(r)
        recent.append(r)
        return true
    }

    public func setOpen(_ c: ListenTracker.Checkpoint?) { openListen = c }

    /// Replaces every record (restoring a backup); duplicates by id are kept once.
    public func replaceAll(_ list: [ListenRecord]) {
        records = []; ids = []; recent = []; needsFullSave = true
        for r in list where ids.insert(r.id).inserted { records.append(r) }
    }

    /// Records a listen left open by an app that was killed (once).
    public func recoverOpenListen() -> ListenRecord? {
        guard let c = openListen else { return nil }
        openListen = nil
        guard let r = ListenTracker.recover(c), add(r) else { return nil }
        return r
    }

    public func clear() { records = []; ids = []; recent = []; needsFullSave = true; openListen = nil }

    public func save() throws { try saveJob(full: true)() }

    /// What has to be written now, ready to run on another thread. Jobs must run in the order they were made.
    public func saveJob(full requested: Bool) -> () throws -> Void {
        let failed = lastSaveFailed
        let full = requested || needsFullSave || recent.count >= Self.fullSaveEvery || failed.value == 1
        let all = full ? records : [], new = recent, open = openListen
        let queue = full || queueChanged ? scrobbleQueue : nil
        let historyURL = historyURL, recentURL = recentURL, openURL = openURL, queueURL = queueURL
        if full { recent = []; needsFullSave = false }
        queueChanged = false
        return {
            do {
                let e = JSONEncoder.seemless
                if full {
                    try e.encode(all).write(to: historyURL, options: .atomic)
                    try? FileManager.default.removeItem(at: recentURL)
                } else if !new.isEmpty {
                    try e.encode(new).write(to: recentURL, options: .atomic)
                }
                if let open { try e.encode(open).write(to: openURL, options: .atomic) } else { try? FileManager.default.removeItem(at: openURL) }
                if let queue { try e.encode(queue).write(to: queueURL, options: .atomic) }
                if full { failed.value = 0 }
            } catch {
                failed.value = 1
                throw error
            }
        }
    }

    // MARK: derived (all computed from records, like Android's recap repository)

    public var firstHeard: FirstHeard { FirstHeard.of(records) }

    public func daySummaries() -> [DaySummary] { Self.daySummaries(records) }

    public func recap(_ period: RecapPeriod, anyDay: LocalDate, today: LocalDate, unlocked: [(String, LocalDate)] = []) -> PeriodRecap {
        Self.recap(period, anyDay: anyDay, today: today, days: daySummaries(), unlocked: unlocked)
    }

    public func range(from start: LocalDate?, to end: LocalDate, today: LocalDate) -> PeriodRecap {
        Self.range(from: start, to: end, today: today, days: daySummaries())
    }

    // Pure versions: a screen can work the day summaries out once, off the main thread, from a copy of
    // `records`, and derive several recaps from them.

    public static func daySummaries(_ records: [ListenRecord]) -> [DaySummary] {
        let fh = FirstHeard.of(records)
        return Dictionary(grouping: records, by: \.localDate).map { DayRecapBuilder.build($0.key, records: $0.value, firstHeardArtist: fh.artists, firstHeardTrack: fh.tracks) }
            .sorted { $0.date < $1.date }
    }

    public static func recap(_ period: RecapPeriod, anyDay: LocalDate, today: LocalDate, days: [DaySummary], unlocked: [(String, LocalDate)] = []) -> PeriodRecap {
        let (s, _) = PeriodRecaps.range(period, anyDay)
        let prevStart = PeriodRecaps.previous(period, s)
        return PeriodRecaps.build(period, anyDay: anyDay, days: days.filter { $0.date >= s }, today: today,
                                  previousDays: days.filter { $0.date >= prevStart && $0.date < s }, unlocked: unlocked)
    }

    public static func range(from start: LocalDate?, to end: LocalDate, today: LocalDate, days: [DaySummary]) -> PeriodRecap {
        let s = start ?? days.first?.date ?? end
        return PeriodRecaps.buildRange(s, end, days: days.filter { $0.date >= s && $0.date <= end }, today: today)
    }

    public func calendar(year: Int, month: Int) -> CalendarMonth {
        var ms: [LocalDate: Int64] = [:]
        for r in records { ms[r.localDate, default: 0] += r.listenedMs }
        return ListeningCalendar.month(year: year, month: month, listenedMs: ms)
    }

    public func listens(on date: LocalDate) -> [ListenRecord] { records.filter { $0.localDate == date }.sorted { $0.startedAt > $1.startedAt } }

    public func achievements(seamlessSavedDates: [LocalDate], librarySize: Int, today: LocalDate, stored: [String: LocalDate]) -> [AchievementState] {
        Achievements.evaluate(AchievementInputs.from(records: records, seamlessSavedDates: seamlessSavedDates, today: today, librarySize: librarySize), stored: stored)
    }

    public var years: [Int] { Array(Set(records.map { $0.localDate.year })).sorted(by: >) }
}
