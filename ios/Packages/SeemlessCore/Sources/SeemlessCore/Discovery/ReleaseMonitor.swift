import Foundation

/// A release of a followed artist that came out since Seemless began to watch them.
public struct FoundRelease: Codable, Equatable, Sendable, Identifiable {
    public var item: CatalogueItem
    public var artistKey: String
    public var artistName: String
    public var foundAt: Date
    public var notified = false
    /// Added to the user's Apple Music library (streaming; no file on this iPhone).
    public var addedToAppleMusic = false
    /// What the search for authorized files gave.
    public var download: Download?
    public enum Download: String, Codable, Sendable {
        /// Songs were put into the download queue. Not a promise that they arrived.
        case queued
        /// No source offers it; asked again a few times.
        case unavailable
    }
    public var attempts = 0
    public var lastAttempt: Date?
    public var id: String { item.id }
    public var type: ReleaseType { item.releaseType }

    public init(item: CatalogueItem, artistKey: String, artistName: String, foundAt: Date) {
        self.item = item; self.artistKey = artistKey; self.artistName = artistName
        self.foundAt = Date(timeIntervalSince1970: foundAt.timeIntervalSince1970.rounded(.down))
    }
}

/// Watches the releases of followed artists. This is what is remembered between checks (one small file on the
/// device) and every decision about it; asking the catalogue and showing notices is the app's part.
///
/// - The first look at an artist only takes stock: what is there is known, not new. Only what came out since
///   the user followed them counts.
/// - A release counts as new once, however many editions the catalogue lists. Announced releases count on the
///   day they are out. Old music that the catalogue adds late is not news.
public struct ReleaseMonitor: Codable, Equatable, Sendable {
    public struct Artist: Codable, Equatable, Sendable {
        public var catalogueId: Int?
        /// Identities of the releases already known (see `identity`).
        public var known: Set<String> = []
        public var lastChecked: Date?
        public var lastTried: Date?
        public var failures = 0
        /// Day of the newest release, for how often to look.
        public var newest: Date?
        public init() {}
    }
    public private(set) var artists: [String: Artist] = [:]
    /// Newest find first.
    public private(set) var found: [FoundRelease] = []
    public private(set) var lastRun: Date?
    public init() {}

    static let hour: TimeInterval = 3_600, day: TimeInterval = 86_400
    /// Older than this on the day it is first seen: not news.
    static let newsDays = 60.0
    static let keepDays = 120.0
    public static let types: Set<ReleaseType> = [.album, .ep, .single]

    // MARK: when to look

    /// How long an answer about an artist is good: half a day, a full day for artists who released nothing in two years.
    static func interval(_ a: Artist, now: Date) -> TimeInterval {
        if a.failures > 0 { return min(day, hour * pow(2, Double(min(a.failures, 6) - 1))) }
        if let n = a.newest, now.timeIntervalSince(n) > 730 * day { return day }
        return 12 * hour
    }
    func dueDate(_ key: String, now: Date) -> Date {
        guard let a = artists[key], let t = a.failures > 0 ? a.lastTried : a.lastChecked else { return .distantPast }
        // a clock that was set back must not stop the checks
        return t > now ? .distantPast : t.addingTimeInterval(Self.interval(a, now: now))
    }
    /// Artists to look at now, the longest waiting first. `limit` keeps a background run short.
    public func due(_ followed: [FollowedArtist], now: Date = Date(), limit: Int = .max) -> [FollowedArtist] {
        let l = followed.map { ($0, dueDate($0.key, now: now)) }.filter { $0.1 <= now }
        return l.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.key < $1.0.key }.prefix(limit).map(\.0)
    }
    /// When iOS should next give the app time in the background: when the next artist is due, but not within
    /// four hours. Nil: nobody to watch.
    public func nextBackgroundRun(_ followed: [FollowedArtist], now: Date = Date()) -> Date? {
        guard let first = followed.map({ dueDate($0.key, now: now) }).min() else { return nil }
        return max(first, now.addingTimeInterval(4 * Self.hour))
    }

    // MARK: what is new

    /// One release under all its editions: "Title (Explicit)" and "Title" of the same kind are one.
    static func identity(_ i: CatalogueItem) -> String {
        var t = i.name
        for s in [" - Single", " - EP"] where t.lowercased().hasSuffix(s.lowercased()) { t = String(t.dropLast(s.count)) }
        t = t.replacingOccurrences(of: #"\s*[(\[](explicit|clean)( version)?[)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
        return i.releaseType.rawValue + "|" + TextKey.fold(t)
    }

    /// Takes the catalogue's answer for one artist and returns what is genuinely new, newest first.
    @discardableResult
    public mutating func record(_ f: FollowedArtist, catalogueId: Int?, releases: [CatalogueItem], now: Date = Date()) -> [FoundRelease] {
        var a = artists[f.key] ?? Artist()
        let first = a.lastChecked == nil || (a.catalogueId != nil && catalogueId != nil && a.catalogueId != catalogueId)
        if first { a.known = [] }
        var new: [FoundRelease] = []
        for i in releases.sorted(by: { ($0.releaseDate ?? "", $1.id) > ($1.releaseDate ?? "", $0.id) }) where i.kind == .album && Self.types.contains(i.releaseType) {
            // someone else's release on which they only appear is not theirs
            if let id = catalogueId, let other = i.artistId, other != id { continue }
            if i.artistId == nil, let n = i.artist, !PrimaryArtist.sameLead(n, f.name) { continue }
            guard let d = NewMusic.date(i.releaseDate) else { continue }
            a.newest = max(a.newest ?? .distantPast, min(d, now))
            guard d <= now else { continue }    // announced: known only when it is out
            guard a.known.insert(Self.identity(i)).inserted else { continue }
            guard now.timeIntervalSince(d) <= Self.newsDays * Self.day else { continue }
            // the day it came out counts, whatever time the artist was followed
            if first && d < f.followedAt.addingTimeInterval(-Self.day) { continue }
            new.append(FoundRelease(item: i, artistKey: f.key, artistName: f.name, foundAt: now))
        }
        let whole = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        a.catalogueId = catalogueId ?? a.catalogueId; a.lastChecked = whole; a.lastTried = whole; a.failures = 0
        artists[f.key] = a
        let there = Set(found.map(\.id))
        new.removeAll { there.contains($0.id) }
        found = (new + found).filter { now.timeIntervalSince($0.foundAt) <= Self.keepDays * Self.day }
        lastRun = whole
        return new
    }
    /// The catalogue did not answer: what was known stays, and the artist is tried again a little later each time.
    public mutating func failed(_ f: FollowedArtist, now: Date = Date()) {
        var a = artists[f.key] ?? Artist()
        a.failures += 1; a.lastTried = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        artists[f.key] = a
    }
    /// Artists no longer followed are forgotten, with their finds.
    public mutating func keep(only followed: [FollowedArtist]) {
        let k = Set(followed.map(\.key))
        artists = artists.filter { k.contains($0.key) }
        found.removeAll { !k.contains($0.artistKey) }
    }
    public mutating func update(_ id: String, _ change: (inout FoundRelease) -> Void) { if let i = found.firstIndex(where: { $0.id == id }) { change(&found[i]) } }
    public func lastChecked(_ key: String) -> Date? { artists[key]?.lastChecked }

    // MARK: notices

    public struct Notice: Equatable, Sendable {
        public let title: String, body: String
        public let ids: [String]
    }
    /// One notice for everything that was found and not told yet; nil when there is nothing.
    public func notice() -> Notice? {
        let l = found.filter { !$0.notified }
        guard let f = l.first else { return nil }
        if l.count == 1 {
            return Notice(title: "New \(f.type.label == "EP" ? "EP" : f.type.label.lowercased()) from an artist you follow.", body: "\(f.artistName): \(Self.title(f.item))", ids: [f.id])
        }
        let lines = l.prefix(3).map { "\($0.artistName): \(Self.title($0.item))" }
        let people = Set(l.map(\.artistKey)).count
        return Notice(title: "\(l.count) new releases from \(people == 1 ? f.artistName : "artists you follow").",
                      body: lines.joined(separator: "\n") + (l.count > 3 ? "\nand \(l.count - 3) more" : ""), ids: l.map(\.id))
    }
    public mutating func told(_ ids: [String]) { let s = Set(ids); for i in found.indices where s.contains(found[i].id) { found[i].notified = true } }
    /// "Title" of "Title - Single".
    public static func title(_ i: CatalogueItem) -> String { i.name.replacingOccurrences(of: #" - (Single|EP)$"#, with: "", options: .regularExpression) }

    // MARK: getting it

    /// What the user allowed to happen without being asked.
    public struct Permissions: Equatable, Sendable {
        public var appleMusic: Bool, download: Bool, singles: Bool, albums: Bool
        public init(appleMusic: Bool = false, download: Bool = false, singles: Bool = true, albums: Bool = true) {
            self.appleMusic = appleMusic; self.download = download; self.singles = singles; self.albums = albums
        }
    }
    /// Releases to add to the user's Apple Music library.
    public func toAdd(_ p: Permissions) -> [FoundRelease] { p.appleMusic ? found.filter { !$0.addedToAppleMusic && $0.item.albumId != nil } : [] }
    /// Releases to look for at the authorized sources: each at once, then again after 3 days, four times in all.
    public func toDownload(_ p: Permissions, now: Date = Date()) -> [FoundRelease] {
        guard p.download else { return [] }
        return found.filter { f in
            guard f.download != .queued, f.item.albumId != nil, f.attempts < 4, f.type == .single ? p.singles : p.albums else { return false }
            return f.lastAttempt.map { now.timeIntervalSince($0) >= 3 * Self.day } ?? true
        }
    }
}
