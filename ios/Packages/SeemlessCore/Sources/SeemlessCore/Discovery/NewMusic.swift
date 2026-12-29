import Foundation

/// An artist the user follows: New gives them more weight, and their releases are always looked up.
public struct FollowedArtist: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var key: String
    /// The artist's catalogue identifier once known (saves a lookup).
    public var catalogueId: Int?
    public var followedAt: Date
    public var id: String { key }
    public init(name: String, catalogueId: Int? = nil, followedAt: Date = Date()) {
        self.name = name; self.key = Self.key(name); self.catalogueId = catalogueId
        self.followedAt = Date(timeIntervalSince1970: followedAt.timeIntervalSince1970.rounded(.down))
    }
    public static func key(_ name: String) -> String { TextKey.fold(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
}

/// The Apple iTunes catalogue for New: an artist's identifier, then their albums and songs in batches.
/// Only artist names and catalogue identifiers are sent.
public struct ITunesDiscoveryClient: Sendable {
    let get: PoliteGetter
    let country: String
    public init(http: HTTPFetching, cache: ResponseCache?, country: String = "US", limiter: RateLimiter = RateLimiter(interval: 3.0)) {
        var g = PoliteGetter(name: "Apple iTunes Search", http: http, cache: cache, limiter: limiter, headers: [:])
        g.maxAge = 3 * 86_400   // releases change: three days at most
        get = g
        let c = country.uppercased()
        self.country = c.count == 2 && c.allSatisfy { $0.isASCII && $0.isLetter } ? c : "US"
    }
    init(getter: PoliteGetter, country: String = "US") { get = getter; self.country = country }

    /// The catalogue artist with this name (the same lead artist), or nil.
    public func artistId(_ name: String) async throws -> Int? {
        var g = get; g.maxAge = 90 * 86_400   // an artist's identifier does not change
        let u = URL(string: "https://itunes.apple.com/search?media=music&entity=musicArtist&attribute=artistTerm&limit=5&country=\(country)&term=" + enc(name))!
        guard let o = try await g.json(u) as? [String: Any] else { throw OnlineError.badResponse("Apple iTunes Search") }
        let rows = (o["results"] as? [[String: Any]]) ?? []
        let want = TextKey.fold(name)
        let exact = rows.first { TextKey.fold($0["artistName"] as? String ?? "") == want } ?? rows.first { PrimaryArtist.sameLead($0["artistName"] as? String ?? "", name) }
        return exact?["artistId"] as? Int
    }

    /// Albums (and singles) of up to 10 artists in one request.
    /// `maxAge`: how old a kept answer may be, for those who watch for news.
    public func albums(artistIds: [Int], perArtist: Int = 25, maxAge: TimeInterval? = nil) async throws -> [CatalogueItem] {
        try await lookup(artistIds, entity: "album", kind: .album, limit: perArtist, maxAge: maxAge)
    }
    /// Songs of up to 10 artists in one request.
    /// The newest first, or in the catalogue's own order, which puts an artist's most popular songs first.
    public func songs(artistIds: [Int], perArtist: Int = 20, newest: Bool = true, maxAge: TimeInterval? = nil) async throws -> [CatalogueItem] {
        try await lookup(artistIds, entity: "song", kind: .track, limit: perArtist, newest: newest, maxAge: maxAge)
    }

    /// Songs the catalogue lists under a genre, in its own order (popular ones first).
    public func songs(genre: String, limit: Int = 200) async throws -> [CatalogueItem] {
        var g = get; g.maxAge = 14 * 86_400
        let u = URL(string: "https://itunes.apple.com/search?media=music&entity=song&attribute=genreIndex&limit=\(limit)&country=\(country)&term=" + enc(genre))!
        guard let o = try await g.json(u) as? [String: Any] else { throw OnlineError.badResponse("Apple iTunes Search") }
        return ((o["results"] as? [[String: Any]]) ?? []).compactMap { CatalogueItem.parse($0, requested: .track) }
    }

    private func lookup(_ ids: [Int], entity: String, kind: CatalogueItem.Kind, limit: Int, newest: Bool = true, maxAge: TimeInterval? = nil) async throws -> [CatalogueItem] {
        guard !ids.isEmpty else { return [] }
        let list = ids.prefix(10).map(String.init).joined(separator: ",")
        let u = URL(string: "https://itunes.apple.com/lookup?id=\(list)&entity=\(entity)&limit=\(limit)\(newest ? "&sort=recent" : "")&country=\(country)")!
        var g = get
        if let maxAge { g.maxAge = maxAge }
        guard let o = try await g.json(u) as? [String: Any] else { throw OnlineError.badResponse("Apple iTunes Search") }
        return ((o["results"] as? [[String: Any]]) ?? []).filter { ($0["wrapperType"] as? String) != "artist" }.compactMap { CatalogueItem.parse($0, requested: kind) }
    }
}

/// New: music the user does not have yet, ranked from local listening. Nothing here goes online; the
/// app sends only the seed artists' names to the catalogue.
///
/// Ranking signals (documented in RECOGNITION_AND_METADATA.md):
/// - **Seeds** are artists. Weight = listening (each finished listen 1, the heard share otherwise,
///   skips −0.5, halved every 45 days) + favourite songs (1 each) + stored play counts (0.03 each, up to
///   50 a song) + albums heard to the end (2 each, up to three). Followed artists get +2 and ×1.5, and are seeds even without songs in the library.
/// - **Genres** heard most (same listening weights) raise songs of those genres (×1.3).
/// - **Songs**: from seed artists, not in the library (same title and lead artist), each scored by the
///   seed's weight (relative to the strongest seed), the catalogue's own order for that artist
///   (1 / (1 + 0.12 × rank), a stand-in for popularity), recency (released in the last two years ×1.2)
///   and genre. At most three songs per artist and one per album; versions of the same song
///   ("Live", "Remix") count once.
/// - **Releases** of artists in the library or followed: dated in the last 120 days are New, up to a
///   year are Earlier This Year; older ones are never shown as new. Albums already in the library are
///   left out.
public enum NewMusic {
    public struct Seed: Equatable, Sendable, Identifiable {
        public let name: String
        public let key: String
        public let weight: Double
        public let followed: Bool
        public let inLibrary: Bool
        public var id: String { key }
        public var reason: String {
            if followed { return "You follow \(name)" }
            return "Because you play \(name)"
        }
    }

    static let day: Double = 86_400

    /// How much each lead artist is listened to (and loved), strongest first.
    public static func seeds(tracks: [Track], history: [ListenRecord], followed: [FollowedArtist], now: Date = Date(), limit: Int = 25) -> [Seed] {
        let resolver = PrimaryArtist(tracks: tracks)
        var nameOf: [String: String] = [:], weight: [String: Double] = [:]
        var keyOfTrack: [UUID: String] = [:]
        for t in tracks {
            guard let n = LibraryIdentity.primaryName(t, resolver), !PrimaryArtist.isCompilation(n) else { continue }
            let k = TextKey.fold(n)
            keyOfTrack[t.id] = k
            if nameOf[k] == nil { nameOf[k] = n }
            weight[k, default: 0] += (t.favorite ? 1 : 0) + Double(min(t.playCount, 50)) * 0.03
        }
        let t0 = now.timeIntervalSince1970
        for r in history {
            guard let id = r.localTrackId, let k = keyOfTrack[id] else { continue }
            let age = max(0, t0 - Double(r.startedAt) / 1000) / day
            let heard = r.completed ? 1 : min(1, Double(r.listenedMs) / Double(max(r.durationMs, 1)))
            weight[k, default: 0] += (heard - (r.skipped ? 0.5 : 0)) * pow(0.5, age / 45)
        }
        // albums heard to the end: at least four songs, four in five of them finished, count 2 each (up to 6)
        var finished: [UUID: Bool] = [:], albumSongs: [String: [UUID]] = [:]
        for r in history where r.completed { if let id = r.localTrackId { finished[id] = true } }
        for t in tracks { if let k = keyOfTrack[t.id], let a = t.album, !a.isEmpty { albumSongs[k + "|" + TextKey.fold(a), default: []].append(t.id) } }
        var completedAlbums: [String: Int] = [:]
        for (k, ids) in albumSongs where ids.count >= 4 && Double(ids.filter { finished[$0] == true }.count) >= 0.8 * Double(ids.count) {
            completedAlbums[String(k.split(separator: "|", omittingEmptySubsequences: false)[0]), default: 0] += 1
        }
        for (k, n) in completedAlbums { weight[k, default: 0] += Double(min(n, 3)) * 2 }
        let follows = Dictionary(followed.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Seed] = []
        for (k, n) in nameOf {
            let f = follows[k] != nil
            let w = max(0, weight[k] ?? 0)
            out.append(Seed(name: n, key: k, weight: f ? (w + 2) * 1.5 : w, followed: f, inLibrary: true))
        }
        for f in followed where nameOf[f.key] == nil { out.append(Seed(name: f.name, key: f.key, weight: 3, followed: true, inLibrary: false)) }
        // every followed artist is kept; the rest by weight (artists never played still qualify, by size)
        out.sort { $0.weight != $1.weight ? $0.weight > $1.weight : $0.key < $1.key }
        let followedSeeds = out.filter(\.followed)
        let rest = out.filter { !$0.followed }.prefix(max(0, limit - followedSeeds.count))
        return (followedSeeds + rest).sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.key < $1.key }
    }

    /// Genre (folded) → share of listening, for the genre bonus.
    public static func genres(tracks: [Track], history: [ListenRecord]) -> [String: Double] {
        var byId: [UUID: Track] = [:]
        for t in tracks { byId[t.id] = t }
        var w: [String: Double] = [:]
        for t in tracks { if let g = TextKey.genre(t.genre) { w[g, default: 0] += (t.favorite ? 1 : 0) + Double(min(t.playCount, 50)) * 0.03 } }
        for r in history { if let id = r.localTrackId, let g = TextKey.genre(byId[id]?.genre) { w[g, default: 0] += r.completed ? 1 : 0.3 } }
        let total = w.values.reduce(0, +)
        guard total > 0 else { return [:] }
        return w.mapValues { $0 / total }
    }

    public struct Release: Equatable, Sendable, Identifiable {
        public let album: CatalogueItem
        public let date: Date?
        public let isNew: Bool
        public let reason: String
        public var id: String { album.id }
        /// "Album", "EP", "Single" or "Compilation".
        public var format: String { album.releaseType.label }
    }

    public static func date(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withFullDate]
        return f.date(from: String(s.prefix(10)))
    }

    /// Removes " - Single", " (Deluxe Edition)", " [Live]" and so on, for comparing names.
    static func base(_ s: String) -> String {
        var t = s
        if let r = t.range(of: " - ", options: .backwards) { t = String(t[..<r.lowerBound]) }
        if let r = t.firstIndex(where: { $0 == "(" || $0 == "[" }) { t = String(t[..<r]) }
        return TextKey.fold(t.trimmingCharacters(in: .whitespaces))
    }

    /// Releases from the last year by seed artists, not already in the library: New (120 days) and
    /// Earlier This Year (up to 365 days), newest first.
    public static func releases(_ albums: [CatalogueItem], seeds: [Seed], library: [Track], now: Date = Date()) -> (new: [Release], earlier: [Release]) {
        let seedByKey = Dictionary(seeds.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let have = Set(library.compactMap { t -> String? in t.album.map { base($0) + "|" + TextKey.fold(t.albumArtist ?? t.artist ?? "") } })
        let haveTitles = Set(library.compactMap { t -> String? in t.album.map { base($0) } })
        var seen = Set<String>(), new: [Release] = [], earlier: [Release] = []
        for a in albums {
            guard let artist = a.artist, let seed = seedByKey[TextKey.fold(artist)] ?? seeds.first(where: { PrimaryArtist.sameLead($0.name, artist) }) else { continue }
            guard let d = date(a.releaseDate) else { continue }
            let age = now.timeIntervalSince(d) / day
            // future dates are pre-orders: not out yet, so not shown as released
            guard age >= 0, age <= 365 else { continue }
            let b = base(a.name)
            guard seen.insert(b + "|" + seed.key).inserted else { continue }
            if have.contains(b + "|" + TextKey.fold(artist)) || (haveTitles.contains(b) && seed.inLibrary) { continue }
            let r = Release(album: a, date: d, isNew: age <= 120, reason: seed.reason)
            if r.isNew { new.append(r) } else { earlier.append(r) }
        }
        let order: (Release, Release) -> Bool = { ($0.date ?? .distantPast) != ($1.date ?? .distantPast) ? ($0.date ?? .distantPast) > ($1.date ?? .distantPast) : $0.id < $1.id }
        return (new.sorted(by: order), earlier.sorted(by: order))
    }

    public struct SongPick: Equatable, Sendable, Identifiable {
        public let song: CatalogueItem
        public let reason: String
        public let score: Double
        public var id: String { song.id }
    }

    /// Songs of the seed artists that are not in the library, best first (see the ranking above).
    public static func songs(_ items: [CatalogueItem], seeds: [Seed], library: [Track], genres: [String: Double], now: Date = Date(), limit: Int = 30) -> [SongPick] {
        let seedByKey = Dictionary(seeds.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let strongest = max(seeds.map(\.weight).max() ?? 1, 0.001)
        let have = Set(library.map { base($0.title) + "|" + TextKey.fold($0.artist ?? "") })
        let haveTitle = Set(library.map { base($0.title) })
        let topGenres = Set(genres.sorted { $0.value > $1.value }.prefix(4).map(\.key))
        var rank: [String: Int] = [:]
        var scored: [SongPick] = []
        for s in items {
            guard let artist = s.artist else { continue }
            guard let seed = seedByKey[TextKey.fold(artist)] ?? seeds.first(where: { PrimaryArtist.sameLead($0.name, artist) }) else { continue }
            let b = base(s.name)
            if have.contains(b + "|" + TextKey.fold(artist)) || (haveTitle.contains(b) && seed.inLibrary && PrimaryArtist.sameLead(artist, seed.name)) { continue }
            let r = rank[seed.key, default: 0]; rank[seed.key] = r + 1
            var score = (0.3 + 0.7 * seed.weight / strongest) / (1 + 0.12 * Double(r))
            if let d = date(s.releaseDate), now.timeIntervalSince(d) < 730 * day { score *= 1.2 }
            if let g = TextKey.genre(s.genre), topGenres.contains(g) { score *= 1.3 }
            scored.append(SongPick(song: s, reason: seed.reason, score: score))
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.id < $1.id }
        var out: [SongPick] = [], perArtist: [String: Int] = [:], albums = Set<String>(), titles = Set<String>()
        for p in scored where out.count < limit {
            let a = TextKey.fold(p.song.artist ?? "")
            guard perArtist[a, default: 0] < 3 else { continue }
            let album = p.song.albumId.map(String.init) ?? base(p.song.album ?? "")
            guard albums.insert(album + "|" + a).inserted, titles.insert(base(p.song.name) + "|" + a).inserted else { continue }
            perArtist[a, default: 0] += 1
            out.append(p)
        }
        return out
    }
}
