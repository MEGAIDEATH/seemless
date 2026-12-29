import Foundation

// Deciding whether a song of the library is the one a catalogue entry or a playlist file names.

/// A song title taken apart: the name itself and what tells versions of it apart.
public struct SongTitle: Hashable, Sendable {
    /// "Song" of "Song (feat. Guest) [Live] - 2011 Remaster", folded for comparing.
    public let base: String
    /// "live" in the example: every addition that can mean another recording.
    public let versions: Set<String>

    private static let brackets = try! NSRegularExpression(pattern: #"\(([^()]*)\)|\[([^\[\]]*)\]"#)
    private static let featuring = try! NSRegularExpression(pattern: #"\s(feat\.?|ft\.?|featuring)\s.*$"#, options: [.caseInsensitive])
    private static let guest = try! NSRegularExpression(pattern: #"^\s*(feat\.?|ft\.?|featuring|with)\s"#, options: [.caseInsensitive])
    /// Additions that do not name another recording.
    private static let neutral = try! NSRegularExpression(pattern: #"^((\d{4} )?(digital )?remaster(ed)?( \d{4})?( version)?|original mix|album version|explicit|bonus track|official audio)$"#)

    private static let explicitMark = try! NSRegularExpression(pattern: #"[(\[]\s*explicit\b"#, options: [.caseInsensitive])
    static func saysExplicit(_ title: String) -> Bool { explicitMark.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil }

    /// `artist`: removed from the front of titles written "Artist - Song".
    public init(_ title: String, artist: String? = nil) {
        func matches(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        var additions: [String] = []
        let whole = NSRange(title.startIndex..., in: title)
        for m in Self.brackets.matches(in: title, range: whole) {
            for g in 1...2 { if let r = Range(m.range(at: g), in: title) { additions.append(String(title[r])) } }
        }
        let bare = Self.brackets.stringByReplacingMatches(in: title, range: whole, withTemplate: " ")
        var parts = bare.replacingOccurrences(of: " – ", with: " - ").replacingOccurrences(of: " — ", with: " - ").components(separatedBy: " - ").map {
            Self.featuring.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: "").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        if parts.count > 1, let artist, PrimaryArtist.key(parts[0]) == PrimaryArtist.key(artist) { parts.removeFirst() }
        additions += parts.dropFirst()
        var v = Set<String>()
        for a in additions where !matches(Self.guest, a) {
            let k = TextKey.fold(a)
            if !k.isEmpty && !matches(Self.neutral, k) { v.insert(k) }
        }
        // a title that is all brackets keeps them as its name
        let name = TextKey.fold(parts.first ?? "")
        base = name.isEmpty ? TextKey.fold(title) : name
        versions = name.isEmpty ? [] : v
    }
}

/// A remaster is another edition of a recording: neither may stand in for the other.
public struct RemasterMark: Equatable, Sendable {
    public let year: Int?
    private static let mark = try! NSRegularExpression(pattern: #"(?:[(\[]|\s[-–—]\s)([^()\[\]]*\bremaster(?:ed|s)?\b[^()\[\]]*)"#, options: [.caseInsensitive])

    /// From "Song (2011 Remaster)", "Song - Remastered" or, when the title says nothing, "Album [Remastered 2011]".
    public init?(title: String, album: String?) {
        for s in [title, album ?? ""] {
            guard let m = Self.mark.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { continue }
            year = s[r].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first { (1900...2100).contains($0) }
            return
        }
        return nil
    }
    /// Both are the original, or both the same remaster (one of them may leave out the year).
    public static func same(_ a: RemasterMark?, _ b: RemasterMark?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.year == nil || b.year == nil || a.year == b.year
    }
}

/// What tells whether two entries are the same recording.
enum TrackMatchingService {
    /// How far lengths of the same recording may differ (encoder padding; sources that round to seconds).
    static let toleranceMs: Int64 = 3_000

    static func albumKey(_ s: String) -> String { NewMusic.base(s) }
    static func code(_ s: String?) -> String? {
        guard let s else { return nil }
        let k = s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return k.count == 12 ? k : nil
    }
}

/// Finds songs that are already there, in a library of any size.
public struct OwnedSongs: Sendable {
    private struct Entry: Sendable { let id: UUID; let artist: String; let durationMs: Int64; let remaster: RemasterMark? }
    private var byTitle: [SongTitle: [Entry]] = [:]
    private var byCatalogueId: [Int: UUID] = [:]
    private var byISRC: [String: UUID] = [:]
    /// Whether a remaster counts as another song. Files of a library often do not say that they are one, so there it does not.
    private let editions: Bool

    public init(_ tracks: [Track] = [], editions: Bool = false) {
        self.editions = editions
        for t in tracks {
            insert(id: t.id, title: t.title, artist: t.artist ?? t.albumArtist ?? "", album: t.album, durationMs: t.durationMs)
            for c in (t.catalogue?.credits?.isrcs ?? []) + [t.download?.isrc].compactMap({ $0 }) { if let k = TrackMatchingService.code(c) { byISRC[k] = t.id } }
            if let c = t.catalogue?.trackId { byCatalogueId[c] = t.id }
        }
    }
    public mutating func insert(id: UUID, title: String, artist: String, album: String? = nil, durationMs: Int64) {
        byTitle[SongTitle(title, artist: artist), default: []].append(Entry(id: id, artist: artist, durationMs: durationMs, remaster: RemasterMark(title: title, album: album)))
    }
    public mutating func insert(id: UUID, _ i: CatalogueItem) {
        insert(id: id, title: i.name, artist: i.artist ?? "", album: i.album, durationMs: i.durationMs ?? 0)
        if let c = i.trackId { byCatalogueId[c] = id }
    }
    /// The song with one of these ISRCs.
    public func find(isrcs: [String]) -> UUID? { isrcs.lazy.compactMap(TrackMatchingService.code).compactMap { byISRC[$0] }.first }
    /// The same recording: the same catalogue entry, or title, version, lead artist and length agree.
    public func find(_ i: CatalogueItem) -> UUID? {
        if let c = i.trackId, let id = byCatalogueId[c] { return id }
        let artist = i.artist ?? "", mark = RemasterMark(title: i.name, album: i.album)
        return byTitle[SongTitle(i.name, artist: artist)]?.first { e in
            PrimaryArtist.sameLead(e.artist, artist) && (i.durationMs == nil || abs(e.durationMs - i.durationMs!) <= TrackMatchingService.toleranceMs)
                && (RemasterMark.same(e.remaster, mark) || (!editions && (e.remaster == nil || mark == nil)))
        }?.id
    }
}
