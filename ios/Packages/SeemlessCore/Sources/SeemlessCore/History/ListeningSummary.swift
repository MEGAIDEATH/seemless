import Foundation

extension SharePackage.Figures {
    /// The figures of a month, a year or all time, ready to be shown on a card or put in a file. Pictures are
    /// left to the caller: `artIds` in the same order as the lists.
    public init(_ r: PeriodRecap, period: String, states: [MilestoneState] = [], top: Int = 10) {
        self.init(period: period, minutes: Int(r.minutes))
        numbers = [.init("Listening time", Self.time(r.minutes)), .init("Plays", Milestones.format(r.plays)), .init("Songs", Milestones.format(r.uniqueTracks)),
                   .init("Artists", Milestones.format(r.uniqueArtists)), .init("Albums", Milestones.format(r.uniqueAlbums)), .init("Days with music", Milestones.format(r.activeDays))]
        func rank(_ l: [Tally]) -> [Ranked] { l.prefix(top).map { .init(name: $0.label, detail: $0.sub, plays: $0.plays, minutes: Int($0.ms / 60_000)) } }
        topSongs = rank(r.topTracks); topArtists = rank(r.topArtists); topAlbums = rank(r.topAlbums)
        let inside = states.filter { s in s.reachedOn.map { period == "all" || ($0 >= r.start && $0 <= r.end) } ?? false }
        milestones = (period == "all" ? Milestones.featured(states.filter(\.reached), count: 12) : inside.sorted { $0.reachedOn! > $1.reachedOn! })
            .map { .init("\($0.milestone.series.title): \($0.milestone.label)", "\($0.reachedOn!)") }
        records = Self.records(r)
    }

    /// A Replay's figures.
    public init(_ r: Replay, top: Int = 10) {
        self.init(period: r.id, minutes: Int(r.minutes))
        numbers = [.init("Listening time", Self.time(r.minutes)), .init("Plays", Milestones.format(r.plays)), .init("Songs", Milestones.format(r.differentSongs)),
                   .init("Artists", Milestones.format(r.differentArtists)), .init("Albums", Milestones.format(r.differentAlbums)), .init("Days with music", Milestones.format(r.activeDays))]
        topSongs = r.songs.prefix(top).map { .init(name: $0.title, detail: $0.artist, plays: $0.plays, minutes: Int($0.listenedMs / 60_000)) }
        topArtists = r.topArtists.prefix(top).map { .init(name: $0.label, detail: $0.sub, plays: $0.plays, minutes: Int($0.ms / 60_000)) }
        topAlbums = r.topAlbums.prefix(top).map { .init(name: $0.label, detail: $0.sub, plays: $0.plays, minutes: Int($0.ms / 60_000)) }
    }

    static func time(_ minutes: Int64) -> String { minutes < 60 ? "\(minutes) min" : "\(Milestones.format(Int(minutes / 60))) h \(minutes % 60) min" }

    private static func records(_ r: PeriodRecap) -> [Number] {
        var out: [Number] = []
        if let d = r.mostActiveDays.first { out.append(.init("Most music in a day", "\(time(d.1 / 60_000)) on \(d.0)")) }
        let run = Milestones.streaks(r.dailyMs.filter { $0.1 >= 60_000 }.map(\.0)).0
        if run > 1 { out.append(.init("Longest run of days with music", "\(run) days")) }
        if let h = r.hourlyMs.indices.max(by: { r.hourlyMs[$0] < r.hourlyMs[$1] }), r.hourlyMs[h] > 0 { out.append(.init("Favourite hour", String(format: "%02d:00", h))) }
        if let t = r.topTracks.first, t.plays > 1 { out.append(.init("Most played song", "\(t.label), \(t.plays) plays")) }
        return out
    }
}

/// Readable statistics that go with a profile export. They are worked out from the listening history,
/// which is in the export as well; importing a profile uses the history, never these.
public struct ProfileSummary: Codable, Equatable, Sendable {
    public struct Count: Codable, Equatable, Sendable { public var name: String, detail: String?, plays: Int, minutes: Int }
    public struct Goal: Codable, Equatable, Sendable { public var id: String, title: String, target: Int, progress: Int, reachedOn: String? }
    public var allTime: SharePackage.Figures
    public var years: [SharePackage.Figures]
    public var months: [SharePackage.Figures]
    public var artists: [Count]
    public var albums: [Count]
    public var milestones: [Goal]

    public init(history: [ListenRecord], milestones states: [MilestoneState], today: LocalDate) {
        let days = HistoryStore.daySummaries(history)
        allTime = .init(HistoryStore.range(from: nil, to: today, today: today, days: days), period: "all", states: states, top: 50)
        let used = Set(days.map { $0.date.year * 12 + $0.date.month - 1 }).sorted(by: >)
        months = used.map { m in .init(HistoryStore.recap(.month, anyDay: LocalDate(m / 12, m % 12 + 1, 1), today: today, days: days), period: String(format: "%04d-%02d", m / 12, m % 12 + 1), states: states) }
        years = Set(used.map { $0 / 12 }).sorted(by: >).map { .init(HistoryStore.recap(.year, anyDay: LocalDate($0, 1, 1), today: today, days: days), period: String(format: "%04d", $0), states: states, top: 25) }
        func counts(_ part: (DaySummary) -> [String: Tally]) -> [Count] {
            var m: [String: Tally] = [:]
            for d in days { for (k, t) in part(d) { m[k] = m[k].map { $0 + t } ?? t } }
            return m.values.sorted { $0.ms != $1.ms ? $0.ms > $1.ms : $0.key < $1.key }.map { Count(name: $0.label, detail: $0.sub, plays: $0.plays, minutes: Int($0.ms / 60_000)) }
        }
        artists = counts(\.artists); albums = counts(\.albums)
        milestones = states.map { Goal(id: $0.id, title: "\($0.milestone.series.title): \($0.milestone.label)", target: $0.milestone.target, progress: $0.progress, reachedOn: $0.reachedOn.map { "\($0)" }) }
    }
}
