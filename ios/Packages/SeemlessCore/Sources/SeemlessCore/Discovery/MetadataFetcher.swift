import Foundation

// The Metadata Fetcher: catalogue information for songs, albums and artists from the Apify Actor
// `brunofin/apple-itunes-media-fetcher`, run with the user's own Apify token.
//
// The Actor is reached only through `CatalogueSource`. When it cannot be used (no token, offline,
// limits) the caller gets the reason; no other service is asked in its place.
// Only a search term (names and titles) and the store country are sent.

// MARK: - What the Actor returns

/// One entry of the catalogue. Everything the Actor did not return stays nil: nothing is filled in.
public struct CatalogueItem: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case track, album, artist }
    public var kind: Kind
    /// The title of the song or album, or the artist's name.
    public var name: String
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var trackId: Int?
    public var albumId: Int?
    public var artistId: Int?
    public var genre: String?
    /// As sent by the catalogue (ISO 8601).
    public var releaseDate: String?
    public var durationMs: Int64?
    public var trackNumber: Int?
    public var trackCount: Int?
    public var discNumber: Int?
    public var discCount: Int?
    public var explicit: Bool?
    public var artworkURL: String?
    public var trackURL: String?
    public var albumURL: String?
    public var artistURL: String?
    public var copyright: String?
    public var country: String?
    /// "Album" or "Compilation", where the catalogue says so.
    public var collectionType: String?
    /// When this edition of a song's album came out; `releaseDate` of a song can be an earlier, original release.
    public var albumReleaseDate: String?
    /// Apple's 30-second preview of a song.
    public var previewURL: String?

    public init(kind: Kind, name: String) { self.kind = kind; self.name = name }

    public var id: String {
        let n: Int?
        switch kind { case .track: n = trackId; case .album: n = albumId; case .artist: n = artistId }
        return kind.rawValue + ":" + (n.map(String.init) ?? TextKey.fold([name, artist ?? "", album ?? ""].joined(separator: "\u{1}")))
    }
    public var year: Int? { releaseDate.flatMap { Int($0.prefix(4)) } }
    public var releaseDay: Date? { releaseDate.flatMap(Self.day) }

    /// The catalogue's dates are midnight in the store's time zone; the calendar day is what counts.
    static func day(_ s: String) -> Date? {
        let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...12).contains(p[1]), (1...31).contains(p[2]) else { return nil }
        var c = DateComponents(); c.year = p[0]; c.month = p[1]; c.day = p[2]
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: c)
    }

    /// The artwork address for a size (the catalogue's addresses name their size: ".../100x100bb.jpg").
    public func artwork(pixels: Int) -> String? {
        guard let u = artworkURL else { return nil }
        guard let r = u.range(of: #"/\d+x\d+(bb|cc|sr)?(-\d+)?\.(jpg|png|webp)$"#, options: .regularExpression) else { return u }
        return u.replacingCharacters(in: r, with: "/\(pixels)x\(pixels)bb.jpg")
    }

    /// Reads one item of the Actor's dataset. Field names are matched without regard to case or
    /// separators ("trackName", "track_name"), and values may be numbers or text.
    public static func parse(_ raw: [String: Any], requested: Kind) -> CatalogueItem? {
        var f: [String: Any] = [:]
        for (k, v) in raw where !(v is NSNull) { f[k.lowercased().filter { $0.isLetter || $0.isNumber }] = v }
        func text(_ keys: String...) -> String? {
            for k in keys {
                if let s = f[k] as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { return t } }
            }
            return nil
        }
        func number(_ keys: String...) -> Int? {
            for k in keys {
                if let i = f[k] as? Int { return i }
                if let d = f[k] as? Double, d.isFinite, abs(d) < 9e15 { return Int(d) }
                if let s = f[k] as? String, let i = Int(s) { return i }
            }
            return nil
        }
        func link(_ keys: String...) -> String? {
            for k in keys { if let s = f[k] as? String, s.hasPrefix("https://"), URL(string: s) != nil { return s } }
            return nil
        }
        // music videos, films and so on are not songs
        if requested == .track, let k = text("kind"), !["song", "musictrack", "music-track"].contains(k.lowercased()) { return nil }

        let name: String?
        switch requested {
        case .track: name = text("trackname", "trackcensoredname", "title", "name")
        case .album: name = text("collectionname", "albumname", "collectioncensoredname", "title", "name")
        case .artist: name = text("artistname", "name", "title")
        }
        guard let name else { return nil }
        var i = CatalogueItem(kind: requested, name: name)
        i.artistId = number("artistid")
        i.genre = text("primarygenrename", "primarygenre", "genre")
        i.artistURL = link("artistviewurl", "artistlinkurl", "artisturl")
        i.artworkURL = link("artworkurl600", "artworkurl512", "artworkurl100", "artworkurl60", "artworkurl30", "artworkurl", "artwork")
        i.country = text("country")
        guard requested != .artist else { i.artist = name; return i }
        i.artist = text("artistname", "artist")
        i.albumArtist = text("collectionartistname", "albumartist")
        i.albumId = number("collectionid", "albumid")
        i.albumURL = link("collectionviewurl", "albumurl")
        i.releaseDate = text("releasedate")
        i.collectionType = text("collectiontype")
        i.trackCount = number("trackcount")
        i.discCount = number("disccount")
        i.copyright = text("copyright")
        func explicit(_ s: String?) -> Bool? {
            switch s?.lowercased() { case "explicit": return true; case "notexplicit", "cleaned": return false; default: return nil }
        }
        if requested == .track {
            i.album = text("collectionname", "albumname", "album")
            i.trackId = number("trackid")
            i.trackURL = link("trackviewurl", "trackurl")
            i.previewURL = link("previewurl")
            i.durationMs = number("tracktimemillis", "durationms").map(Int64.init)
            i.trackNumber = number("tracknumber")
            i.discNumber = number("discnumber")
            i.explicit = explicit(text("trackexplicitness")) ?? (f["explicit"] as? Bool)
        } else {
            i.album = name
            i.explicit = explicit(text("collectionexplicitness")) ?? (f["explicit"] as? Bool)
        }
        return i
    }
}

/// What a song in the library is in the catalogue, kept with the song after the user saved it.
public struct CatalogueInfo: Codable, Equatable, Sendable {
    public var trackId: Int?
    public var albumId: Int?
    public var artistId: Int?
    public var releaseDate: String?
    public var trackCount: Int?
    public var discCount: Int?
    public var explicit: Bool?
    public var trackURL: String?
    public var albumURL: String?
    public var artistURL: String?
    public var copyright: String?
    public var collectionType: String?
    /// The catalogue's genre, kept beside the file's own tag (nil in entries saved by older versions).
    public var genre: String?
    /// ISRC, label, writers and so on, from another source than the catalogue (see `MusicMetadataResolver`).
    public var credits: SongCredits?
    public var source: String
    public var savedAt: Date

    public init(_ i: CatalogueItem, source: String = MetadataFetcherClient.sourceName, savedAt: Date = Date()) {
        trackId = i.kind == .track ? i.trackId : nil
        albumId = i.albumId; artistId = i.artistId; releaseDate = i.releaseDate; trackCount = i.trackCount; discCount = i.discCount
        explicit = i.kind == .track ? i.explicit : nil
        trackURL = i.trackURL; albumURL = i.albumURL; artistURL = i.artistURL; copyright = i.copyright; collectionType = i.collectionType; genre = i.genre
        self.source = source
        self.savedAt = Date(timeIntervalSince1970: savedAt.timeIntervalSince1970.rounded(.down))
    }

    /// Takes over what an album entry says about the album, keeping what is known about the song itself.
    public func merging(album: CatalogueItem, savedAt: Date = Date()) -> CatalogueInfo {
        var n = CatalogueInfo(album, savedAt: savedAt)
        // another edition's song entry does not belong to this album
        if albumId == nil || albumId == n.albumId { n.trackId = trackId; n.trackURL = trackURL; n.explicit = explicit; n.credits = credits }
        return n
    }
    public var releaseDay: Date? { releaseDate.flatMap(CatalogueItem.day) }
}

// MARK: - Errors

public enum FetcherError: Error, Equatable, LocalizedError {
    case turnedOff
    case noToken
    case tokenRejected
    /// A token with limited permissions that lacks the ones needed (see the documentation).
    case notPermitted
    case outOfCredit
    case rateLimited
    case dailyLimit(Int)
    case actorUnavailable
    case timedOut
    case offline
    case runFailed
    case unavailable(Int)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .turnedOff: return "Turn on Online Information in Settings to use the Metadata Fetcher."
        case .noToken: return "Add your Apify token in Settings to use the Metadata Fetcher."
        case .tokenRejected: return "Apify did not accept the token. Check it in Settings, or create a new one."
        case .notPermitted: return "This Apify token may not run the Metadata Fetcher or read its results. Check the token's permissions."
        case .outOfCredit: return "Your Apify account has reached its usage limit."
        case .rateLimited: return "Apify is getting too many requests. Try again in a minute."
        case .dailyLimit(let n): return "The Metadata Fetcher has made \(n) requests today, which is its limit. Saved results still work."
        case .actorUnavailable: return "The Metadata Fetcher's Actor is not available on Apify."
        case .timedOut: return "The search took too long and was stopped."
        case .offline: return "Apify could not be reached. Check the internet connection."
        case .runFailed: return "The search ran on Apify but did not finish."
        case .unavailable(let code): return "Apify is not available right now (HTTP \(code)). Try again later."
        case .badResponse: return "Apify sent an answer Seemless could not read."
        }
    }

    /// `type` is Apify's machine-readable error name (`{"error": {"type": …}}`).
    static func from(status: Int, type: String?) -> FetcherError {
        let t = type ?? ""
        if t.contains("run-timeout") || t.contains("timed-out") { return .timedOut }
        if t.contains("run-failed") || t.contains("run-aborted") { return .runFailed }
        if t.contains("usage") || t.contains("credit") || t.contains("payment") { return .outOfCredit }
        if t.contains("token-not") || t.contains("user-or-token") { return .tokenRejected }
        switch status {
        case 401: return .tokenRejected
        case 402: return .outOfCredit
        case 403: return .notPermitted
        case 404: return .actorUnavailable
        case 408: return .timedOut
        case 429: return .rateLimited
        default: return status >= 500 ? .unavailable(status) : .runFailed
        }
    }
}

// MARK: - Limits

/// What one search may cost, and how many are allowed in a day.
public struct FetcherLimits: Equatable, Sendable {
    /// Entries asked for in one search; anything larger is cut to `maxResults`.
    public var maxResults = 50
    /// Apify stops a run after this many seconds.
    public var runSeconds = 45
    public var memoryMB = 1024
    /// Upper limit for one run, should the Actor (free as of December 2026) ever charge by result.
    public var maxChargeUSD = 0.02
    public var runsPerDay = 100
    public init() {}
}

/// Counts the searches of the current day, so that no bug or loop can spend the user's Apify credit.
public final class RunBudget: @unchecked Sendable {
    private struct Saved: Codable { var day: String; var count: Int }
    private let file: URL?
    private let lock = NSLock()
    private var saved: Saved
    public init(file: URL?) {
        self.file = file
        saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved(day: "", count: 0)
    }
    private static func day(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
    public func used(now: Date = Date()) -> Int { lock.lock(); defer { lock.unlock() }; return saved.day == Self.day(now) ? saved.count : 0 }
    /// Counts one search if the day's limit allows it.
    public func take(limit: Int, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let d = Self.day(now)
        if saved.day != d { saved = Saved(day: d, count: 0) }
        guard saved.count < limit else { return false }
        saved.count += 1
        if let file, let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        return true
    }
}

// MARK: - Client

public protocol HTTPPosting: Sendable {
    /// POST `body`; returns the answer and HTTP status. Throws only for transport failures.
    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (Data, Int)
}

public struct CatalogueQuery: Equatable, Sendable {
    public var kind: CatalogueItem.Kind
    public var term: String
    public var country: String
    public var limit: Int
    public init(kind: CatalogueItem.Kind, term: String, country: String = "US", limit: Int = 10) {
        self.kind = kind
        self.term = term.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let c = country.uppercased()
        self.country = c.count == 2 && c.allSatisfy { $0.isASCII && $0.isLetter } ? c : "US"
        self.limit = max(1, limit)
    }
    public static func track(title: String, artist: String?, country: String = "US", limit: Int = 10) -> CatalogueQuery {
        CatalogueQuery(kind: .track, term: [title, artist ?? ""].joined(separator: " "), country: country, limit: limit)
    }
    public static func album(title: String, artist: String?, country: String = "US", limit: Int = 10) -> CatalogueQuery {
        CatalogueQuery(kind: .album, term: [title, artist ?? ""].joined(separator: " "), country: country, limit: limit)
    }
    public static func artist(_ name: String, country: String = "US", limit: Int = 25) -> CatalogueQuery {
        CatalogueQuery(kind: .artist, term: name, country: country, limit: limit)
    }
}

/// Where catalogue information comes from. The app knows only this, so another way of running the
/// Actor (for example a server of the user's own) can take its place without touching the screens.
public protocol CatalogueSource: Sendable {
    func search(_ q: CatalogueQuery, maxAge: TimeInterval) async throws -> [CatalogueItem]
}

/// Runs the Actor through Apify's API and keeps its results. One search at a time; the same search is
/// answered from the cache; a run that may have started is never repeated automatically.
public actor MetadataFetcherClient: CatalogueSource {
    public static let actorName = "brunofin/apple-itunes-media-fetcher"
    public static let sourceName = "Metadata Fetcher"
    public static let month: TimeInterval = 30 * 86_400

    private let http: HTTPPosting
    private let cache: ResponseCache?
    private let budget: RunBudget
    private let limits: FetcherLimits
    private let token: @Sendable () -> String?
    private let backoff: @Sendable () async -> Void
    /// The search in progress (the next one waits for it).
    private var last: Task<[CatalogueItem], Error>?

    public init(http: HTTPPosting, cache: ResponseCache?, budget: RunBudget, limits: FetcherLimits = FetcherLimits(),
                backoff: @escaping @Sendable () async -> Void = { try? await Task.sleep(nanoseconds: 3_000_000_000) },
                token: @escaping @Sendable () -> String?) {
        self.http = http; self.cache = cache; self.budget = budget; self.limits = limits; self.backoff = backoff; self.token = token
    }

    public func search(_ q: CatalogueQuery, maxAge: TimeInterval = MetadataFetcherClient.month) async throws -> [CatalogueItem] {
        guard !q.term.isEmpty else { return [] }
        let previous = last
        let task = Task { () throws -> [CatalogueItem] in
            _ = await previous?.result
            try Task.checkCancellation()
            return try await self.run(q, maxAge: maxAge)
        }
        last = task
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func run(_ q: CatalogueQuery, maxAge: TimeInterval) async throws -> [CatalogueItem] {
        let limit = min(q.limit, limits.maxResults)
        let key = Self.cacheKey(q, limit: limit)
        if let d = cache?.get(key, maxAge: maxAge), let items = Self.items(d, q.kind) { return items }
        // an older answer is better than none when Apify cannot be used right now
        func orOlder(_ e: FetcherError) throws -> [CatalogueItem] {
            if let d = cache?.stale(key), let items = Self.items(d, q.kind) { return items }
            throw e
        }
        guard let t = token(), !t.isEmpty else { throw FetcherError.noToken }
        let body = try JSONSerialization.data(withJSONObject: Self.input(q, limit: limit), options: [.sortedKeys])
        let headers = ["Authorization": "Bearer " + t, "Content-Type": "application/json", "Accept": "application/json"]
        var retried = false
        while true {
            guard budget.take(limit: limits.runsPerDay) else { return try orOlder(.dailyLimit(limits.runsPerDay)) }
            let data: Data, status: Int
            do { (data, status) = try await http.post(Self.url(limits, limit: limit), headers: headers, body: body, timeout: TimeInterval(limits.runSeconds + 15)) }
            catch {
                if Task.isCancelled { throw CancellationError() }
                if (error as? URLError)?.code == .timedOut { return try orOlder(.timedOut) }
                return try orOlder(.offline)
            }
            if (200..<300).contains(status) {
                if Self.isError(data) { return try orOlder(.runFailed) }
                guard let items = Self.items(data, q.kind) else { throw FetcherError.badResponse }
                cache?.put(key, data)
                return items
            }
            let type = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
            let e = FetcherError.from(status: status, type: type?["type"] as? String)
            // refused before anything ran: safe to ask once more
            if e == .rateLimited && !retried { retried = true; await backoff(); try Task.checkCancellation(); continue }
            switch e {
            case .rateLimited, .timedOut, .unavailable, .runFailed, .outOfCredit: return try orOlder(e)
            default: throw e
            }
        }
    }

    static func url(_ l: FetcherLimits, limit: Int) -> URL {
        var c = URLComponents(string: "https://api.apify.com/v2/acts/" + actorName.replacingOccurrences(of: "/", with: "~") + "/run-sync-get-dataset-items")!
        c.queryItems = [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "clean", value: "true"), URLQueryItem(name: "limit", value: "\(limit)"),
                        URLQueryItem(name: "timeout", value: "\(l.runSeconds)"), URLQueryItem(name: "memory", value: "\(l.memoryMB)"),
                        URLQueryItem(name: "maxItems", value: "\(limit)"), URLQueryItem(name: "maxTotalChargeUsd", value: "\(l.maxChargeUSD)")]
        return c.url!
    }

    static func input(_ q: CatalogueQuery, limit: Int) -> [String: Any] {
        // The Actor's own artist search does not work: it asks Apple for the entity "artist", which Apple
        // refuses (400; checked 2026-12-27). Albums name their artist with id and page, so an artist is
        // looked up through the albums (see `artists`).
        let entity = q.kind == .track ? "musicTrack" : "album"
        return ["term": q.term, "entity": entity, "attribute": "all", "media": "all", "country": q.country, "limit": limit]
    }

    /// A name for the cached answer (never requested): the search without the token.
    static func cacheKey(_ q: CatalogueQuery, limit: Int) -> URL {
        var c = URLComponents(string: "https://api.apify.com/seemless-cache/" + q.kind.rawValue)!
        c.queryItems = [URLQueryItem(name: "term", value: TextKey.fold(q.term)), URLQueryItem(name: "country", value: q.country), URLQueryItem(name: "limit", value: "\(limit)")]
        return c.url!
    }

    static func items(_ d: Data, _ kind: CatalogueItem.Kind) -> [CatalogueItem]? {
        guard let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        if kind == .artist { return artists(rows) }
        return rows.compactMap { CatalogueItem.parse($0, requested: kind) }.filter { seen.insert($0.id).inserted }
    }
}

extension MetadataFetcherClient {
    /// A run can succeed and still hold nothing but an error message from Apple as its only entry.
    static func isError(_ d: Data) -> Bool {
        guard let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]], !rows.isEmpty else { return false }
        return rows.allSatisfy { ($0["error"] as? String)?.isEmpty == false }
    }

    /// The artists named by album entries, the one with most albums first. Only what the entries say
    /// about the artist is taken: name, id, page and usual genre. An album cover is not an artist picture.
    static func artists(_ rows: [[String: Any]]) -> [CatalogueItem] {
        var order: [Int] = [], albums: [Int: [CatalogueItem]] = [:]
        for r in rows {
            guard let a = CatalogueItem.parse(r, requested: .album), let id = a.artistId, a.artist != nil else { continue }
            if albums[id] == nil { order.append(id) }
            albums[id, default: []].append(a)
        }
        func most(_ v: [String]) -> String? {
            var n: [String: Int] = [:]
            for x in v { n[x, default: 0] += 1 }
            let top = n.values.max() ?? 0
            return v.first { n[$0] == top }
        }
        var out: [(CatalogueItem, Int)] = []
        for id in order {
            let list = albums[id] ?? []
            guard let name = most(list.compactMap(\.artist)) else { continue }
            var i = CatalogueItem(kind: .artist, name: name)
            i.artist = name; i.artistId = id
            i.genre = most(list.compactMap(\.genre)); i.artistURL = list.compactMap(\.artistURL).first; i.country = list.first?.country
            out.append((i, list.count))
        }
        return out.enumerated().sorted { a, b in a.element.1 != b.element.1 ? a.element.1 > b.element.1 : a.offset < b.offset }.map { $0.element.0 }
    }
}

// MARK: - Matching

/// Orders catalogue results by how well they fit a song, album or artist of the library.
public enum CatalogueMatcher {
    public struct Match: Equatable, Sendable, Identifiable {
        public var item: CatalogueItem
        /// 0…1
        public var score: Double
        /// Same title and artist and, where both are known, the same length: safe to suggest first.
        public var confident: Bool
        public var id: String { item.id }
    }

    public static func rank(_ items: [CatalogueItem], title: String, artist: String?, album: String? = nil, durationMs: Int64? = nil) -> [Match] {
        var out: [(Match, Int)] = []
        for (n, i) in items.enumerated() {
            var score = 0.0
            let sameTitle = TextKey.title(i.name) == TextKey.title(title)
            if sameTitle { score += 0.45 } else if overlaps(i.name, title) { score += 0.15 }
            var sameArtist = false
            if let artist, !artist.isEmpty {
                sameArtist = [i.artist, i.albumArtist].compactMap { $0 }.contains { PrimaryArtist.sameLead($0, artist) }
                if sameArtist { score += 0.3 }
            }
            if let album, let a = i.album, i.kind == .track {
                if TextKey.fold(a) == TextKey.fold(album) { score += 0.15 } else if TextKey.title(a) == TextKey.title(album) { score += 0.1 }
            }
            var sameLength = true
            if let durationMs, durationMs > 0, let d = i.durationMs, d > 0 {
                let diff = abs(d - durationMs)
                sameLength = diff <= 3_000
                if sameLength { score += 0.1 } else if diff > 15_000 { score -= 0.15 }
            }
            let confident = sameTitle && sameLength && (sameArtist || i.kind == .artist)
            out.append((Match(item: i, score: min(1, max(0, score)), confident: confident), n))
        }
        // equal scores keep the catalogue's own order
        out.sort { a, b in a.0.score != b.0.score ? a.0.score > b.0.score : a.1 < b.1 }
        return out.map { $0.0 }
    }

    private static func overlaps(_ a: String, _ b: String) -> Bool {
        let x = TextKey.fold(a), y = TextKey.fold(b)
        return !x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x))
    }

    /// Pairs the songs of a local album with the catalogue's song entries of one album.
    /// Every entry is used once; songs without a match are left out.
    public static func pair(_ tracks: [Track], with items: [CatalogueItem]) -> [UUID: CatalogueItem] {
        var left = items.filter { $0.kind == .track }
        var out: [UUID: CatalogueItem] = [:]
        for t in tracks {
            let k = TextKey.title(t.title)
            let same = left.indices.filter { TextKey.title(left[$0].name) == k }
            func distance(_ i: Int) -> Int64 { left[i].durationMs.map { abs($0 - t.durationMs) } ?? 60_000 }
            guard let best = same.min(by: { distance($0) < distance($1) }) else { continue }
            out[t.id] = left.remove(at: best)
        }
        return out
    }
}

// MARK: - Albums

/// What saving a catalogue album would change in the songs of a local album.
public struct AlbumProposal: Equatable, Sendable, Identifiable {
    public var trackId: UUID
    public var title: String
    public var item: CatalogueItem?
    public var changes: [MetadataApplication.Proposal]
    public var id: UUID { trackId }

    /// Album artist, genre and year for every song, and track and disc numbers for the songs that were
    /// found. Titles and artists of single songs are not touched; the same rules as for one song apply
    /// (a field the user edited is proposed but not ticked).
    public static func make(tracks: [Track], album: CatalogueItem, songs: [CatalogueItem]) -> [AlbumProposal] {
        let pairs = CatalogueMatcher.pair(tracks, with: songs.filter { album.albumId == nil || $0.albumId == album.albumId })
        return tracks.map { t in
            let song = pairs[t.id]
            var f: [FieldCandidates] = []
            func add(_ field: TagField, _ v: String?) {
                guard let v, !v.isEmpty else { return }
                let c = (value: v, source: MetadataFetcherClient.sourceName)
                f.append(FieldCandidates(field: field, values: [c], chosen: c))
            }
            add(.album, album.name)
            add(.albumArtist, album.albumArtist ?? album.artist)
            add(.genre, album.genre)
            add(.year, album.year.map(String.init))
            add(.track, song?.trackNumber.map(String.init))
            add(.disc, song?.discNumber.map(String.init))
            let m = ReconciledMetadata(fields: f, musicBrainzRecordingId: nil, musicBrainzArtistId: nil, uncertain: false, candidates: [])
            return AlbumProposal(trackId: t.id, title: t.title, item: song, changes: MetadataApplication.proposals(for: t, from: m))
        }
    }
}
