import Foundation

// Online metadata sources used for recognition results and artist information: MusicBrainz (recording,
// release and artist identity, dates, genres, members, links), the Apple iTunes Search API (catalog
// metadata for display and matching), Wikidata/Wikipedia (artist summary, with attribution).
// Only names, identifiers and ISRCs are sent — never audio, never listening history.
// The network itself is injected (`HTTPFetching`) so everything here is tested with recorded responses.

public protocol HTTPFetching: Sendable {
    /// GET `url`; returns the body and HTTP status. Throws only for transport failures (offline…).
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int)
}

public enum OnlineError: Error, Equatable, LocalizedError {
    case offline(String)
    case unavailable(String, Int)
    case notFound
    case badResponse(String)
    public var errorDescription: String? {
        switch self {
        case .offline(let s): return "No connection to \(s)."
        case .unavailable(let s, let code): return "\(s) is not available right now (HTTP \(code)). Try again later."
        case .notFound: return "Nothing was found."
        case .badResponse(let s): return "\(s) sent an answer Seemless could not read."
        }
    }
}

public enum SeemlessClient {
    /// Identifies Seemless to services that ask for it (MusicBrainz requires a meaningful User-Agent).
    public static func userAgent(version: String) -> String {
        "Seemless/\(version) ( https://github.com/MEGAIDEATH/seemless )"
    }
}

/// At most one request per `interval` to a service (MusicBrainz: one per second).
public actor RateLimiter {
    private let interval: TimeInterval
    /// Requests that may follow each other without a pause after a quiet time.
    private let burst: Int
    private var next = Date.distantPast
    private let sleep: @Sendable (TimeInterval) async -> Void
    public init(interval: TimeInterval, burst: Int = 0, sleep: @escaping @Sendable (TimeInterval) async -> Void = { s in try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1e9)) }) {
        self.interval = interval; self.burst = burst; self.sleep = sleep
    }
    /// Waits for this caller's slot.
    public func wait() async {
        let now = Date()
        let start = max(now, next.addingTimeInterval(-Double(burst) * interval))
        next = max(now, next).addingTimeInterval(interval)
        let delay = start.timeIntervalSince(now)
        if delay > 0 { await sleep(delay) }
    }
}

/// Responses cached on disk by URL, so information stays available offline and is not fetched twice.
public final class ResponseCache: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    private func file(_ url: URL) -> URL {
        var d = StreamingZip.Digest(); d.update(Data(url.absoluteString.utf8))
        return directory.appendingPathComponent(d.sha256Hex() + ".json")
    }
    public func get(_ url: URL, maxAge: TimeInterval, now: Date = Date()) -> Data? {
        lock.lock(); defer { lock.unlock() }
        let f = file(url)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path), let m = attrs[.modificationDate] as? Date,
              now.timeIntervalSince(m) <= maxAge else { return nil }
        return try? Data(contentsOf: f)
    }
    /// Cached data of any age (used when the service is unreachable).
    public func stale(_ url: URL) -> Data? { lock.lock(); defer { lock.unlock() }; return try? Data(contentsOf: file(url)) }
    public func put(_ url: URL, _ data: Data) { lock.lock(); defer { lock.unlock() }; try? data.write(to: file(url), options: .atomic) }
    public func clear() { lock.lock(); defer { lock.unlock() }; try? FileManager.default.removeItem(at: directory); try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    /// Removes the oldest answers until at most `maxBytes` are left.
    public func trim(maxBytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        var files = items.map { u -> (URL, Int64, Date) in
            let v = try? u.resourceValues(forKeys: keys)
            return (u, Int64(v?.fileSize ?? 0), v?.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(Int64(0)) { $0 + $1.1 }
        guard total > maxBytes else { return }
        files.sort { $0.2 < $1.2 }
        for f in files where total > maxBytes { if (try? FileManager.default.removeItem(at: f.0)) != nil { total -= f.1 } }
    }
    public var byteCount: Int64 {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// A JSON GET with caching, rate limiting and polite retries on 503 / 429.
struct PoliteGetter: Sendable {
    let name: String
    let http: HTTPFetching
    let cache: ResponseCache?
    let limiter: RateLimiter?
    let headers: [String: String]
    var maxAge: TimeInterval = 30 * 86_400
    var retries = 2
    var backoff: @Sendable (Int) async -> Void = { attempt in try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 1e9)) }

    func json(_ url: URL) async throws -> Any {
        if let c = cache?.get(url, maxAge: maxAge), let o = try? JSONSerialization.jsonObject(with: c) { return o }
        var attempt = 0
        while true {
            await limiter?.wait()
            let data: Data, code: Int
            do { (data, code) = try await http.get(url, headers: headers) }
            catch {
                if let s = cache?.stale(url), let o = try? JSONSerialization.jsonObject(with: s) { return o }
                throw OnlineError.offline(name)
            }
            if code == 200 {
                guard let o = try? JSONSerialization.jsonObject(with: data) else { throw OnlineError.badResponse(name) }
                cache?.put(url, data)
                return o
            }
            if code == 404 { throw OnlineError.notFound }
            if (code == 503 || code == 429) && attempt < retries { attempt += 1; await backoff(attempt); continue }
            if let s = cache?.stale(url), let o = try? JSONSerialization.jsonObject(with: s) { return o }
            throw OnlineError.unavailable(name, code)
        }
    }
}

func enc(_ s: String) -> String {
    var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}
func luceneQuoted(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

// MARK: - MusicBrainz

public struct MBArtistCredit: Equatable, Sendable, Codable { public var name: String; public var id: String?; public var joinPhrase: String }
public struct MBRelease: Equatable, Sendable, Codable {
    public var id: String; public var title: String; public var date: String?; public var country: String?
    public var status: String?; public var primaryType: String?; public var secondaryTypes: [String]
    public var year: Int? { date.flatMap { Int($0.prefix(4)) } }
}
public struct MBRecording: Equatable, Sendable, Codable {
    public var id: String; public var title: String; public var score: Int; public var lengthMs: Int?
    public var credits: [MBArtistCredit]; public var releases: [MBRelease]; public var genres: [String]; public var isrcs: [String]
    public var artistCredit: String { credits.map { $0.name + $0.joinPhrase }.joined() }
    public var primaryArtistId: String? { credits.first?.id }
    public var primaryArtistName: String? { credits.first?.name }
    /// The earliest official album release, else the earliest release.
    public var bestRelease: MBRelease? {
        let sorted = releases.sorted { ($0.date ?? "9999") < ($1.date ?? "9999") }
        return sorted.first { $0.status == "Official" && $0.primaryType == "Album" && $0.secondaryTypes.isEmpty }
            ?? sorted.first { $0.status == "Official" } ?? sorted.first
    }
}

public struct MusicBrainzClient: Sendable {
    let get: PoliteGetter
    public static let base = "https://musicbrainz.org/ws/2/"
    public init(http: HTTPFetching, cache: ResponseCache?, limiter: RateLimiter, version: String) {
        get = PoliteGetter(name: "MusicBrainz", http: http, cache: cache, limiter: limiter,
                           headers: ["User-Agent": SeemlessClient.userAgent(version: version), "Accept": "application/json"])
    }
    init(getter: PoliteGetter) { get = getter }

    /// Recordings for an ISRC (exact identity, as reported by Shazam).
    public func recordings(isrc: String) async throws -> [MBRecording] {
        let u = URL(string: Self.base + "isrc/\(enc(isrc))?fmt=json&inc=artist-credits+releases+release-groups+genres")!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return ((o["recordings"] as? [[String: Any]]) ?? []).map { Self.recording($0, score: 100) }
    }

    public func searchRecordings(title: String, artist: String?) async throws -> [MBRecording] {
        var q = "recording:" + luceneQuoted(title)
        if let a = artist, !a.isEmpty { q += " AND artist:" + luceneQuoted(a) }
        let u = URL(string: Self.base + "recording/?fmt=json&limit=10&query=" + enc(q))!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return ((o["recordings"] as? [[String: Any]]) ?? []).map { Self.recording($0, score: $0["score"] as? Int ?? 0) }
    }

    public func searchArtists(_ name: String) async throws -> [(id: String, name: String, score: Int, disambiguation: String?)] {
        let u = URL(string: Self.base + "artist/?fmt=json&limit=5&query=" + enc("artist:" + luceneQuoted(name)))!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return ((o["artists"] as? [[String: Any]]) ?? []).compactMap { a in
            guard let id = a["id"] as? String, let n = a["name"] as? String else { return nil }
            return (id, n, a["score"] as? Int ?? 0, a["disambiguation"] as? String)
        }
    }

    /// Artist with genres, tags, URL relations (website, Wikidata…) and member relations.
    public func artist(id: String) async throws -> [String: Any] {
        let u = URL(string: Self.base + "artist/\(enc(id))?fmt=json&inc=genres+tags+url-rels+artist-rels")!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return o
    }

    public func releaseGroups(artistId: String) async throws -> [[String: Any]] {
        let u = URL(string: Self.base + "release-group?fmt=json&limit=100&type=album%7Cep&artist=\(enc(artistId))")!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return (o["release-groups"] as? [[String: Any]]) ?? []
    }

    static func recording(_ r: [String: Any], score: Int) -> MBRecording {
        let credits = ((r["artist-credit"] as? [[String: Any]]) ?? []).map { c -> MBArtistCredit in
            let a = c["artist"] as? [String: Any]
            return MBArtistCredit(name: c["name"] as? String ?? a?["name"] as? String ?? "", id: a?["id"] as? String, joinPhrase: c["joinphrase"] as? String ?? "")
        }
        let releases = ((r["releases"] as? [[String: Any]]) ?? []).compactMap { x -> MBRelease? in
            guard let id = x["id"] as? String, let t = x["title"] as? String else { return nil }
            let rg = x["release-group"] as? [String: Any]
            return MBRelease(id: id, title: t, date: x["date"] as? String, country: x["country"] as? String, status: x["status"] as? String,
                             primaryType: rg?["primary-type"] as? String, secondaryTypes: (rg?["secondary-types"] as? [String]) ?? [])
        }
        let genres = (((r["genres"] as? [[String: Any]]) ?? []) + ((r["tags"] as? [[String: Any]]) ?? []))
            .sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }.compactMap { $0["name"] as? String }
        var seen = Set<String>()
        return MBRecording(id: r["id"] as? String ?? "", title: r["title"] as? String ?? "", score: score, lengthMs: r["length"] as? Int,
                           credits: credits, releases: releases, genres: genres.filter { seen.insert($0.lowercased()).inserted },
                           isrcs: (r["isrcs"] as? [String]) ?? [])
    }
}

// MARK: - iTunes Search API

/// One catalog result. Apple's artwork URLs are shown with attribution and a link, never stored in the
/// library: the Search API terms allow using its content to promote the items, not as free artwork.
public struct ITunesTrack: Equatable, Sendable, Codable {
    public var trackId: Int?; public var title: String; public var artist: String; public var album: String?
    public var genre: String?; public var releaseDate: String?; public var artworkURL: String?; public var viewURL: String?
    public var trackNumber: Int?; public var discNumber: Int?; public var durationMs: Int?
    public var year: Int? { releaseDate.flatMap { Int($0.prefix(4)) } }
}

public struct ITunesSearchClient: Sendable {
    let get: PoliteGetter
    public init(http: HTTPFetching, cache: ResponseCache?, country: String = "US") {
        get = PoliteGetter(name: "Apple iTunes Search", http: http, cache: cache, limiter: RateLimiter(interval: 3.0), headers: [:])
        self.country = country
    }
    init(getter: PoliteGetter, country: String = "US") { get = getter; self.country = country }
    let country: String

    public func searchSongs(title: String, artist: String?) async throws -> [ITunesTrack] {
        let term = [title, artist ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        let u = URL(string: "https://itunes.apple.com/search?media=music&entity=song&limit=10&country=\(country)&term=" + enc(term))!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("Apple iTunes Search") }
        return ((o["results"] as? [[String: Any]]) ?? []).compactMap(Self.track)
    }

    static func track(_ r: [String: Any]) -> ITunesTrack? {
        guard let t = r["trackName"] as? String, let a = r["artistName"] as? String else { return nil }
        return ITunesTrack(trackId: r["trackId"] as? Int, title: t, artist: a, album: r["collectionName"] as? String, genre: r["primaryGenreName"] as? String,
                           releaseDate: r["releaseDate"] as? String, artworkURL: r["artworkUrl100"] as? String, viewURL: r["trackViewUrl"] as? String,
                           trackNumber: r["trackNumber"] as? Int, discNumber: r["discNumber"] as? Int, durationMs: r["trackTimeMillis"] as? Int)
    }
}

// MARK: - Wikidata / Wikipedia

public struct WikiSummary: Equatable, Sendable, Codable {
    public var title: String; public var extract: String; public var url: String
    /// The article's picture, only when it is on Wikimedia Commons (free licences; the article's own
    /// non-free pictures are left out), and the page naming its author and licence.
    public var imageURL: String?
    public var imagePageURL: String?
    /// "Text from Wikipedia, CC BY-SA 4.0" with the article link: the licence requires attribution.
    public var attribution: String { "From Wikipedia, the free encyclopedia (CC BY-SA 4.0)" }
}

public struct WikipediaClient: Sendable {
    let get: PoliteGetter
    public init(http: HTTPFetching, cache: ResponseCache?, version: String, language: String = "en") {
        get = PoliteGetter(name: "Wikipedia", http: http, cache: cache, limiter: RateLimiter(interval: 0.5),
                           headers: ["User-Agent": SeemlessClient.userAgent(version: version)])
        self.language = language
    }
    init(getter: PoliteGetter, language: String = "en") { get = getter; self.language = language }
    let language: String

    /// Wikidata entity → the Wikipedia article in `language` → its summary.
    public func summary(wikidataId: String) async throws -> WikiSummary {
        let u = URL(string: "https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&props=sitelinks&sitefilter=\(language)wiki&ids=\(enc(wikidataId))")!
        guard let o = try await get.json(u) as? [String: Any], let e = (o["entities"] as? [String: Any])?[wikidataId] as? [String: Any],
              let title = ((e["sitelinks"] as? [String: Any])?["\(language)wiki"] as? [String: Any])?["title"] as? String else { throw OnlineError.notFound }
        return try await summary(title: title)
    }

    public func summary(title: String) async throws -> WikiSummary {
        let path = title.replacingOccurrences(of: " ", with: "_")
        let u = URL(string: "https://\(language).wikipedia.org/api/rest_v1/page/summary/" + enc(path))!
        guard let o = try await get.json(u) as? [String: Any], let extract = o["extract"] as? String, !extract.isEmpty else { throw OnlineError.notFound }
        let link = ((o["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String ?? "https://\(language).wikipedia.org/wiki/\(path)"
        if (o["type"] as? String) == "disambiguation" { throw OnlineError.notFound }
        var s = WikiSummary(title: o["title"] as? String ?? title, extract: extract, url: link)
        if let img = (o["originalimage"] as? [String: Any])?["source"] as? String, let p = Self.commonsPage(img) {
            s.imageURL = (o["thumbnail"] as? [String: Any])?["source"] as? String ?? img
            s.imagePageURL = p
            // the original can be tens of megabytes: it is used only when it is a sensible size
            if let w = (o["originalimage"] as? [String: Any])?["width"] as? Int, w <= 2000, !img.lowercased().hasSuffix(".svg") { s.imageURL = img }
        }
        return s
    }

    /// "https://upload.wikimedia.org/wikipedia/commons/a/ab/Name.jpg" → the file's page on Commons.
    static func commonsPage(_ image: String) -> String? {
        let base = "https://upload.wikimedia.org/wikipedia/commons/"
        guard image.hasPrefix(base), let name = image.split(separator: "/").last, !name.isEmpty else { return nil }
        return "https://commons.wikimedia.org/wiki/File:\(name)"
    }
}
