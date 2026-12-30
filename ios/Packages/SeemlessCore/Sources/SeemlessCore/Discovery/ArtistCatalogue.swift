import Foundation

/// The catalogue half of an artist page: newest album, Top Songs and All Albums, joined with what the
/// library has. Works without the catalogue too (then only the library's part is there).
public struct ArtistCatalogue: Equatable, Sendable {
    public struct Album: Equatable, Sendable, Identifiable {
        public let title: String
        public let format: String
        public let date: Date?
        public let year: Int?
        /// The album in the library, when songs of it are there.
        public let local: AlbumID?
        public let artworkTrackId: UUID?
        /// The catalogue's entry, when it lists the album.
        public let item: CatalogueItem?
        public let trackCount: Int?
        public var id: String { local?.raw ?? item?.id ?? title }
    }
    public struct Song: Equatable, Sendable, Identifiable {
        public let title: String
        public let album: String?
        public let durationMs: Int64?
        /// The song in the library; nil when only the catalogue has it.
        public let local: UUID?
        public let item: CatalogueItem?
        public var id: String { local?.uuidString ?? item?.id ?? title }
    }

    /// The newest album by release date: an album or EP that is out; a single only when there is nothing else.
    /// On the Artists Profile: the newest release of any kind.
    public let newest: Album?
    /// Songs in the library first (the catalogue's favourites among them, then the most played), then the
    /// catalogue's most popular ones that are not in the library.
    public let topSongs: [Song]
    /// Newest first; undated ones last.
    public let albums: [Album]
    /// Songs of the last year, newest first. Only on the Artists Profile.
    public var latestSongs: [Song] = []

    public static func make(albums local: [AlbumSummary], tracks: [Track], discography: [CatalogueItem], popular: [CatalogueItem], now: Date = Date(), songLimit: Int = 20) -> ArtistCatalogue {
        var left = Dictionary(grouping: local.filter { !$0.isUnknownAlbum }, by: { NewMusic.base($0.title) })
        var albums: [Album] = [], seen = Set<String>()
        // the clean and the explicit edition of a release, or two pressings of it, are one entry
        for i in discography.sorted(by: { ($0.explicit == true ? 0 : 1, $0.releaseDate ?? "") < ($1.explicit == true ? 0 : 1, $1.releaseDate ?? "") }) {
            let date = NewMusic.date(i.releaseDate)
            if let date, date > now { continue }   // announced, not out
            let exact = TextKey.fold(i.name)
            guard seen.insert(exact + "|" + i.releaseFormat).inserted else { continue }
            let base = NewMusic.base(i.name)
            var mine: AlbumSummary?
            if let group = left[base] {
                // the same title, else the only album of that name when it is no single
                mine = group.first { TextKey.fold($0.title) == exact } ?? (group.count == 1 && i.releaseFormat != "Single" && discographyHas(discography, only: base) ? group[0] : nil)
                if let m = mine { left[base] = group.filter { $0.id != m.id } }
            }
            albums.append(Album(title: mine?.title ?? i.name, format: i.releaseFormat, date: date, year: date.map(year) ?? mine?.year, local: mine?.id,
                                artworkTrackId: mine?.artworkTrackId, item: i, trackCount: i.trackCount ?? mine?.trackCount))
        }
        for a in left.values.flatMap({ $0 }) {
            albums.append(Album(title: a.title, format: a.trackCount <= 3 && a.durationMs < 1_200_000 ? "Single" : "Album", date: nil, year: a.year, local: a.id,
                                artworkTrackId: a.artworkTrackId, item: nil, trackCount: a.trackCount))
        }
        func order(_ a: Album) -> Double { a.date?.timeIntervalSince1970 ?? a.year.map { (Double($0) - 1970) * 365.2425 * 86_400 } ?? -.infinity }
        albums.sort { order($0) != order($1) ? order($0) > order($1) : $0.title < $1.title }
        let newest = albums.first { $0.format != "Single" && order($0) > -.infinity } ?? albums.first

        let owned = OwnedSongs(tracks), byId = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var used = Set<UUID>(), titles = Set<String>(), mine: [Song] = [], online: [Song] = []
        for p in popular {
            guard titles.insert(TextKey.fold(p.name)).inserted else { continue }
            if let id = owned.find(p), let t = byId[id] {
                if used.insert(id).inserted { mine.append(Song(title: t.title, album: t.album, durationMs: t.durationMs, local: id, item: p)) }
            } else {
                online.append(Song(title: p.name, album: p.album, durationMs: p.durationMs, local: nil, item: p))
            }
        }
        let played = tracks.filter { !used.contains($0.id) }.sorted { ($0.playCount, $1.title) > ($1.playCount, $0.title) }
        for t in played where mine.count < (popular.isEmpty ? songLimit : 10) {
            if popular.isEmpty || t.playCount > 0 || mine.count < 5 { mine.append(Song(title: t.title, album: t.album, durationMs: t.durationMs, local: t.id, item: nil)) }
        }
        return ArtistCatalogue(newest: newest, topSongs: Array((mine + online).prefix(songLimit)), albums: albums)
    }

    /// The Artists Profile: only what the catalogue has, in its own order. The library just marks what is there already.
    /// `latest`: the artist's newest songs, those that New found among them.
    public static func profile(albums local: [AlbumSummary], tracks: [Track], discography: [CatalogueItem], popular: [CatalogueItem], latest: [CatalogueItem] = [], now: Date = Date(), songLimit: Int = 20) -> ArtistCatalogue {
        let all = make(albums: local, tracks: tracks, discography: discography, popular: popular, now: now, songLimit: .max)
        var place: [String: Int] = [:]
        for (n, p) in popular.enumerated() where place[p.id] == nil { place[p.id] = n }
        let songs = all.topSongs.filter { $0.item != nil }.sorted { place[$0.item!.id] ?? .max < place[$1.item!.id] ?? .max }
        let albums = all.albums.filter { $0.item != nil }
        return ArtistCatalogue(newest: albums.first, topSongs: Array(songs.prefix(songLimit)), albums: albums, latestSongs: Self.latest(latest, tracks: tracks, now: now, limit: 40))
    }

    private static func discographyHas(_ d: [CatalogueItem], only base: String) -> Bool { d.filter { $0.releaseFormat != "Single" && NewMusic.base($0.name) == base }.count == 1 }
    private static func year(_ d: Date) -> Int { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c.component(.year, from: d) }
}

/// An artist's picture on Apple Music. The free catalogue has no artist pictures, but every artist's public
/// page names one for link previews (`og:image`), as it does for Messages and other apps.
public struct AppleArtistPictures: Sendable {
    let http: HTTPFetching
    let cache: ResponseCache?
    let limiter: RateLimiter
    let country: String
    static let maxAge: TimeInterval = 30 * 86_400

    public init(http: HTTPFetching, cache: ResponseCache?, country: String = "US", interval: TimeInterval = 2) {
        self.http = http; self.cache = cache; limiter = RateLimiter(interval: interval)
        let c = country.lowercased()
        self.country = c.count == 2 && c.allSatisfy { $0.isASCII && $0.isLetter } ? c : "us"
    }

    /// The address of the artist's picture with "{w}" and "{h}" for the size, or nil when Apple has none.
    public func picture(artistId: Int) async throws -> String? {
        let page = URL(string: "https://music.apple.com/\(country)/artist/\(artistId)")!
        if let c = cache?.get(page, maxAge: Self.maxAge) { return Self.stored(c) }
        await limiter.wait()
        let data: Data, code: Int
        do { (data, code) = try await http.get(page, headers: ["Accept": "text/html"]) } catch {
            if let c = cache?.stale(page) { return Self.stored(c) }
            throw OnlineError.offline("Apple Music")
        }
        guard code == 200 || code == 404 else {
            if let c = cache?.stale(page) { return Self.stored(c) }
            throw OnlineError.unavailable("Apple Music", code)
        }
        let found = code == 200 ? Self.parse(String(decoding: data, as: UTF8.self)) : nil
        cache?.put(page, Data((found ?? "").utf8))
        return found
    }

    private static func stored(_ d: Data) -> String? { d.isEmpty ? nil : String(decoding: d, as: UTF8.self) }

    /// Only a picture of the artist counts: Apple shows its logo or an album cover when it has none.
    static func parse(_ html: String) -> String? {
        let tag = try! NSRegularExpression(pattern: #"<meta[^>]*(?:property|name)="og:image(?::secure_url)?"[^>]*>"#, options: [.caseInsensitive])
        let content = try! NSRegularExpression(pattern: #"content="([^"]+)""#, options: [.caseInsensitive])
        for m in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let t = String(html[Range(m.range, in: html)!])
            guard let c = content.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { continue }
            let url = String(t[Range(c.range(at: 1), in: t)!]).replacingOccurrences(of: "&amp;", with: "&")
            guard let u = URL(string: url), u.scheme == "https", u.host?.hasSuffix(".mzstatic.com") == true,
                  url.contains("/AMCArtistImages") || url.contains("/Features"),
                  let r = url.range(of: #"/\d+x\d+[a-z]{0,2}(-\d+)?\.(jpg|jpeg|png|webp)$"#, options: .regularExpression) else { continue }
            return url.replacingCharacters(in: r, with: "/{w}x{h}cc.jpg")
        }
        return nil
    }

    public static func url(_ template: String, width: Int, height: Int) -> URL? {
        URL(string: template.replacingOccurrences(of: "{w}", with: "\(width)").replacingOccurrences(of: "{h}", with: "\(height)"))
    }
}

/// An artist who is close to another one, and who says so.
public struct SimilarArtist: Codable, Equatable, Sendable, Identifiable {
    /// Where the relationship comes from. Only `appleMusic` is Apple's own.
    public enum Basis: String, Codable, Sendable {
        case appleMusic
        /// A service that compares what people listen to (ListenBrainz, Last.fm).
        case listeners
        /// Artists of the catalogue whose songs are listed under the same exact genre.
        case catalogue
        /// No service named anybody: artists the user has or follows whose own genre is the same.
        case genre
    }
    public var name: String
    public var musicBrainzId: String?
    public var source: String
    public var basis: Basis
    public var catalogueId: Int?
    /// With "{w}" and "{h}".
    public var artwork: String?
    public var id: String { PrimaryArtist.key(name) }
    public init(name: String, musicBrainzId: String? = nil, source: String, basis: Basis = .listeners, catalogueId: Int? = nil, artwork: String? = nil) {
        self.name = name; self.musicBrainzId = musicBrainzId; self.source = source; self.basis = basis; self.catalogueId = catalogueId; self.artwork = artwork
    }
    public init(_ a: AppleMusicArtist) { self.init(name: a.name, source: AppleMusicAPI.sourceName, basis: .appleMusic, catalogueId: a.id, artwork: a.artwork) }

    /// Someone whose genres are known for certain (from their own songs or the catalogue).
    public struct Known: Equatable, Sendable {
        public let name: String, genres: [String], catalogueId: Int?
        public init(name: String, genres: [String], catalogueId: Int? = nil) { self.name = name; self.genres = genres; self.catalogueId = catalogueId }
    }
    /// The last resort: known artists with the same main genre, then those of a closely related one.
    /// Broad genres ("Electronic", "Alternative") prove nothing and are not compared. Nobody is added for being popular.
    public static func byGenre(of name: String, genres: [String], among known: [Known], limit: Int = 12) -> [SimilarArtist] {
        guard let mine = GenreProfile(own: genres), !mine.primary.broad else { return [] }
        let exact = Set(mine.all.filter { !$0.broad }.map(\.id))
        var seen: Set<String> = [PrimaryArtist.key(name)], scored: [(Known, Double)] = []
        for k in known {
            guard let p = GenreProfile(own: k.genres), !p.primary.broad else { continue }
            let c = GenreTaxonomy.compatibility(mine.primary, p.primary)
            guard c >= 0.8, seen.insert(PrimaryArtist.key(k.name)).inserted else { continue }
            scored.append((k, c + 0.05 * Double(exact.intersection(p.all.map(\.id)).count)))
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
        return scored.prefix(limit).map { SimilarArtist(name: $0.0.name, source: "Genre", basis: .genre, catalogueId: $0.0.catalogueId) }
    }

    /// Artists of catalogue songs that were searched for by genre. Only those listed under the same or a closely
    /// related exact genre count; who has more songs among the answers comes first.
    public static func ofGenre(_ songs: [CatalogueItem], of name: String, genres: [String], limit: Int = 24) -> [SimilarArtist] {
        var by: [String: (name: String, id: Int?, genre: [String], songs: Int, first: Int)] = [:]
        for (i, s) in songs.enumerated() {
            guard let a = s.artist, !PrimaryArtist.isCompilation(a) else { continue }
            let n = PrimaryArtist.withoutFeaturing(a), k = PrimaryArtist.key(n)
            guard !k.isEmpty else { continue }
            var e = by[k] ?? (n, s.artistId, [], 0, i)
            e.songs += 1; if let g = s.genre, !e.genre.contains(g) { e.genre.append(g) }
            by[k] = e
        }
        let known = by.values.sorted { $0.songs != $1.songs ? $0.songs > $1.songs : $0.first < $1.first }
        let fitting = Set(byGenre(of: name, genres: genres, among: known.map { Known(name: $0.name, genres: $0.genre, catalogueId: $0.id) }, limit: .max).map(\.id))
        return known.filter { fitting.contains(PrimaryArtist.key($0.name)) }.prefix(limit).map { SimilarArtist(name: $0.name, source: "Apple Music", basis: .catalogue, catalogueId: $0.id) }
    }

    /// Both lists in their own order, taken in turn; each artist once and never the artist themself.
    public static func merge(_ lists: [[SimilarArtist]], of name: String, limit: Int = 15) -> [SimilarArtist] {
        var seen: Set<String> = [PrimaryArtist.key(name)], out: [SimilarArtist] = []
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for l in lists where i < l.count && out.count < limit { if seen.insert(l[i].id).inserted { out.append(l[i]) } }
        }
        return out
    }
}

/// ListenBrainz (MetaBrainz): artists heard in the same listening sessions, by MusicBrainz identifier.
/// Open data, no account. Only the artist's public identifier is sent.
public struct ListenBrainzSimilar: Sendable {
    let get: PoliteGetter
    static let algorithm = "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30"
    public init(http: HTTPFetching, cache: ResponseCache?, version: String) {
        get = PoliteGetter(name: "ListenBrainz", http: http, cache: cache, limiter: RateLimiter(interval: 1.1), headers: ["User-Agent": SeemlessClient.userAgent(version: version)])
    }
    init(getter: PoliteGetter) { get = getter }

    public func similar(to musicBrainzId: String, limit: Int = 15) async throws -> [SimilarArtist] {
        guard UUID(uuidString: musicBrainzId) != nil else { return [] }
        let u = URL(string: "https://labs.api.listenbrainz.org/similar-artists/json?artist_mbids=\(musicBrainzId.lowercased())&algorithm=\(Self.algorithm)")!
        guard let rows = try await get.json(u) as? [[String: Any]] else { throw OnlineError.badResponse("ListenBrainz") }
        let scored = rows.compactMap { r -> (SimilarArtist, Double)? in
            guard let n = r["name"] as? String, !n.isEmpty, let id = r["artist_mbid"] as? String, id.lowercased() != musicBrainzId.lowercased() else { return nil }
            return (SimilarArtist(name: n, musicBrainzId: id, source: "ListenBrainz"), (r["score"] as? NSNumber)?.doubleValue ?? 0)
        }
        return scored.enumerated().sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }.prefix(limit).map { $0.element.0 }
    }
}
