import Foundation

/// Which moving covers and artist pictures are saved, what was asked for and when, and which catalogue number belongs to
/// which album or artist of the library, so that everything shows without a connection.
public struct MotionIndex: Codable, Equatable, Sendable {
    public struct Answer: Codable, Equatable, Sendable {
        public var at: Date
        /// The size of the saved clip; nil when there is none.
        public var bytes: Int?
        public init(at: Date, bytes: Int?) { self.at = at; self.bytes = bytes }
    }
    /// What to look for: an album or artist of the library, with its catalogue number where the songs know it.
    public struct Wish: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case album(title: String, artist: String), artist(String) }
        public let key: String, kind: Kind
        public let number: Int?
    }
    public var answers: [String: Answer] = [:]
    public private(set) var albums: [String: Int] = [:]
    public private(set) var artists: [String: Int] = [:]
    /// Not found in the catalogue at all, and when.
    public private(set) var strangers: [String: Date] = [:]
    public init() {}

    public var bytes: Int { answers.values.reduce(0) { $0 + ($1.bytes ?? 0) } }
    public var clips: Int { answers.values.reduce(0) { $0 + ($1.bytes == nil ? 0 : 1) } }

    public func subject(_ w: Wish) -> MotionArtwork.Subject? {
        switch w.kind {
        case .album: return (w.number ?? albums[w.key]).map { .album($0) }
        case .artist: return (w.number ?? artists[w.key]).map { .artist($0) }
        }
    }
    /// The saved clip of an album or artist, by the library's own key.
    public func clip(album key: String) -> String? { albums[key].flatMap { saved(.album($0)) } }
    public func clip(artist key: String, number: Int? = nil) -> String? { (number.flatMap { saved(.artist($0)) }) ?? artists[key].flatMap { saved(.artist($0)) } }
    private func saved(_ s: MotionArtwork.Subject) -> String? { answers[s.name]?.bytes != nil ? s.name : nil }

    /// The songs' own numbers win over what was looked up earlier.
    public mutating func learn(_ w: Wish, number: Int?, now: Date = Date()) {
        guard let number else { strangers[w.key] = now; return }
        strangers[w.key] = nil
        if case .album = w.kind { albums[w.key] = number } else { artists[w.key] = number }
    }

    /// Every album and artist is searched once, whether something was found or not, also when its songs carry another number later.
    public func isDue(_ w: Wish) -> Bool {
        if strangers[w.key] != nil { return false }
        let earlier: MotionArtwork.Subject?
        if case .album = w.kind { earlier = albums[w.key].map { .album($0) } } else { earlier = artists[w.key].map { .artist($0) } }
        return ![subject(w), earlier].compactMap({ $0 }).contains { answers[$0.name] != nil }
    }

    /// The saved clips can be downloaded again; what has none stays known.
    public mutating func forgetClips() { answers = answers.filter { $0.value.bytes == nil } }

    /// Whether a failure says something about this album or artist (then it counts as searched), not about the connection or Apple's service.
    public static func isFinal(_ e: Error) -> Bool {
        switch e as? OnlineError {
        case .notFound, .badResponse: return true
        case .unavailable(_, let code): return code < 500 && ![401, 403, 408, 425, 429].contains(code)
        default: return false
        }
    }

    /// Albums the user plays most first, then artists; compilations have no artist.
    public static func wishes(_ index: LibraryIndex, followed: [FollowedArtist]) -> [Wish] {
        func most(_ l: [Int]) -> Int? {
            Dictionary(grouping: l, by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
        }
        var out: [(Int, Wish)] = []
        for a in index.albums.values where !a.id.raw.hasPrefix("unknown-album") {
            out.append((a.playCount, Wish(key: a.id.raw, kind: .album(title: a.title, artist: a.artist), number: most(index.tracks(a.trackIds).compactMap { $0.catalogue?.albumId }))))
        }
        let numbers = Dictionary(followed.compactMap { f in f.catalogueId.map { (PrimaryArtist.key(f.name), $0) } }, uniquingKeysWith: { a, _ in a })
        for a in index.artists.values where a.id.raw != "unknown-artist" && !PrimaryArtist.isCompilation(a.name) {
            // a song with several artists carries the number of its first one
            let own = index.tracks(a.trackIds).filter { ($0.artist.map(PrimaryArtist.key) ?? "") == a.id.raw }
            out.append((a.playCount, Wish(key: a.id.raw, kind: .artist(a.name), number: numbers[a.id.raw] ?? most(own.compactMap { $0.catalogue?.artistId }))))
        }
        for f in followed where index.artists[ArtistID(PrimaryArtist.key(f.name))] == nil {
            out.append((0, Wish(key: PrimaryArtist.key(f.name), kind: .artist(f.name), number: f.catalogueId)))
        }
        return out.sorted { ($0.0, $1.1.key) > ($1.0, $0.1.key) }.map(\.1)
    }
}
