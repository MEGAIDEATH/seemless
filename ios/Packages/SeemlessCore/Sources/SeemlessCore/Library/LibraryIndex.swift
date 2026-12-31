import Foundation

// The library seen as albums and artists, with stable identifiers, plus sorting and search.
//
// Identity: an album is identified by its normalised album artist (or artist) and album title
// (`TextKey.album`), so "The Beatles – Abbey Road" and "Beatles – abbey road " are one album, two
// albums with the same title by different artists stay apart, and the identifier never depends on
// import order or on a position in an array. Songs without an album tag are grouped per artist under
// "Unknown Album". The index is immutable and `Sendable`: it is built, sorted and searched off the main
// thread and handed to the UI as a value.

public struct AlbumID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }
}

public struct ArtistID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }
}

public struct AlbumSummary: Identifiable, Equatable, Sendable {
    public let id: AlbumID
    public let title: String
    public let artist: String
    public let artistId: ArtistID
    /// The year the album first came out where the songs say so, else its newest song's year.
    public let year: Int?
    /// The year of this edition when it is a later one.
    public let editionYear: Int?
    public let genre: String?
    /// Disc, track number, title order.
    public let trackIds: [UUID]
    public let durationMs: Int64
    /// The first song (in album order) that has artwork; nil when none has.
    public let artworkTrackId: UUID?
    public let addedAt: Date
    public let lastPlayedAt: Date?
    public let playCount: Int
    public let favoriteCount: Int
    public let isUnknownAlbum: Bool
    public var trackCount: Int { trackIds.count }
}

public struct ArtistSummary: Identifiable, Equatable, Sendable {
    public let id: ArtistID
    public let name: String
    public let albumIds: [AlbumID]
    public let trackIds: [UUID]
    public let playCount: Int
    public let lastPlayedAt: Date?
    public let favoriteCount: Int
    public let artworkTrackId: UUID?
}

public enum LibraryIdentity {
    /// The name the song's album is listed under (see `PrimaryArtist`), or nil for no or a placeholder artist.
    public static func primaryName(_ t: Track, _ r: PrimaryArtist) -> String? {
        guard let p = r.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) else { return nil }
        // "Various Artists" is a placeholder for history keys, but in the library it groups compilations
        if PrimaryArtist.isCompilation(p) { return p }
        return TextKey.artist(p) != nil ? p : nil
    }
    public static func artistId(_ t: Track, resolver: PrimaryArtist? = nil) -> ArtistID {
        let r = resolver ?? PrimaryArtist(tracks: [t])
        return ArtistID(primaryName(t, r).map(PrimaryArtist.key) ?? "unknown-artist")
    }
    public static func albumId(_ t: Track, resolver: PrimaryArtist? = nil) -> AlbumID {
        let r = resolver ?? PrimaryArtist(tracks: [t])
        let artist = artistId(t, resolver: r).raw
        if let album = t.album, TextKey.album(t.albumArtist ?? t.artist, album) != nil {
            return AlbumID((artist == "unknown-artist" ? "?" : artist) + "\u{1}" + TextKey.fold(album))
        }
        return AlbumID("unknown-album\u{1}" + artist)
    }
    static func albumOrder(_ a: Track, _ b: Track) -> Bool {
        let da = a.discNumber ?? 1, db = b.discNumber ?? 1
        if da != db { return da < db }
        let ta = a.trackNumber ?? Int.max, tb = b.trackNumber ?? Int.max
        if ta != tb { return ta < tb }
        let c = a.title.localizedStandardCompare(b.title)
        if c != .orderedSame { return c == .orderedAscending }
        return a.id.uuidString < b.id.uuidString
    }
}

public struct LibraryIndex: Sendable {
    public let tracks: [UUID: Track]
    public let albums: [AlbumID: AlbumSummary]
    public let artists: [ArtistID: ArtistSummary]
    public let albumOfTrack: [UUID: AlbumID]
    public let artistOfTrack: [UUID: ArtistID]
    /// Folded title/artist/album/composer/genre text of each song (for filtering lists).
    public let searchText: [UUID: String]
    /// Increases each time the app rebuilds the index (views use it to know their sorted copy is stale).
    public let generation: Int
    /// Folded search text per song, album and artist.
    let songText: [(UUID, String)]
    let albumText: [(AlbumID, String)]
    let artistText: [(ArtistID, String)]

    public static let empty = LibraryIndex(tracks: [])

    public init(tracks list: [Track], generation: Int = 0) {
        self.generation = generation
        var tracks: [UUID: Track] = [:]
        var byAlbum: [AlbumID: [Track]] = [:]
        let resolver = PrimaryArtist(tracks: list)
        for t in list { tracks[t.id] = t; byAlbum[LibraryIdentity.albumId(t, resolver: resolver), default: []].append(t) }
        var albums: [AlbumID: AlbumSummary] = [:], albumOfTrack: [UUID: AlbumID] = [:]
        for (id, ts) in byAlbum {
            let sorted = ts.sorted(by: LibraryIdentity.albumOrder)
            let first = sorted[0]
            // the most common spelling among the songs is shown
            func common(_ f: (Track) -> String?) -> String? {
                var n: [String: Int] = [:]
                for t in sorted { if let v = f(t)?.trimmingCharacters(in: .whitespaces), !v.isEmpty { n[v, default: 0] += 1 } }
                return n.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
            }
            let unknown = id.raw.hasPrefix("unknown-album")
            let artistName = common { $0.albumArtist } ?? common { $0.artist } ?? "Unknown Artist"
            // one old song on a compilation does not date the album: every song must name an original year
            let originals = sorted.compactMap(\.dates.originalYear), edition = sorted.compactMap(\.year).max()
            let original = originals.count == sorted.count ? originals.max() : nil
            albums[id] = AlbumSummary(id: id, title: unknown ? "Unknown Album" : (common { $0.album } ?? first.displayAlbum), artist: artistName,
                                      artistId: LibraryIdentity.artistId(first, resolver: resolver), year: original ?? edition, editionYear: original != nil && edition != nil && edition! > original! ? edition : nil, genre: common { $0.genre },
                                      trackIds: sorted.map(\.id), durationMs: sorted.reduce(0) { $0 + $1.durationMs },
                                      artworkTrackId: sorted.first { $0.hasArtwork }?.id, addedAt: sorted.map(\.addedAt).max() ?? first.addedAt,
                                      lastPlayedAt: sorted.compactMap(\.lastPlayedAt).max(), playCount: sorted.reduce(0) { $0 + $1.playCount },
                                      favoriteCount: sorted.filter(\.favorite).count, isUnknownAlbum: unknown)
            for t in sorted { albumOfTrack[t.id] = id }
        }
        var byArtist: [ArtistID: [Track]] = [:]
        for t in list { byArtist[LibraryIdentity.artistId(t, resolver: resolver), default: []].append(t) }
        var artists: [ArtistID: ArtistSummary] = [:], artistOfTrack: [UUID: ArtistID] = [:]
        for (id, ts) in byArtist {
            for t in ts { artistOfTrack[t.id] = id }
            var names: [String: Int] = [:]
            for t in ts { if let n = LibraryIdentity.primaryName(t, resolver), !n.isEmpty { names[n, default: 0] += 1 } }
            let name = id.raw == "unknown-artist" ? "Unknown Artist" : (names.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? "Unknown Artist")
            var albumIds: [AlbumID] = []
            for t in ts { let a = albumOfTrack[t.id]!; if !albumIds.contains(a) { albumIds.append(a) } }
            albumIds.sort { (albums[$0]?.year ?? 0, albums[$0]?.title ?? "") > (albums[$1]?.year ?? 0, albums[$1]?.title ?? "") }
            let ordered = ts.sorted { a, b in
                let x = albumIds.firstIndex(of: albumOfTrack[a.id]!)!, y = albumIds.firstIndex(of: albumOfTrack[b.id]!)!
                return x != y ? x < y : LibraryIdentity.albumOrder(a, b)
            }
            artists[id] = ArtistSummary(id: id, name: name, albumIds: albumIds, trackIds: ordered.map(\.id), playCount: ts.reduce(0) { $0 + $1.playCount },
                                        lastPlayedAt: ts.compactMap(\.lastPlayedAt).max(), favoriteCount: ts.filter(\.favorite).count,
                                        artworkTrackId: albumIds.lazy.compactMap { albums[$0]?.artworkTrackId }.first)
        }
        self.tracks = tracks; self.albums = albums; self.artists = artists; self.albumOfTrack = albumOfTrack; self.artistOfTrack = artistOfTrack
        songText = list.map { ($0.id, TextKey.fold("\($0.title) \($0.artist ?? "") \($0.album ?? "") \($0.albumArtist ?? "") \($0.composer ?? "") \($0.allGenres.joined(separator: " "))")) }
        var st: [UUID: String] = [:]
        for (id, text) in songText { st[id] = text }
        searchText = st
        albumText = albums.values.map { ($0.id, TextKey.fold("\($0.title) \($0.artist)")) }
        artistText = artists.values.map { ($0.id, TextKey.fold($0.name)) }
    }

    public func album(of trackId: UUID) -> AlbumSummary? { albumOfTrack[trackId].flatMap { albums[$0] } }
    /// The artist page a song belongs to; nil when its tags name no artist.
    public func artist(of trackId: UUID) -> ArtistSummary? {
        artistOfTrack[trackId].flatMap { $0.raw == "unknown-artist" ? nil : artists[$0] }
    }
    public func tracks(_ ids: [UUID]) -> [Track] { ids.compactMap { tracks[$0] } }

    /// `count` albums picked at random (with real artwork first when possible), for the Search landing page.
    public func randomAlbums(_ count: Int, seed: UInt64) -> [AlbumSummary] {
        var rng = SeededShuffleRandom(seed: seed)
        var all = albums.values.sorted { $0.id.raw < $1.id.raw }
        var i = all.count - 1
        while i > 0 { all.swapAt(i, rng.nextInt(i + 1)); i -= 1 }
        let withArt = all.filter { $0.artworkTrackId != nil }, without = all.filter { $0.artworkTrackId == nil }
        return Array((withArt + without).prefix(count))
    }

    // MARK: search

    public struct SearchResults: Equatable, Sendable {
        public var songs: [UUID] = [], albums: [AlbumID] = [], artists: [ArtistID] = []
        public var totalSongs = 0, totalAlbums = 0, totalArtists = 0
        public var isEmpty: Bool { songs.isEmpty && albums.isEmpty && artists.isEmpty }
        public init() {}
    }

    /// Accent- and case-insensitive; every word of the query must occur. Matches at the start of the
    /// text, then at the start of a word, then anywhere. At most `limit` per category.
    public func search(_ query: String, limit: Int = 50, isCancelled: () -> Bool = { false }) -> SearchResults {
        let words = TextKey.fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return SearchResults() }
        func rank(_ text: String) -> Int? {
            for w in words where !text.contains(w) { return nil }
            let w0 = words[0]
            if text.hasPrefix(w0) { return 0 }
            if text.contains(" " + w0) { return 1 }
            return 2
        }
        func run<K>(_ items: [(K, String)], _ order: (K, K) -> Bool) -> ([K], Int) {
            var hits: [(K, Int)] = []
            for (k, text) in items { if let r = rank(text) { hits.append((k, r)) } }
            hits.sort { $0.1 != $1.1 ? $0.1 < $1.1 : order($0.0, $1.0) }
            return (hits.prefix(limit).map(\.0), hits.count)
        }
        var r = SearchResults()
        if isCancelled() { return r }
        (r.artists, r.totalArtists) = run(artistText) { (artists[$0]?.name ?? "") < (artists[$1]?.name ?? "") }
        if isCancelled() { return r }
        (r.albums, r.totalAlbums) = run(albumText) { (albums[$0]?.title ?? "") < (albums[$1]?.title ?? "") }
        if isCancelled() { return r }
        (r.songs, r.totalSongs) = run(songText) { (tracks[$0]?.title ?? "") < (tracks[$1]?.title ?? "") }
        return r
    }
}

// MARK: - Sorting

public enum SortSection: String, CaseIterable, Codable, Sendable {
    case songs, albums, artists, playlists, savedLoops, favoriteSongs, favoriteAlbums
    public var options: [SortKey] {
        switch self {
        case .songs: return [.title, .artist, .album, .albumArtist, .genre, .year, .trackNumber, .discNumber, .duration, .dateAdded, .lastPlayed,
                             .playCount, .leastPlayed, .favorite, .dateFavorited, .fileSize, .bitrate, .sampleRate, .random]
        case .albums: return [.albumTitle, .albumArtist, .year, .dateAdded, .lastPlayed, .playCount, .leastPlayed, .trackCount, .duration, .favoriteTracks, .genre, .random]
        case .artists: return [.name, .albumCount, .trackCount, .playCount, .leastPlayed, .lastPlayed, .favoriteTracks, .random]
        case .playlists: return [.name, .dateCreated, .dateModified, .trackCount, .random]
        case .savedLoops: return [.title, .loopName, .loopDuration, .dateCreated, .lastUsed, .repetitions, .random]
        case .favoriteSongs: return [.dateFavorited, .title, .artist, .album, .year, .dateAdded, .lastPlayed, .playCount, .random]
        case .favoriteAlbums: return [.dateFavorited, .albumTitle, .albumArtist, .year, .dateAdded, .lastPlayed, .playCount, .random]
        }
    }
    public var defaultPreference: SortPreference {
        switch self {
        case .songs: return SortPreference(key: .title, ascending: true)
        case .albums: return SortPreference(key: .albumTitle, ascending: true)
        case .artists: return SortPreference(key: .name, ascending: true)
        case .playlists: return SortPreference(key: .dateModified, ascending: false)
        case .savedLoops: return SortPreference(key: .dateCreated, ascending: false)
        case .favoriteSongs, .favoriteAlbums: return SortPreference(key: .dateFavorited, ascending: false)
        }
    }
}

public enum SortKey: String, Codable, CaseIterable, Sendable {
    case title, artist, album, albumArtist, genre, year, trackNumber, discNumber, duration, dateAdded, lastPlayed, playCount, leastPlayed
    case favorite, dateFavorited, fileSize, bitrate, sampleRate, random
    case albumTitle, trackCount, favoriteTracks, name, albumCount, dateCreated, dateModified, loopName, loopDuration, lastUsed, repetitions

    public var label: String {
        switch self {
        case .title: return "Title"; case .artist: return "Artist"; case .album: return "Album"; case .albumArtist: return "Album Artist"
        case .genre: return "Genre"; case .year: return "Year"; case .trackNumber: return "Track Number"; case .discNumber: return "Disc Number"
        case .duration: return "Duration"; case .dateAdded: return "Date Added"; case .lastPlayed: return "Recently Played"
        case .playCount: return "Most Played"; case .leastPlayed: return "Least Played"; case .favorite: return "Favourites First"
        case .dateFavorited: return "Date Favourited"; case .fileSize: return "File Size"; case .bitrate: return "Bitrate"
        case .sampleRate: return "Sample Rate"; case .random: return "Random"; case .albumTitle: return "Title"; case .trackCount: return "Number of Songs"
        case .favoriteTracks: return "Favourite Songs"; case .name: return "Name"; case .albumCount: return "Number of Albums"
        case .dateCreated: return "Date Created"; case .dateModified: return "Date Modified"; case .loopName: return "Loop Name"
        case .loopDuration: return "Loop Length"; case .lastUsed: return "Recently Used"; case .repetitions: return "Repetitions"
        }
    }

    /// The direction that reads naturally first (A–Z, newest, most).
    public var naturalAscending: Bool {
        switch self {
        case .title, .artist, .album, .albumArtist, .genre, .trackNumber, .discNumber, .albumTitle, .name, .loopName, .random, .leastPlayed: return true
        default: return false
        }
    }
    public var ascendingLabel: String {
        switch self {
        case .title, .artist, .album, .albumArtist, .genre, .albumTitle, .name, .loopName: return "A to Z"
        case .year, .dateAdded, .lastPlayed, .dateFavorited, .dateCreated, .dateModified, .lastUsed: return "Oldest First"
        default: return "Lowest First"
        }
    }
    public var descendingLabel: String {
        switch self {
        case .title, .artist, .album, .albumArtist, .genre, .albumTitle, .name, .loopName: return "Z to A"
        case .year, .dateAdded, .lastPlayed, .dateFavorited, .dateCreated, .dateModified, .lastUsed: return "Newest First"
        default: return "Highest First"
        }
    }
}

public struct SortPreference: Codable, Equatable, Hashable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public init(key: SortKey, ascending: Bool) { self.key = key; self.ascending = ascending }
}

/// A value to sort by. Missing values always go last, whatever the direction.
public enum SortValue: Comparable, Sendable {
    case text(String), number(Double)
    public static func < (a: SortValue, b: SortValue) -> Bool {
        switch (a, b) {
        case (.text(let x), .text(let y)): return x.localizedStandardCompare(y) == .orderedAscending
        case (.number(let x), .number(let y)): return x < y
        case (.number, .text): return true
        case (.text, .number): return false
        }
    }
}

public enum LibrarySorter {
    /// Stable sort: equal values keep a fixed order (by `tieBreak`), so the list never jumps.
    public static func sort<T>(_ items: [T], _ p: SortPreference, value: (T) -> SortValue?, tieBreak: (T) -> String, seed: UInt64 = 0) -> [T] {
        if p.key == .random {
            return items.map { ($0, hash(tieBreak($0), seed)) }.sorted { $0.1 < $1.1 }.map(\.0)
        }
        let keyed = items.map { ($0, value($0), tieBreak($0)) }
        return keyed.sorted { a, b in
            switch (a.1, b.1) {
            case (nil, nil): return a.2 < b.2
            case (nil, _): return false
            case (_, nil): return true
            case (let x?, let y?):
                if x == y { return a.2 < b.2 }
                return p.ascending ? x < y : y < x
            }
        }.map(\.0)
    }

    static func hash(_ s: String, _ seed: UInt64) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ seed
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return h
    }

    static func t(_ s: String?) -> SortValue? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return .text(s)
    }
    static func n<N: BinaryInteger>(_ v: N?) -> SortValue? { v.map { .number(Double($0)) } }
    static func d(_ v: Date?) -> SortValue? { v.map { .number($0.timeIntervalSince1970) } }

    public static func songs(_ list: [Track], _ p: SortPreference, seed: UInt64 = 0) -> [Track] {
        sort(list, p, value: { t in
            switch p.key {
            case .title: return t_(t.title)
            case .artist: return t_(t.artist)
            case .album: return t_(t.album)
            case .albumArtist: return t_(t.albumArtist ?? t.artist)
            case .genre: return t_(t.genre)
            case .year: return n(t.year)
            case .trackNumber: return n(t.trackNumber)
            case .discNumber: return n(t.discNumber)
            case .duration: return n(t.durationMs)
            case .dateAdded: return d(t.addedAt)
            case .lastPlayed: return d(t.lastPlayedAt)
            case .playCount: return n(t.playCount)
            case .leastPlayed: return n(t.playCount)
            case .favorite: return .number(t.favorite ? 1 : 0)
            case .dateFavorited: return t.favorite ? (d(t.favoritedAt) ?? .number(0)) : nil
            case .fileSize: return n(t.fileSize)
            case .bitrate: return n(t.bitrate)
            case .sampleRate: return n(t.sampleRate)
            default: return t_(t.title)
            }
        }, tieBreak: { TextKey.fold($0.title) + "\u{1}" + $0.id.uuidString }, seed: seed)
    }

    public static func albums(_ list: [AlbumSummary], _ p: SortPreference, seed: UInt64 = 0, favorited: [String: Date] = [:]) -> [AlbumSummary] {
        sort(list, p, value: { a in
            switch p.key {
            case .albumTitle, .album, .title: return a.isUnknownAlbum ? nil : t_(a.title)
            case .albumArtist, .artist: return t_(a.artist)
            case .year: return n(a.year)
            case .dateAdded: return d(a.addedAt)
            case .lastPlayed: return d(a.lastPlayedAt)
            case .playCount, .leastPlayed: return n(a.playCount)
            case .trackCount: return n(a.trackCount)
            case .duration: return n(a.durationMs)
            case .dateFavorited: return d(favorited[a.id.raw])
            case .favoriteTracks: return n(a.favoriteCount)
            case .genre: return t_(a.genre)
            default: return t_(a.title)
            }
        }, tieBreak: { TextKey.fold($0.title) + "\u{1}" + $0.id.raw }, seed: seed)
    }

    public static func artists(_ list: [ArtistSummary], _ p: SortPreference, seed: UInt64 = 0) -> [ArtistSummary] {
        sort(list, p, value: { a in
            switch p.key {
            case .name, .artist: return a.id.raw == "unknown-artist" ? nil : t_(a.name)
            case .albumCount: return n(a.albumIds.count)
            case .trackCount: return n(a.trackIds.count)
            case .playCount, .leastPlayed: return n(a.playCount)
            case .lastPlayed: return d(a.lastPlayedAt)
            case .favoriteTracks: return n(a.favoriteCount)
            default: return t_(a.name)
            }
        }, tieBreak: { TextKey.fold($0.name) + "\u{1}" + $0.id.raw }, seed: seed)
    }

    public static func playlists(_ list: [Playlist], _ p: SortPreference, seed: UInt64 = 0) -> [Playlist] {
        sort(list, p, value: { pl in
            switch p.key {
            case .name: return t_(pl.name)
            case .dateCreated: return d(pl.createdAt)
            case .dateModified: return d(pl.updatedAt)
            case .trackCount: return n(pl.trackIds.count)
            default: return t_(pl.name)
            }
        }, tieBreak: { $0.id.uuidString }, seed: seed)
    }

    public static func loops(_ list: [SavedLoop], _ p: SortPreference, seed: UInt64 = 0) -> [SavedLoop] {
        sort(list, p, value: { l in
            switch p.key {
            case .title: return t_(l.trackTitle)
            case .loopName: return t_(l.name)
            case .loopDuration: return n(l.endMs - l.startMs)
            case .dateCreated: return d(l.createdAt)
            case .lastUsed: return d(l.lastUsedAt)
            case .repetitions: return n(l.passCount)
            default: return d(l.createdAt)
            }
        }, tieBreak: { $0.id.uuidString }, seed: seed)
    }

    private static func t_(_ s: String?) -> SortValue? { t(s) }

    /// Sort keys worth offering for these songs (an option whose data no song has is hidden).
    public static func availableSongKeys(_ list: [Track]) -> [SortKey] {
        SortSection.songs.options.filter { k in
            switch k {
            case .albumArtist: return list.contains { $0.albumArtist != nil }
            case .genre: return list.contains { $0.genre != nil }
            case .year: return list.contains { $0.year != nil }
            case .trackNumber: return list.contains { $0.trackNumber != nil }
            case .discNumber: return list.contains { $0.discNumber != nil }
            case .lastPlayed: return list.contains { $0.lastPlayedAt != nil }
            case .playCount, .leastPlayed: return list.contains { $0.playCount > 0 }
            case .favorite: return list.contains { $0.favorite }
            case .dateFavorited: return list.contains { $0.favoritedAt != nil }
            default: return true
            }
        }
    }
}
