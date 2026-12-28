import Foundation

/// Music that can be downloaded for certain, found from the other side: not "is there a file for this chart
/// song", but "what do the authorized sources offer". The same rules as for every download apply
/// (`AudiusSource.candidate`, `InternetArchiveSource.allowed`).
public struct FreeMusicService: Sendable {
    public struct Release: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let artist: String
        public let genres: [String]
        public let year: Int?
        public let license: String?
        public var artworkURL: String { "https://archive.org/services/img/\(enc(id))" }
        public var pageURL: String { "https://archive.org/details/\(enc(id))" }
    }
    /// A song and the file it would be made from.
    public struct Song: Equatable, Sendable, Identifiable {
        public let item: CatalogueItem
        public let candidate: SourceCandidate
        public var id: String { candidate.id }
        /// For the download queue: nothing has to be matched, the file is the song.
        public var entry: DownloadPlan.Entry { .init(item: item, status: .available(candidate)) }
    }
    let audius: AudiusSource, archive: InternetArchiveSource

    public init(http: HTTPFetching, cache: ResponseCache?, version: String) {
        audius = AudiusSource(http: http, cache: cache); archive = InternetArchiveSource(http: http, cache: cache, version: version)
    }
    init(audius: AudiusSource, archive: InternetArchiveSource) { self.audius = audius; self.archive = archive }

    /// Popular songs on Audius that their verified artists offer for download.
    public func popularSongs(limit: Int = 30) async throws -> [Song] {
        var rows: [[String: Any]] = [], problem: Error?
        for time in ["month", "allTime"] {
            do { rows += try await audius.rows("\(AudiusSource.base)/tracks/trending?time=\(time)&limit=100&\(AudiusSource.app)") } catch { problem = error }
        }
        if rows.isEmpty, let problem { throw problem }
        return Array(Self.songs(rows).prefix(limit))
    }
    public func searchSongs(_ term: String, limit: Int = 30) async throws -> [Song] {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return [] }
        return Array(Self.songs(try await audius.rows("\(AudiusSource.base)/tracks/search?query=\(enc(t))&only_downloadable=true&\(AudiusSource.app)")).prefix(limit))
    }
    static func songs(_ rows: [[String: Any]]) -> [Song] {
        var seen = Set<String>()
        return rows.compactMap { r in
            guard let c = AudiusSource.candidate(r), let ms = c.durationMs, ms >= 30_000, seen.insert(TextKey.track(c.artist, c.title)).inserted else { return nil }
            return Song(item: item(c, genre: r["genre"] as? String, date: r["release_date"] as? String), candidate: c)
        }
    }

    /// Creative Commons releases of the Internet Archive's curated music collections, the most downloaded first.
    /// `term`: an artist, a title or a style.
    public func releases(matching term: String? = nil, limit: Int = 40) async throws -> [Release] {
        var q = "mediatype:audio AND collection:(\(InternetArchiveSource.collections.joined(separator: " OR "))) AND licenseurl:*creativecommons*"
        if let t = term?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { let l = luceneQuoted(t); q += " AND (creator:\(l) OR title:\(l) OR subject:\(l))" }
        let fields = ["identifier", "title", "creator", "licenseurl", "collection", "subject", "year"].map { "fl%5B%5D=\($0)" }.joined(separator: "&")
        let u = URL(string: "https://archive.org/advancedsearch.php?q=\(enc(q))&\(fields)&sort%5B%5D=downloads+desc&rows=\(limit)&page=1&output=json")!
        guard let o = try await archive.get.json(u) as? [String: Any], let docs = (o["response"] as? [String: Any])?["docs"] as? [[String: Any]] else { throw OnlineError.badResponse(archive.name) }
        return docs.compactMap(Self.release)
    }
    static func release(_ d: [String: Any]) -> Release? {
        guard InternetArchiveSource.allowed(d), let id = d["identifier"] as? String, let title = InternetArchiveSource.text(d["title"]), let artist = InternetArchiveSource.text(d["creator"]) else { return nil }
        let subjects = InternetArchiveSource.values(d["subject"]).flatMap { $0.split(whereSeparator: { $0 == ";" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) } }
        // subjects are free text: only those that are genres
        var seen = Set<String>()
        let genres = subjects.compactMap(GenreTaxonomy.genre).filter { ($0.family != .other || $0.broad) && seen.insert($0.id).inserted }.map(\.name)
        return Release(id: id, title: title, artist: artist, genres: Array(genres.prefix(3)), year: (d["year"] as? Int) ?? (d["year"] as? String).flatMap { Int($0.prefix(4)) },
                       license: InternetArchiveSource.licenseName(InternetArchiveSource.text(d["licenseurl"])))
    }

    /// The songs of a release in its own order, each with the best of its files.
    public func songs(of r: Release) async throws -> [Song] {
        guard let m = try await archive.get.json(URL(string: "https://archive.org/metadata/\(enc(r.id))")!) as? [String: Any] else { throw OnlineError.badResponse(archive.name) }
        return Self.songs(InternetArchiveSource.candidates(m, identifier: r.id), of: r)
    }
    static func songs(_ candidates: [SourceCandidate], of r: Release) -> [Song] {
        // the same song in several file types has the same name but for the ending
        func stem(_ c: SourceCandidate) -> String { TextKey.fold(c.title) + "|" + TextKey.fold(c.artist) }
        var order: [String] = [], groups: [String: [SourceCandidate]] = [:]
        for c in candidates where (c.durationMs ?? 0) >= 10_000 {
            let k = stem(c)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(c)
        }
        var n = 0
        return order.compactMap { k in
            let l = groups[k]!
            var i = item(l[0], genre: r.genres.first, date: r.year.map(String.init))
            i.album = l[0].album ?? r.title; i.albumArtist = r.artist
            guard let best = TrackMatchingService.best(i, among: l) else { return nil }
            n += 1
            i.trackNumber = n; i.artworkURL = i.artworkURL ?? r.artworkURL; i.durationMs = best.durationMs
            return Song(item: i, candidate: best)
        }
    }

    private static func item(_ c: SourceCandidate, genre: String?, date: String?) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: c.title)
        i.artist = c.artist; i.album = c.album; i.durationMs = c.durationMs; i.genre = genre; i.artworkURL = c.artworkURL
        i.releaseDate = SongDates.normalize(date)
        i.explicit = c.explicit
        return i
    }
}
