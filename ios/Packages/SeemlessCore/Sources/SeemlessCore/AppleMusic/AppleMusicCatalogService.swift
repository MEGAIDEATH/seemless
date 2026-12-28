import Foundation

// Seemless's own reader of Apple's music catalogue. The way it is divided (search, artist, album, song,
// complete discography, typed errors, answers cached by kind) follows the MIT-licensed project
// omkarcloud/apple-music-scraper; the code is Seemless's own.
//
// Everything comes from Apple's public Search and Lookup service and public charts, which need no key.
// The private service behind music.apple.com is not used: it only answers with a token taken from
// Apple's website. What the public service leaves out (ISRC, label, credits) is added by
// `MusicMetadataResolver`.
//
// The catalogue only describes music. Audio is found by `AudioSourceResolver`, never here: the
// catalogue's 30-second previews are not read.

/// How long an answer stays good.
enum CatalogueAge {
    static let charts: TimeInterval = 6 * 3_600
    static let search: TimeInterval = 86_400
    static let releases: TimeInterval = 3 * 86_400
    static let songs: TimeInterval = 14 * 86_400
}

/// The catalogue of one country, divided by what is asked for. All parts share one connection, one
/// cache on disk and one request limit.
public struct AppleMusicCatalogService: Sendable {
    public let search: AppleMusicSearchService
    public let artists: AppleMusicArtistService
    public let albums: AppleMusicAlbumService
    public let tracks: AppleMusicTrackService
    public let discographies: ArtistDiscographyService
    public let charts: AppleMusicChartService
    let client: ITunesDiscoveryClient
    public var country: String { client.country }

    /// Apple allows about 20 requests a minute. Four may follow each other directly, so that looking
    /// around does not wait.
    static let limiter = RateLimiter(interval: 4, burst: 4)

    public init(http: HTTPFetching, cache: ResponseCache?, country: String = "US") {
        self.init(client: ITunesDiscoveryClient(http: http, cache: cache, country: country, limiter: Self.limiter))
    }
    init(client c: ITunesDiscoveryClient) {
        client = c
        search = AppleMusicSearchService(client: c)
        artists = AppleMusicArtistService(client: c)
        albums = AppleMusicAlbumService(client: c)
        tracks = AppleMusicTrackService(client: c)
        discographies = ArtistDiscographyService(client: c)
        charts = AppleMusicChartService(client: c)
    }
}

/// Searches the catalogue for songs, albums or artists.
public struct AppleMusicSearchService: Sendable {
    let client: ITunesDiscoveryClient
    /// Apple returns at most 200 hits and has no further pages, so more is asked for in one larger step.
    public static let firstLimit = 50
    public static let fullLimit = 200

    public struct Page: Equatable, Sendable {
        public let items: [CatalogueItem]
        /// Asking for the full list may bring more.
        public let mayHaveMore: Bool
    }

    public func search(_ term: String, kind: CatalogueItem.Kind, full: Bool = false) async throws -> Page {
        let t = term.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !t.isEmpty else { return Page(items: [], mayHaveMore: false) }
        let limit = full ? Self.fullLimit : Self.firstLimit
        let entity: String
        switch kind { case .track: entity = "song"; case .album: entity = "album"; case .artist: entity = "musicArtist" }
        let a = try await client.answer("search?media=music&entity=\(entity)&limit=\(limit)&term=\(enc(t))", kind, maxAge: CatalogueAge.search)
        return Page(items: a.items, mayHaveMore: !full && a.rows >= limit)
    }
}

/// One song of the catalogue.
public struct AppleMusicTrackService: Sendable {
    let client: ITunesDiscoveryClient

    /// Songs by identifier, in the order asked for. Identifiers the catalogue does not know (in this country) are missing.
    public func tracks(ids: [Int]) async throws -> [CatalogueItem] {
        var out: [CatalogueItem] = []
        for n in stride(from: 0, to: ids.count, by: 150) {
            let part = ids[n..<min(n + 150, ids.count)]
            let l = try await client.answer("lookup?id=\(part.map(String.init).joined(separator: ","))", .track, maxAge: CatalogueAge.songs).items
            let by = Dictionary(l.compactMap { i in i.trackId.map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
            out += part.compactMap { by[$0] }
        }
        return out
    }
    /// The complete entry of a song that is known in part: by its identifier, else by title, artist and length.
    public func complete(_ s: CatalogueItem) async throws -> CatalogueItem? {
        if let id = s.trackId, let i = try await tracks(ids: [id]).first { return i }
        return try await client.findSong(title: s.name, artist: s.artist ?? "", durationMs: s.durationMs)
    }
}

/// Albums and their songs.
public struct AppleMusicAlbumService: Sendable {
    let client: ITunesDiscoveryClient

    public func find(title: String, artist: String) async throws -> CatalogueItem? { try await client.findAlbum(title: title, artist: artist) }
    /// The songs of one album in album order.
    public func songs(_ albumId: Int) async throws -> [CatalogueItem] { try await client.albumSongs([albumId]) }
    /// The songs of many releases, several releases to a request. `progress` is 0…1.
    public func songs(of releases: [CatalogueItem], progress: @Sendable (Double) -> Void = { _ in }) async throws -> [CatalogueItem] {
        let batches = ITunesDiscoveryClient.batches(releases)
        var out: [CatalogueItem] = []
        for (n, b) in batches.enumerated() {
            try Task.checkCancellation()
            progress(Double(n) / Double(batches.count))
            out += try await client.albumSongs(b)
        }
        return out
    }
}

/// Artists: who they are and their best known songs. (All releases: `ArtistDiscographyService`.)
public struct AppleMusicArtistService: Sendable {
    let client: ITunesDiscoveryClient

    public func identifier(_ name: String) async throws -> Int? { try await client.artistId(name) }
    public func artist(_ id: Int) async throws -> CatalogueItem? {
        try await client.answer("lookup?id=\(id)", .artist, maxAge: 90 * 86_400).items.first
    }
    /// In the catalogue's own order, the most popular first.
    public func popular(_ id: Int, limit: Int = 25) async throws -> [CatalogueItem] { try await client.songs(artistIds: [id], perArtist: limit, newest: false) }
}

/// The kinds of release a discography is divided into.
public enum ReleaseType: String, Codable, Sendable, CaseIterable, Hashable {
    case album, ep, single, compilation
    public var label: String { switch self { case .album: return "Album"; case .ep: return "EP"; case .single: return "Single"; case .compilation: return "Compilation" } }
    public var plural: String { switch self { case .album: return "Albums"; case .ep: return "EPs"; case .single: return "Singles"; case .compilation: return "Compilations" } }
}

/// Every release of an artist, by kind, newest first.
public struct ArtistDiscography: Equatable, Sendable {
    public let artistId: Int
    public let releases: [CatalogueItem]
    /// Apple lists at most 200 releases of an artist; false when there may be more.
    public let isComplete: Bool

    public init(artistId: Int, releases: [CatalogueItem], isComplete: Bool = true) {
        self.artistId = artistId; self.isComplete = isComplete
        var seen = Set<String>()
        self.releases = releases.filter { seen.insert($0.id).inserted }.enumerated().sorted { a, b in
            let x = a.element.releaseDate ?? "", y = b.element.releaseDate ?? ""
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }
    public func releases(_ types: Set<ReleaseType>) -> [CatalogueItem] { releases.filter { types.contains($0.releaseType) } }
    /// Albums first, then EPs, singles and compilations; kinds without a release are left out.
    public var groups: [(type: ReleaseType, releases: [CatalogueItem])] { Self.groups(releases) }
    public static func groups(_ l: [CatalogueItem]) -> [(type: ReleaseType, releases: [CatalogueItem])] {
        let by = Dictionary(grouping: l, by: \.releaseType)
        return ReleaseType.allCases.compactMap { t in by[t].map { (t, $0) } }
    }
}

public struct ArtistDiscographyService: Sendable {
    let client: ITunesDiscoveryClient

    public func discography(_ artistId: Int, name: String? = nil) async throws -> ArtistDiscography {
        let first = try await client.discography(artistId)
        guard first.count >= 190, let name else { return ArtistDiscography(artistId: artistId, releases: first) }
        // the lookup ends at 200 releases; a search in another order finds some of the older ones
        let more = (try? await client.answer("search?media=music&entity=album&attribute=artistTerm&limit=200&term=\(enc(name))", .album, maxAge: CatalogueAge.releases).items) ?? []
        return ArtistDiscography(artistId: artistId, releases: first + more.filter { $0.artistId == artistId }, isComplete: false)
    }
}

/// Apple Music's public charts: the most played songs and albums of a country.
public struct AppleMusicChartService: Sendable {
    let client: ITunesDiscoveryClient
    /// The current address first, then the one it replaced.
    static let hosts = ["rss.marketingtools.apple.com", "rss.applemarketingtools.com"]

    public func mostPlayed(_ kind: CatalogueItem.Kind, limit: Int = 50) async throws -> [CatalogueItem] {
        guard kind != .artist else { return [] }
        var get = client.get; get.maxAge = CatalogueAge.charts
        var problem: Error = OnlineError.notFound
        for h in Self.hosts {
            let u = URL(string: "https://\(h)/api/v2/\(client.country.lowercased())/music/most-played/\(limit)/\(kind == .track ? "songs" : "albums").json")!
            do {
                guard let o = try await get.json(u) as? [String: Any], let list = Self.items(o, kind) else { throw OnlineError.badResponse("Apple Music charts") }
                return try await complete(list, kind)
            } catch {
                if Task.isCancelled { throw error }
                problem = error
            }
        }
        throw problem
    }

    /// Chart entries name only title, artist and picture. The catalogue adds length, album and numbers;
    /// without its answer the chart is shown as it is.
    private func complete(_ l: [CatalogueItem], _ kind: CatalogueItem.Kind) async throws -> [CatalogueItem] {
        let ids = l.compactMap { kind == .track ? $0.trackId : $0.albumId }
        guard !ids.isEmpty else { return l }
        let full: [CatalogueItem]
        do { full = try await client.answer("lookup?id=\(ids.map(String.init).joined(separator: ","))", kind, maxAge: CatalogueAge.songs).items }
        catch { if Task.isCancelled { throw error }; return l }
        let by = Dictionary(full.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return l.map { by[$0.id] ?? $0 }
    }

    static func items(_ o: [String: Any], _ kind: CatalogueItem.Kind) -> [CatalogueItem]? {
        guard let rows = (o["feed"] as? [String: Any])?["results"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return rows.compactMap { r in
            guard let name = r["name"] as? String, let id = (r["id"] as? String).flatMap({ Int($0) }) ?? (r["id"] as? Int) else { return nil }
            var i = CatalogueItem(kind: kind, name: name)
            if kind == .track { i.trackId = id } else { i.albumId = id; i.album = name }
            i.artist = r["artistName"] as? String
            i.artistId = (r["artistId"] as? String).flatMap { Int($0) }
            i.releaseDate = r["releaseDate"] as? String
            i.artworkURL = r["artworkUrl100"] as? String
            i.genre = ((r["genres"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.first { $0 != "Music" }
            i.explicit = (r["contentAdvisoryRating"] as? String).map { $0.lowercased().hasPrefix("explic") }
            let link = (r["url"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }
            if kind == .track { i.trackURL = link } else { i.albumURL = link }
            return i
        }.filter { seen.insert($0.id).inserted }
    }
}

extension CatalogueItem {
    private static let compilationName = try! NSRegularExpression(pattern: #"\b(greatest hits|(the )?(very )?best of|anthology|essentials|the essential|the collection|the singles|compilation)\b"#)

    /// Apple writes " - Single" and " - EP" into the name of a release; everything else is an album, however few songs it has.
    public var releaseType: ReleaseType {
        let title = (kind == .track ? album : name) ?? name, n = title.lowercased()
        if n.hasSuffix("- single") || collectionType?.lowercased() == "single" && !n.hasSuffix(" ep") { return .single }
        if n.hasSuffix("- ep") || n.hasSuffix(" ep") { return .ep }
        if collectionType?.lowercased() == "compilation" || PrimaryArtist.isCompilation(albumArtist ?? (kind == .album ? artist : nil) ?? "") { return .compilation }
        let f = TextKey.fold(title)
        return Self.compilationName.firstMatch(in: f, range: NSRange(f.startIndex..., in: f)) != nil ? .compilation : .album
    }
}
