import Foundation

/// The sections of New besides releases: Featured and Latest Songs.
extension NewMusic {
    /// Songs of the last half year by the user's artists, not in the library, newest first: at most three of
    /// one artist and two of one release.
    public static func latestSongs(_ items: [CatalogueItem], seeds: [Seed], library: OwnedSongs, now: Date = Date(), limit: Int = 24) -> [SongPick] {
        let seedByKey = Dictionary(seeds.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var dated: [(CatalogueItem, Date, Seed)] = []
        for s in items {
            guard let artist = s.artist, let d = date(s.releaseDate), d <= now, now.timeIntervalSince(d) <= 182 * day,
                  let seed = seedByKey[TextKey.fold(artist)] ?? seeds.first(where: { PrimaryArtist.sameLead($0.name, artist) }), library.find(s) == nil else { continue }
            dated.append((s, d, seed))
        }
        dated.sort { $0.1 != $1.1 ? $0.1 > $1.1 : ($0.2.weight, $1.0.id) > ($1.2.weight, $0.0.id) }
        var out: [SongPick] = [], perArtist: [String: Int] = [:], perAlbum: [String: Int] = [:], titles = Set<String>()
        for (s, _, seed) in dated where out.count < limit {
            let album = s.albumId.map(String.init) ?? base(s.album ?? s.name)
            guard perArtist[seed.key, default: 0] < 3, perAlbum[album, default: 0] < 2, titles.insert(base(s.name) + "|" + seed.key).inserted else { continue }
            perArtist[seed.key, default: 0] += 1; perAlbum[album, default: 0] += 1
            out.append(SongPick(song: s, reason: seed.reason, score: seed.weight))
        }
        return out
    }

    /// One large card at the top of New.
    public struct Feature: Equatable, Sendable, Identifiable {
        public let item: CatalogueItem
        /// "New Release", "New Single", "Song for You" …
        public let label: String
        public let reason: String
        public var id: String { item.id }
    }

    /// Which cards were at the top on which days, so the same few do not stay there.
    public struct FeatureLog: Codable, Equatable, Sendable {
        /// Item → days it was featured.
        public var days: [String: Int] = [:]
        /// The current day (days since 1970) and what was chosen for it.
        public var day = 0
        public var chosen: [String] = []
        public init() {}
    }

    /// Up to `limit` cards, from the user's strongest artists: a recent release counts more than a song, a
    /// newer one more than an older one, and every day a card was shown lowers it by 40 %. One card per
    /// artist. The choice holds for the day as long as its items are still there.
    public static func featured(releases: [Release], songs: [SongPick], seeds: [Seed], log: inout FeatureLog, now: Date = Date(), limit: Int = 6) -> [Feature] {
        let strongest = max(seeds.map(\.weight).max() ?? 1, 0.001)
        func seed(_ i: CatalogueItem) -> Seed? { seeds.first { PrimaryArtist.sameLead($0.name, i.artist ?? "") } }
        var pool: [(Feature, Double, String)] = []
        for r in releases {
            guard let s = seed(r.album) else { continue }
            let age = r.date.map { now.timeIntervalSince($0) / day } ?? 365
            let score = (0.4 + 0.6 * s.weight / strongest) * (r.isNew ? 1.6 : 0.8) / (1 + age / 120) * (r.format == "Single" ? 0.8 : 1)
            pool.append((Feature(item: r.album, label: r.isNew ? "New \(r.format)" : r.format, reason: r.reason), score, s.key))
        }
        for p in songs { if let s = seed(p.song) { pool.append((Feature(item: p.song, label: "Song for You", reason: p.reason), p.score * 0.8, s.key)) } }
        let today = Int(now.timeIntervalSince1970 / day)
        let byId = Dictionary(pool.map { ($0.0.id, $0.0) }, uniquingKeysWith: { a, _ in a })
        if log.day == today, !log.chosen.isEmpty {
            let still = log.chosen.compactMap { byId[$0] }
            if still.count >= min(3, log.chosen.count) { return still }
        }
        let shown = log.days
        pool = pool.map { ($0.0, $0.1 * pow(0.6, Double(shown[$0.0.id] ?? 0)), $0.2) }
        pool.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id }
        var out: [Feature] = [], artists = Set<String>()
        for (f, _, key) in pool where out.count < limit { if artists.insert(key).inserted { out.append(f) } }
        log.day = today; log.chosen = out.map(\.id)
        log.days = log.days.filter { byId[$0.key] != nil }
        for f in out { log.days[f.id, default: 0] += 1 }
        return out
    }
}
