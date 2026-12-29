import Foundation

/// Auto Fix Tags: every decision about it. Asking the catalogue and writing files is the app's part.
///
/// - A song is only changed when the catalogue has clearly the same recording: the same title (without file-name
///   clutter), the same version, the same lead artist and the same length. Otherwise it is left as it is and listed.
/// - What the user typed stays. An existing genre, year, album or number stays too: only what is missing is added,
///   and the spelling of names is corrected.
/// - A song that was fixed is marked (`Track.tagsFixedAt`) and never asked for again.
public enum TagRepair {
    /// Longer apart than this: another recording.
    static let tolerance: Int64 = 4_000

    private static let clutter = try! NSRegularExpression(pattern: #"\s*[\(\[\{][^\)\]\}]*\b(official|lyrics?|visuali[sz]er|audio|video|hd|hq|4k|320 ?kbps|mp3|m/?v|download|free dl)\b[^\)\]\}]*[\)\]\}]"#, options: [.caseInsensitive])
    private static let number = try! NSRegularExpression(pattern: #"^\s*(\d{1,2}[-.])?\d{1,3}\s*[-._)]\s+"#)
    private static let ending = try! NSRegularExpression(pattern: #"\.(mp3|m4a|flac|wav|aac|ogg|opus|aiff?)$"#, options: [.caseInsensitive])
    private static let site = try! NSRegularExpression(pattern: #"^(www\.)?[a-z0-9-]+\.(com|net|org|ru|info|cc|me|to)$"#, options: [.caseInsensitive])

    private static func without(_ re: NSRegularExpression, _ s: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "").trimmingCharacters(in: .whitespaces)
    }

    /// Says nothing: missing, "Unknown Artist", "Track", a web address.
    static func isEmpty(_ s: String?) -> Bool {
        guard let s else { return true }
        return TextKey.artist(s) == nil || site.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    public struct Question: Equatable, Sendable {
        public var title: String
        public var artist: String?
    }

    /// Title and artist to look for, without what file names and video sites add. A title such as "Artist - Song"
    /// names the artist when the tag does not.
    public static func question(_ t: Track) -> Question {
        var title = t.title
        if !title.contains(" ") { title = title.replacingOccurrences(of: "_", with: " ") }
        title = without(clutter, without(ending, title))
        var artist = isEmpty(t.artist) ? (isEmpty(t.albumArtist) ? nil : t.albumArtist) : t.artist
        let unnumbered = without(number, title)
        // "7 Years" and "99 Problems" keep their number, "07 - Years" does not
        if !unnumbered.isEmpty { title = unnumbered }
        let parts = title.replacingOccurrences(of: " – ", with: " - ").components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty {
            if let a = artist { if PrimaryArtist.sameLead(parts[0], a) { title = parts.dropFirst().joined(separator: " - ") } }
            else { artist = parts[0]; title = parts.dropFirst().joined(separator: " - ") }
        }
        return Question(title: title.isEmpty ? t.title : title, artist: artist)
    }

    /// The entry that is this very recording, or nil when that is not certain. One on the song's own album comes first,
    /// then an album or single of the artist, and a compilation last.
    public static func match(_ t: Track, among items: [CatalogueItem]) -> CatalogueItem? {
        let q = question(t)
        guard let artist = q.artist else { return nil }
        let want = SongTitle(q.title, artist: artist), album = isEmpty(t.album) ? nil : t.album.map(NewMusic.base)
        func rank(_ i: CatalogueItem) -> Int {
            if let album, let a = i.album, NewMusic.base(a) == album { return TextKey.fold(a) == TextKey.fold(t.album ?? "") ? 0 : 1 }
            let own = i.albumArtist.map { PrimaryArtist.sameLead($0, artist) } ?? true
            return own && i.collectionType?.lowercased() != "compilation" ? 2 : 3
        }
        return items.enumerated().filter { _, i in
            guard i.kind == .track, let a = i.artist, PrimaryArtist.sameLead(a, artist), let d = i.durationMs, t.durationMs > 0 else { return false }
            return abs(d - t.durationMs) <= tolerance && SongTitle(i.name, artist: a) == want
        }.min { rank($0.element) != rank($1.element) ? rank($0.element) < rank($1.element) : $0.offset < $1.offset }?.element
    }

    /// The song as it should be.
    public static func fixed(_ t: Track, with i: CatalogueItem) -> Track {
        var x = t
        let source = Track.catalogueName
        func set<T: Equatable>(_ f: TagField, _ p: WritableKeyPath<Track, T>, _ v: T) {
            guard !t.editedByUser(f), x[keyPath: p] != v else { return }
            x[keyPath: p] = v; x.provenance[f.rawValue] = source
        }
        // the same words written differently: the catalogue knows how
        func spelled(_ old: String?, _ new: String?) -> String? {
            guard let new, !new.isEmpty else { return old }
            guard let old, !isEmpty(old) else { return new }
            return TextKey.fold(old) == TextKey.fold(new) ? new : old
        }
        set(.title, \.title, i.name)
        set(.artist, \.artist, spelled(t.artist, i.artist))
        let sameAlbum = isEmpty(t.album) || NewMusic.base(t.album ?? "") == NewMusic.base(i.album ?? "")
        if sameAlbum {
            set(.album, \.album, spelled(t.album, i.album))
            if isEmpty(t.albumArtist) { set(.albumArtist, \.albumArtist, i.albumArtist ?? i.artist) } else { set(.albumArtist, \.albumArtist, spelled(t.albumArtist, i.albumArtist)) }
            // the numbers of another edition would be wrong
            if isEmpty(t.album) || TextKey.fold(t.album ?? "") == TextKey.fold(i.album ?? "") {
                x.trackTotal = x.trackTotal ?? i.trackCount; x.discTotal = x.discTotal ?? i.discCount
            }
        }
        x.fill(from: i)
        // another album of the same recording still tells the year when there is none
        x.catalogue = CatalogueInfo(i)
        if let c = t.catalogue { x.catalogue?.credits = c.credits }
        return x
    }

    // MARK: which songs

    /// Songs to look at. `again`: also those the catalogue did not know when they were last asked for.
    public static func open(_ tracks: [Track], again: Bool = false) -> [Track] {
        tracks.filter { $0.tagsFixedAt == nil && !$0.broken && (again || $0.tagsUnknownAt == nil) }
    }

    /// Songs that can be asked for together: those with a known number, then album by album, then the rest one by one.
    public struct Plan: Equatable, Sendable {
        public struct Album: Equatable, Sendable { public let title: String, artist: String, trackIds: [UUID] }
        public var known: [(track: UUID, catalogue: Int)] = []
        public var albums: [Album] = []
        public var single: [UUID] = []
        public var count: Int { known.count + albums.reduce(0) { $0 + $1.trackIds.count } + single.count }
        public static func == (a: Plan, b: Plan) -> Bool {
            a.known.map(\.track) == b.known.map(\.track) && a.known.map(\.catalogue) == b.known.map(\.catalogue) && a.albums == b.albums && a.single == b.single
        }
    }

    public static func plan(_ tracks: [Track]) -> Plan {
        var p = Plan(), order: [String] = [], by: [String: [Track]] = [:]
        for t in tracks {
            if let n = t.catalogue?.trackId { p.known.append((t.id, n)); continue }
            let q = question(t), lead = isEmpty(t.albumArtist) ? q.artist : t.albumArtist
            guard let album = t.album, !isEmpty(album), let lead, !PrimaryArtist.isCompilation(lead) else { p.single.append(t.id); continue }
            let k = PrimaryArtist.key(PrimaryArtist.withoutFeaturing(lead)) + "|" + TextKey.fold(album)
            if by[k] == nil { order.append(k) }
            by[k, default: []].append(t)
        }
        for k in order {
            let l = by[k]!
            // one question for a song is less than two for its album
            if l.count == 1 { p.single.append(l[0].id); continue }
            p.albums.append(.init(title: l[0].album!, artist: isEmpty(l[0].albumArtist) ? question(l[0]).artist! : l[0].albumArtist!, trackIds: l.map(\.id)))
        }
        return p
    }
}

extension ITunesDiscoveryClient {
    /// What the catalogue finds for a title and an artist, in its own order.
    public func songs(titled title: String, by artist: String) async throws -> [CatalogueItem] {
        try await answer("search?media=music&entity=song&limit=25&term=" + enc(title + " " + artist), .track, maxAge: 30 * 86_400).items
    }
}
extension AppleMusicTrackService {
    public func search(title: String, artist: String) async throws -> [CatalogueItem] { try await client.songs(titled: title, by: artist) }
}
