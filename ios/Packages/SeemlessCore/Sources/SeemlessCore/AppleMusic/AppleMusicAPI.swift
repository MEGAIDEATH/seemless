import Foundation

// The official Apple Music API (api.music.apple.com). It needs a developer token, which Apple gives to paid
// members of its developer programme: MusicKit makes one for a signed app whose App ID has the MusicKit
// service, or the user enters their own. Seemless never takes one from Apple's website.
// The connection is handed in (`HTTPFetching`): the app signs the requests, the core only reads the answers.
//
// Without a token the public catalogue (`AppleMusicCatalogService`) does what it can; it has releases but
// no similar artists.

/// An artist as the Apple Music API describes them.
public struct AppleMusicArtist: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var genres: [String]
    /// With "{w}" and "{h}" for the size; nil when Apple has no picture.
    public var artwork: String?
    public var url: String?
    /// Apple's own words about the artist, where it has some.
    public var notes: String?
    public init(id: Int, name: String, genres: [String] = [], artwork: String? = nil, url: String? = nil, notes: String? = nil) {
        self.id = id; self.name = name; self.genres = genres; self.artwork = artwork; self.url = url; self.notes = notes
    }
}

public struct AppleMusicAPI: Sendable {
    /// The relationship views of an artist that Seemless reads.
    public enum View: String, CaseIterable, Sendable {
        case latestRelease = "latest-release", singles, fullAlbums = "full-albums", topSongs = "top-songs", similarArtists = "similar-artists"
        case liveAlbums = "live-albums", compilations = "compilation-albums"
        var maxAge: TimeInterval {
            switch self {
            case .latestRelease, .singles, .fullAlbums: return 6 * 3_600
            case .similarArtists: return 14 * 86_400
            case .topSongs, .liveAlbums, .compilations: return 3 * 86_400
            }
        }
    }
    /// One part of a longer list.
    public struct Page<Item: Sendable>: Sendable {
        public let items: [Item]
        /// Where the list goes on; nil at its end.
        public let next: String?
        public init(items: [Item], next: String?) { self.items = items; self.next = next }
    }

    public static let host = "https://api.music.apple.com"
    public static let sourceName = "Apple Music"
    let get: PoliteGetter
    public let storefront: String

    public init(http: HTTPFetching, cache: ResponseCache?, storefront: String) {
        self.init(getter: PoliteGetter(name: Self.sourceName, http: http, cache: cache, limiter: RateLimiter(interval: 0.25, burst: 8), headers: [:]), storefront: storefront)
    }
    init(getter: PoliteGetter, storefront: String = "us") {
        get = getter
        let s = storefront.lowercased()
        self.storefront = s.count == 2 && s.allSatisfy { $0.isASCII && $0.isLetter } ? s : "us"
    }

    // MARK: views

    /// Releases of one view (`latest-release`, `singles`, `full-albums`…).
    public func releases(_ view: View, artistId: Int, limit: Int = 25, next: String? = nil, fresh: Bool = false) async throws -> Page<CatalogueItem> {
        try await page(view, artistId, limit, next, fresh) { Self.item($0, artistId: artistId) }
    }
    public func topSongs(artistId: Int, limit: Int = 25, next: String? = nil) async throws -> Page<CatalogueItem> {
        try await page(.topSongs, artistId, limit, next, false) { Self.item($0) }
    }
    /// Artists Apple names as similar. Never the artist themself, nobody twice (also across pages, with `after`).
    public func similarArtists(artistId: Int, limit: Int = 25, next: String? = nil, after: [AppleMusicArtist] = []) async throws -> Page<AppleMusicArtist> {
        let p = try await page(.similarArtists, artistId, limit, next, false, Self.artist)
        var seen = Set(after.map(\.id)); seen.insert(artistId)
        return Page(items: p.items.filter { seen.insert($0.id).inserted }, next: p.next)
    }

    /// The whole discography: albums, singles and EPs, live albums and compilations, at most `pages` pages each.
    public func discography(artistId: Int, pages: Int = 4) async throws -> ArtistDiscography {
        var all: [CatalogueItem] = [], complete = true
        for v in [View.fullAlbums, .singles, .liveAlbums, .compilations] {
            var next: String?, n = 0
            repeat {
                let p: Page<CatalogueItem>
                do { p = try await releases(v, artistId: artistId, limit: 100, next: next) } catch OnlineError.notFound { break }   // an artist without such releases
                all += p.items; next = p.next; n += 1
            } while next != nil && n < pages
            if next != nil { complete = false }
        }
        return ArtistDiscography(artistId: artistId, releases: all, isComplete: complete)
    }

    /// What release monitoring needs: the latest release and the first page of albums and of singles and EPs.
    public func recentReleases(artistId: Int) async throws -> [CatalogueItem] {
        var out: [CatalogueItem] = [], seen = Set<String>(), answered = false
        for v in [View.latestRelease, .singles, .fullAlbums] {
            do {
                out += try await releases(v, artistId: artistId, limit: 25, fresh: true).items.filter { seen.insert($0.id).inserted }
                answered = true
            } catch OnlineError.notFound { continue }
        }
        guard answered else { throw OnlineError.notFound }
        return out
    }

    // MARK: artists

    public func artist(_ id: Int) async throws -> AppleMusicArtist? {
        var g = get; g.maxAge = 14 * 86_400
        return Self.resources(try await g.json(url("/v1/catalog/\(storefront)/artists/\(id)"))).first.flatMap(Self.artist)
    }
    /// The artist with exactly this name, else the same lead artist.
    public func findArtist(_ name: String) async throws -> AppleMusicArtist? {
        var g = get; g.maxAge = 30 * 86_400
        guard let o = try await g.json(url("/v1/catalog/\(storefront)/search?types=artists&limit=10&term=\(enc(name))")) as? [String: Any] else { throw OnlineError.badResponse(Self.sourceName) }
        let l = Self.resources((o["results"] as? [String: Any])?["artists"] ?? [:]).compactMap(Self.artist)
        return l.first { TextKey.fold($0.name) == TextKey.fold(name) } ?? l.first { PrimaryArtist.sameLead($0.name, name) }
    }

    // MARK: reading

    private func url(_ path: String) -> URL { URL(string: Self.host + path)! }

    private func page<T: Sendable>(_ view: View, _ id: Int, _ limit: Int, _ next: String?, _ fresh: Bool, _ read: ([String: Any]) -> T?) async throws -> Page<T> {
        var g = get; g.maxAge = fresh ? 1_800 : view.maxAge
        let first = "/v1/catalog/\(storefront)/artists/\(id)/view/\(view.rawValue)?limit=\(min(100, max(1, limit)))"
        // only addresses of the same service are followed
        let path = next.flatMap { n in n.hasPrefix("/v1/catalog/") ? n + (n.contains("limit=") ? "" : (n.contains("?") ? "&" : "?") + "limit=\(min(100, max(1, limit)))") : nil } ?? first
        guard let u = URL(string: Self.host + path), let o = try await g.json(u) as? [String: Any], o["data"] is [Any] else { throw OnlineError.badResponse(Self.sourceName) }
        let more = (o["next"] as? String).flatMap { $0.hasPrefix("/v1/") && $0 != next ? $0 : nil }
        return Page(items: Self.resources(o).compactMap(read), next: more)
    }

    static func resources(_ o: Any) -> [[String: Any]] { ((o as? [String: Any])?["data"] as? [[String: Any]]) ?? [] }
    private static func number(_ v: Any?) -> Int? { (v as? Int) ?? (v as? String).flatMap { Int($0) } }
    private static func text(_ v: Any?) -> String? { (v as? String).flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t } }
    private static func https(_ v: Any?) -> String? { text(v).flatMap { $0.hasPrefix("https://") ? $0 : nil } }

    static func artist(_ r: [String: Any]) -> AppleMusicArtist? {
        guard r["type"] as? String == "artists", let id = number(r["id"]), let a = r["attributes"] as? [String: Any], let name = text(a["name"]) else { return nil }
        let notes = a["editorialNotes"] as? [String: Any]
        return AppleMusicArtist(id: id, name: name, genres: ((a["genreNames"] as? [String]) ?? []).filter { $0 != "Music" },
                                artwork: https((a["artwork"] as? [String: Any])?["url"]), url: https(a["url"]), notes: (text(notes?["standard"]) ?? text(notes?["short"])).map(plain))
    }

    /// An album or a song as a catalogue entry. `artistId`: the artist whose own releases were asked for.
    static func item(_ r: [String: Any], artistId: Int? = nil) -> CatalogueItem? {
        guard let id = number(r["id"]), let a = r["attributes"] as? [String: Any], let name = text(a["name"]) else { return nil }
        let kind: CatalogueItem.Kind
        switch r["type"] as? String { case "albums": kind = .album; case "songs": kind = .track; default: return nil }
        var i = CatalogueItem(kind: kind, name: name)
        i.artist = text(a["artistName"]); i.artistId = artistId
        i.genre = ((a["genreNames"] as? [String]) ?? []).first { $0 != "Music" }
        i.releaseDate = text(a["releaseDate"])
        i.explicit = text(a["contentRating"]).map { $0 == "explicit" }
        i.artworkURL = https((a["artwork"] as? [String: Any])?["url"])?.replacingOccurrences(of: "{w}x{h}", with: "100x100").replacingOccurrences(of: "{f}", with: "jpg")
        i.copyright = text(a["copyright"])
        let link = https(a["url"])
        if kind == .album {
            i.albumId = id; i.album = name; i.albumArtist = i.artist; i.albumURL = link; i.trackCount = number(a["trackCount"])
            i.collectionType = (a["isCompilation"] as? Bool) == true ? "Compilation" : (a["isSingle"] as? Bool) == true ? "Single" : "Album"
        } else {
            i.trackId = id; i.album = text(a["albumName"]); i.trackURL = link
            i.albumId = link.flatMap(AppleMusicLink.init)?.albumId
            i.durationMs = number(a["durationInMillis"]).map(Int64.init); i.trackNumber = number(a["trackNumber"]); i.discNumber = number(a["discNumber"])
        }
        return i
    }

    /// Apple's notes carry a few HTML marks.
    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (k, v) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "’"), ("&nbsp;", " ")] { t = t.replacingOccurrences(of: k, with: v) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A link to Apple Music that somebody pasted or shared: an artist, an album or a song.
public struct AppleMusicLink: Equatable, Sendable {
    public enum Target: Equatable, Sendable { case artist(Int), album(Int), song(Int, album: Int?) }
    public let target: Target
    public let country: String?
    public var albumId: Int? { switch target { case .album(let a): return a; case .song(_, let a): return a; case .artist: return nil } }

    /// Nil for every address that is not one of these ("https://music.apple.com/us/album/name/123?i=456").
    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t), c.scheme == "https" || c.scheme == "http", let host = c.host?.lowercased(),
              ["music.apple.com", "geo.music.apple.com", "itunes.apple.com"].contains(host) else { return nil }
        var parts = c.path.split(separator: "/").map(String.init)
        var land: String?
        if let f = parts.first, f.count == 2 { land = f.lowercased(); parts.removeFirst() }
        guard let kind = parts.first, parts.count > 1, let last = parts.last else { return nil }
        guard let id = Int(last.hasPrefix("id") ? String(last.dropFirst(2)) : last), id > 0 else { return nil }
        country = land
        switch kind {
        case "artist": target = .artist(id)
        case "album":
            if let s = c.queryItems?.first(where: { $0.name == "i" })?.value.flatMap({ Int($0) }) { target = .song(s, album: id) } else { target = .album(id) }
        case "song": target = .song(id, album: nil)
        default: return nil
        }
    }

    /// Every different link in a pasted text, in order.
    public static func all(in text: String, limit: Int = 50) -> [AppleMusicLink] {
        var out: [AppleMusicLink] = []
        for w in text.split(whereSeparator: \.isWhitespace) {
            guard out.count < limit, let l = AppleMusicLink(w.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'(),;"))) else { continue }
            if !out.contains(l) { out.append(l) }
        }
        return out
    }
}
