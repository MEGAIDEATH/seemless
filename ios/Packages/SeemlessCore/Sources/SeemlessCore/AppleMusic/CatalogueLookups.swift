import Foundation

/// Which songs an album has and which releases an artist has, from Apple's public catalogue.
extension ITunesDiscoveryClient {
    /// Albums that can be asked for in one request: the catalogue answers at most 200 rows at a time.
    public static func batches(_ albums: [CatalogueItem]) -> [[Int]] {
        var out: [[Int]] = [], songs = 0
        for a in albums {
            guard let id = a.albumId else { continue }
            let n = (a.trackCount ?? 20) + 1
            if out.isEmpty || songs + n > 180 || out[out.count - 1].count >= 20 { out.append([]); songs = 0 }
            out[out.count - 1].append(id); songs += n
        }
        return out
    }

    /// The songs of one batch, album by album in album order.
    public func albumSongs(_ albumIds: [Int]) async throws -> [CatalogueItem] {
        guard !albumIds.isEmpty else { return [] }
        let list = albumIds.map(String.init).joined(separator: ",")
        let u = URL(string: "https://itunes.apple.com/lookup?id=\(list)&entity=song&limit=200&country=\(country)")!
        let place = Dictionary(albumIds.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // the answer has the albums' own entries too, and those know the edition's date and copyright
        let albums = Dictionary(try await items(u, .album).compactMap { a in a.albumId.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        let songs = try await items(u, .track).map { s -> CatalogueItem in
            guard let a = s.albumId.flatMap({ albums[$0] }) else { return s }
            var s = s
            s.albumReleaseDate = a.releaseDate; s.copyright = s.copyright ?? a.copyright; s.collectionType = s.collectionType ?? a.collectionType
            if s.albumArtist == nil, let x = a.artist { s.albumArtist = x }
            return s
        }
        return songs.enumerated().sorted { a, b in
            func key(_ x: (offset: Int, element: CatalogueItem)) -> [Int] {
                [x.element.albumId.flatMap { place[$0] } ?? .max, x.element.discNumber ?? 1, x.element.trackNumber ?? .max, x.offset]
            }
            return key(a).lexicographicallyPrecedes(key(b))
        }.map(\.element)
    }

    /// Albums, EPs and singles listed under one artist, newest first (at most 200, the catalogue's limit).
    /// `maxAge`: how old a kept answer may be.
    public func discography(_ artistId: Int, maxAge: TimeInterval? = nil) async throws -> [CatalogueItem] {
        let u = URL(string: "https://itunes.apple.com/lookup?id=\(artistId)&entity=album&limit=200&sort=recent&country=\(country)")!
        var seen = Set<String>(), g = get
        if let maxAge { g.maxAge = maxAge }
        return try await rows(u, .album, g).items.filter { $0.artistId == nil || $0.artistId == artistId }.filter { seen.insert($0.id).inserted }
    }

    /// The catalogue's entry for a song that is known by name only.
    public func findSong(title: String, artist: String, durationMs: Int64? = nil) async throws -> CatalogueItem? {
        let u = URL(string: "https://itunes.apple.com/search?media=music&entity=song&limit=25&country=\(country)&term=" + enc(title + " " + artist))!
        let want = SongTitle(title, artist: artist)
        let hits = try await items(u, .track).filter { SongTitle($0.name, artist: $0.artist) == want && PrimaryArtist.sameLead($0.artist ?? "", artist) }
        guard let d = durationMs else { return hits.first }
        func distance(_ i: CatalogueItem) -> Int64 { i.durationMs.map { abs($0 - d) } ?? Int64.max }
        return hits.min { distance($0) < distance($1) }
    }

    /// The catalogue's entry for an album that is known by name only.
    public func findAlbum(title: String, artist: String) async throws -> CatalogueItem? {
        let u = URL(string: "https://itunes.apple.com/search?media=music&entity=album&limit=25&country=\(country)&term=" + enc(title + " " + artist))!
        let hits = try await items(u, .album).filter { PrimaryArtist.sameLead($0.artist ?? "", artist) }
        let exact = TextKey.fold(title), base = NewMusic.base(title)
        return hits.first { TextKey.fold($0.name) == exact } ?? hits.first { NewMusic.base($0.name) == base }
    }

    private func items(_ u: URL, _ kind: CatalogueItem.Kind) async throws -> [CatalogueItem] { try await rows(u, kind, get).items }

    /// Any question to the Search and Lookup service: the entries of one kind, and how many rows came.
    func answer(_ question: String, _ kind: CatalogueItem.Kind, maxAge: TimeInterval) async throws -> (items: [CatalogueItem], rows: Int) {
        var g = get; g.maxAge = maxAge
        return try await rows(URL(string: "https://itunes.apple.com/\(question)&country=\(country)")!, kind, g)
    }

    private func rows(_ u: URL, _ kind: CatalogueItem.Kind, _ g: PoliteGetter) async throws -> (items: [CatalogueItem], rows: Int) {
        guard let o = try await g.json(u) as? [String: Any] else { throw OnlineError.badResponse("Apple iTunes Search") }
        let wrapper: String
        switch kind { case .track: wrapper = "track"; case .album: wrapper = "collection"; case .artist: wrapper = "artist" }
        let all = (o["results"] as? [[String: Any]]) ?? []
        var seen = Set<String>()
        return (all.filter { ($0["wrapperType"] as? String) == wrapper }.compactMap { CatalogueItem.parse($0, requested: kind) }.filter { seen.insert($0.id).inserted }, all.count)
    }
}

extension CatalogueItem {
    /// "Album", "EP", "Single" or "Compilation".
    public var releaseFormat: String { releaseType.label }
}
