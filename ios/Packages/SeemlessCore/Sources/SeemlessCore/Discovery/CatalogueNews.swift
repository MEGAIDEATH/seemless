import Foundation

/// Every release and song that New, Following and release monitoring have come across, so that the Artists
/// Profile shows them too. The profile asks the catalogue on its own and at another time: without this, a song
/// seen in New could be missing there.
public struct CatalogueNews: Equatable, Sendable {
    private var releases: [CatalogueItem] = [], songs: [CatalogueItem] = []
    private var releasesOf: [String: [Int]] = [:], songsOf: [String: [Int]] = [:]
    public init() {}

    /// What was found first stays first; each entry of the catalogue counts once.
    public init(releases r: [CatalogueItem], songs s: [CatalogueItem]) {
        var names: [String: [String]] = [:]
        func index(_ items: [CatalogueItem], _ kind: CatalogueItem.Kind) -> ([CatalogueItem], [String: [Int]]) {
            var seen = Set<String>(), out: [CatalogueItem] = [], of: [String: [Int]] = [:]
            for i in items where i.kind == kind && seen.insert(i.id).inserted {
                var keys = Set<String>()
                if let id = i.artistId { keys.insert("#\(id)") }
                if let a = i.artist {
                    if names[a] == nil { names[a] = Array(PrimaryArtist.leadKeys(a)) }
                    keys.formUnion(names[a]!)
                }
                for k in keys { of[k, default: []].append(out.count) }
                out.append(i)
            }
            return (out, of)
        }
        (releases, releasesOf) = index(r, .album); (songs, songsOf) = index(s, .track)
    }

    public var isEmpty: Bool { releases.isEmpty && songs.isEmpty }

    /// The artist's own entries: by their identifier in the catalogue, or as the lead artist by name, which is how
    /// New matches them.
    public func releases(by name: String, id: Int?) -> [CatalogueItem] { pick(releasesOf, name, id).map { releases[$0] } }
    public func songs(by name: String, id: Int?) -> [CatalogueItem] { pick(songsOf, name, id).map { songs[$0] } }

    private func pick(_ of: [String: [Int]], _ name: String, _ id: Int?) -> [Int] {
        Set((of[PrimaryArtist.key(PrimaryArtist.withoutFeaturing(name))] ?? []) + (id.flatMap { of["#\($0)"] } ?? [])).sorted()
    }

    /// Both lists, each entry once; the first list's order comes first.
    public static func merge(_ a: [CatalogueItem], _ b: [CatalogueItem]) -> [CatalogueItem] {
        guard !b.isEmpty else { return a }
        var seen = Set(a.map(\.id))
        return a + b.filter { seen.insert($0.id).inserted }
    }
}

extension ArtistCatalogue {
    /// Out within the last year.
    public static func isLatest(_ i: CatalogueItem, now: Date = Date()) -> Bool {
        guard let d = NewMusic.date(i.releaseDate) else { return false }
        return d <= now && now.timeIntervalSince(d) <= 365 * NewMusic.day
    }

    /// Songs of the last year, newest first, each title once.
    static func latest(_ songs: [CatalogueItem], tracks: [Track], now: Date, limit: Int) -> [Song] {
        let owned = OwnedSongs(tracks)
        let dated = songs.enumerated().compactMap { n, s -> (Int, CatalogueItem, Date)? in
            guard s.kind == .track, isLatest(s, now: now), let d = NewMusic.date(s.releaseDate) else { return nil }
            return (n, s, d)
        }.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }
        var titles = Set<String>()
        return dated.filter { titles.insert(TextKey.fold($0.1.name)).inserted }.prefix(limit).map { _, s, _ in
            Song(title: s.name, album: s.album, durationMs: s.durationMs, local: owned.find(s), item: s)
        }
    }
}
