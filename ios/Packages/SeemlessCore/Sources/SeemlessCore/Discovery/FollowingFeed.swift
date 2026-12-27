import Foundation

/// What the user has already come across in Following, so that a release found since the last visit can be
/// marked. Kept on the device only.
public struct FollowingLog: Codable, Equatable, Sendable {
    /// Releases and songs that were on screen in an earlier visit.
    public private(set) var seen: Set<String> = []
    /// Artists whose releases were shown before. For the others everything is unseen, so only what came
    /// out in the last two weeks counts as new.
    public private(set) var artists: Set<String> = []
    public init() {}

    public func isNew(_ item: CatalogueItem, artistKey: String, date: Date?, now: Date = Date()) -> Bool {
        guard let date, !seen.contains(item.id) else { return false }
        let age = now.timeIntervalSince(date) / 86_400
        return age >= 0 && age <= (artists.contains(artistKey) ? 120 : 14)
    }

    /// Called when the visit ends: everything that was shown is known from now on.
    public mutating func visited(_ feed: FollowingFeed) {
        for u in feed.updates {
            artists.insert(u.artist.key)
            for r in u.releases { seen.insert(r.item.id) }
            for s in u.songs { seen.insert(s.id) }
        }
    }
    /// Artists who are no longer followed start over if they are followed again.
    public mutating func keep(only followed: [FollowedArtist]) { artists.formIntersection(followed.map(\.key)) }
}

/// Following: what the artists the user follows have released, and nothing about anybody else.
public struct FollowingFeed: Equatable, Sendable {
    public struct Release: Equatable, Sendable, Identifiable {
        public let item: CatalogueItem
        public let artistKey: String
        public let date: Date
        /// Not on screen in an earlier visit (see `FollowingLog`).
        public let isNew: Bool
        public var id: String { item.id }
        public var format: String { item.releaseFormat }
    }
    public struct Update: Equatable, Sendable, Identifiable {
        public let artist: FollowedArtist
        /// Newest first: at most the last six releases.
        public let releases: [Release]
        /// Songs of the last year that are not on `releases[0]`, newest first (at most three).
        public let songs: [CatalogueItem]
        public var id: String { artist.key }
        public var latestAlbum: Release? { releases.first { $0.format != "Single" } }
        public var latestSingle: Release? { releases.first { $0.format == "Single" } }
        public var newest: Date? { releases.first?.date }
        public var hasNew: Bool { releases.contains(where: \.isNew) }
    }
    /// Artists with releases: those with something new first, then by their newest release.
    public let updates: [Update]
    /// Followed artists the catalogue has nothing dated for, or who could not be looked up.
    public let quiet: [FollowedArtist]

    public init(updates: [Update] = [], quiet: [FollowedArtist] = []) { self.updates = updates; self.quiet = quiet }

    /// Releases of the last 120 days of all followed artists, unseen ones first, at most three of one artist.
    public func recent(now: Date = Date()) -> [Release] {
        let all = updates.flatMap { u in u.releases.filter { now.timeIntervalSince($0.date) <= 120 * 86_400 }.prefix(3) }
        return all.sorted { a, b in a.isNew != b.isNew ? a.isNew : a.date != b.date ? a.date > b.date : a.id < b.id }
    }

    /// `ids`: the catalogue's artist identifier of each followed artist (by key), where known.
    public static func build(followed: [FollowedArtist], ids: [String: Int], albums: [CatalogueItem], songs: [CatalogueItem], log: FollowingLog, now: Date = Date()) -> FollowingFeed {
        var updates: [Update] = [], quiet: [FollowedArtist] = []
        for f in followed {
            let id = f.catalogueId ?? ids[f.key]
            func theirs(_ i: CatalogueItem) -> Bool {
                if let id, let a = i.artistId { return id == a }
                return PrimaryArtist.sameLead(i.artist ?? "", f.name)
            }
            // out already (no pre-orders), each release once even when the catalogue has several editions of it
            var names = Set<String>()
            let releases = albums.filter(theirs).compactMap { a -> Release? in
                guard let d = NewMusic.date(a.releaseDate), d <= now else { return nil }
                return Release(item: a, artistKey: f.key, date: d, isNew: log.isNew(a, artistKey: f.key, date: d, now: now))
            }
            .sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
            .filter { names.insert(NewMusic.base($0.item.name) + "|" + $0.format).inserted }
            guard let first = releases.first else { quiet.append(f); continue }
            var titles = Set<String>()
            let recent = songs.filter(theirs).filter { s in
                guard let d = NewMusic.date(s.releaseDate), d <= now, now.timeIntervalSince(d) <= 365 * 86_400 else { return false }
                return s.albumId == nil || s.albumId != first.item.albumId
            }
            .sorted { (NewMusic.date($0.releaseDate) ?? .distantPast, $1.id) > (NewMusic.date($1.releaseDate) ?? .distantPast, $0.id) }
            .filter { titles.insert(NewMusic.base($0.name)).inserted }
            updates.append(Update(artist: f, releases: Array(releases.prefix(6)), songs: Array(recent.prefix(3))))
        }
        updates.sort { a, b in
            if a.hasNew != b.hasNew { return a.hasNew }
            return a.newest != b.newest ? (a.newest ?? .distantPast) > (b.newest ?? .distantPast) : a.artist.key < b.artist.key
        }
        return FollowingFeed(updates: updates, quiet: quiet.sorted { $0.key < $1.key })
    }
}
