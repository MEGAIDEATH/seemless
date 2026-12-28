import Foundation

/// What the user asked to download.
public enum DownloadScope: String, Codable, Sendable { case song, album, artist, selection }

/// The catalogue side of a download: which songs an album or an artist has.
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
    public func discography(_ artistId: Int) async throws -> [CatalogueItem] {
        let u = URL(string: "https://itunes.apple.com/lookup?id=\(artistId)&entity=album&limit=200&sort=recent&country=\(country)")!
        var seen = Set<String>()
        return try await items(u, .album).filter { $0.artistId == nil || $0.artistId == artistId }.filter { seen.insert($0.id).inserted }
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

/// What a download would do, shown before anything starts.
public struct DownloadPlan: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case available(SourceCandidate)
        case inLibrary(UUID)
        case inQueue
        /// The same recording is in the plan already, from another release.
        case duplicate
        case unavailable
    }
    public struct Entry: Equatable, Sendable, Identifiable {
        public let item: CatalogueItem
        public let status: Status
        public var id: String { item.id }
        public init(item: CatalogueItem, status: Status) { self.item = item; self.status = status }
        public var candidate: SourceCandidate? { if case .available(let c) = status { return c }; return nil }
    }

    public let scope: DownloadScope
    public let title: String
    public let entries: [Entry]
    /// Sources that could not be asked: songs may be missing only because of that.
    public let unreachable: [String]
    /// Releases whose songs the catalogue does not list (video albums, DJ mixes, some regional editions).
    public var unlisted: [CatalogueItem] = []

    public init(scope: DownloadScope, title: String, entries: [Entry], unreachable: [String] = []) {
        self.scope = scope; self.title = title; self.entries = entries; self.unreachable = unreachable
    }

    public var available: [Entry] { entries.filter { $0.candidate != nil } }
    public var unavailable: [Entry] { entries.filter { $0.status == .unavailable } }
    public var inLibrary: Int { entries.filter { if case .inLibrary = $0.status { return true }; return false }.count }
    public var inQueue: Int { entries.filter { $0.status == .inQueue }.count }
    public var duplicates: Int { entries.filter { $0.status == .duplicate }.count }
    /// Different songs, not counting the same recording twice.
    public var songCount: Int { entries.count - duplicates }
    public var albumCount: Int { Set(entries.compactMap { $0.item.albumId.map(String.init) ?? $0.item.album.map(TextKey.fold) }).count }
    /// Bytes of the files whose size the source gives, and how many files have no known size.
    public var knownBytes: Int64 { available.reduce(0) { $0 + ($1.candidate?.fileSize ?? 0) } }
    public var unknownSizes: Int { available.filter { $0.candidate?.fileSize == nil }.count }
    /// A guess for the storage check when sizes are missing: by length, at the usual rate of the file type.
    public var estimatedBytes: Int64 { available.reduce(0) { $0 + DownloadPlan.estimate($1.item, $1.candidate) } }
    /// What the songs take up once they are AAC files in the library.
    public var libraryBytes: Int64 { available.reduce(0) { $0 + DownloadPlan.finishedSize($1.item, $1.candidate) } }
    /// AAC files stay as they are; everything else becomes AAC at 256 kbit/s.
    public static func finishedSize(_ i: CatalogueItem, _ c: SourceCandidate?) -> Int64 {
        if let c, TrackMatchingService.preference(c, i) == 0 { return estimate(i, c) }
        return (i.durationMs ?? c?.durationMs ?? 240_000) * 32
    }
    /// Large enough to ask again.
    public var isLarge: Bool { available.count > 50 || estimatedBytes > 1_000_000_000 }

    public static func estimate(_ i: CatalogueItem, _ c: SourceCandidate?) -> Int64 {
        if let s = c?.fileSize { return s }
        let seconds = (i.durationMs ?? c?.durationMs ?? 240_000) / 1000
        let perSecond: Int64
        switch c?.kind { case .some(.mp3), .some(.aac), .some(.ogg): perSecond = 40_000; case .some(.flac): perSecond = 125_000; default: perSecond = 180_000 }
        return seconds * perSecond
    }

    /// `isrcs`: the known ISRCs of songs, by their identifier.
    /// `songs` in the order they should be downloaded. A recording that is on several releases is taken
    /// from the first full album that has it, else the first EP or single.
    public static func make(scope: DownloadScope, title: String, songs: [CatalogueItem], candidates: [SourceCandidate], unreachable: [String] = [],
                            isrcs: [String: [String]] = [:],
                            owned: OwnedSongs, queue: DownloadQueue) -> DownloadPlan {
        let queued = queue.songs
        var pool: [String: [SourceCandidate]] = [:]
        for c in candidates { pool[SongTitle(c.title, artist: c.artist).base, default: []].append(c) }
        // which entry keeps a recording that appears more than once
        var order = Array(songs.indices)
        func weight(_ i: CatalogueItem) -> Int { let n = i.trackCount ?? 99; return n > 6 ? 0 : n > 3 ? 1 : 2 }
        order.sort { weight(songs[$0]) != weight(songs[$1]) ? weight(songs[$0]) < weight(songs[$1]) : $0 < $1 }
        var seen = OwnedSongs(editions: true), keep = Set<Int>()
        for n in order where seen.find(songs[n]) == nil { keep.insert(n); seen.insert(id: UUID(), songs[n]) }
        let entries = songs.indices.map { n -> Entry in
            let s = songs[n]
            if !keep.contains(n) { return Entry(item: s, status: .duplicate) }
            if let id = owned.find(s) ?? owned.find(isrcs: isrcs[s.id] ?? []) { return Entry(item: s, status: .inLibrary(id)) }
            if queued.find(s) != nil { return Entry(item: s, status: .inQueue) }
            let near = pool[SongTitle(s.name, artist: s.artist).base] ?? []
            return Entry(item: s, status: TrackMatchingService.best(s, isrcs: isrcs[s.id] ?? [], among: near).map(Status.available) ?? .unavailable)
        }
        return DownloadPlan(scope: scope, title: title, entries: entries, unreachable: unreachable)
    }
}
