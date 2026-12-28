import Foundation

// Deciding whether a file offered by a download source is the recording the catalogue describes.
// Rules are documented in ios/DOWNLOADS.md. When in doubt the answer is no: a song that cannot be
// confirmed is reported as unavailable instead of being replaced by something similar.

/// One full-length file that a source offers for download with the rights holder's permission.
public struct SourceCandidate: Codable, Equatable, Sendable, Identifiable {
    /// Identifier of the `DownloadSource` ("audius", "internet-archive").
    public var source: String
    public var sourceName: String
    /// The file's identifier at the source.
    public var itemId: String
    public var title: String
    public var artist: String
    public var album: String?
    public var durationMs: Int64?
    public var isrc: String?
    /// What the source says the file is; the file itself is examined after the download.
    public var kind: AudioKind?
    /// A lasting address (it may redirect to a short-lived one, which is never stored).
    public var url: String
    public var fileSize: Int64?
    public var crc32: UInt32?
    public var license: String?
    public var licenseURL: String?
    public var pageURL: String?
    public var artworkURL: String?
    /// Made by the source from the file the artist provided (a lossy copy of a lossy file sounds worse).
    public var converted: Bool?
    /// Nil: the source does not say.
    public var explicit: Bool?
    public var id: String { source + ":" + itemId }

    public init(source: String, sourceName: String, itemId: String, title: String, artist: String, album: String? = nil, durationMs: Int64? = nil,
                isrc: String? = nil, kind: AudioKind? = nil, url: String, fileSize: Int64? = nil, crc32: UInt32? = nil, license: String? = nil,
                licenseURL: String? = nil, pageURL: String? = nil, artworkURL: String? = nil) {
        self.source = source; self.sourceName = sourceName; self.itemId = itemId; self.title = title; self.artist = artist; self.album = album
        self.durationMs = durationMs; self.isrc = isrc; self.kind = kind; self.url = url; self.fileSize = fileSize; self.crc32 = crc32
        self.license = license; self.licenseURL = licenseURL; self.pageURL = pageURL; self.artworkURL = artworkURL
    }
}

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

/// Confirms that a file is the recording a catalogue entry describes, and chooses the best one that is.
public enum TrackMatchingService {
    /// How far lengths of the same recording may differ (encoder padding; sources that round to seconds).
    public static let toleranceMs: Int64 = 3_000
    /// The limit when the file comes from another album than the catalogue names.
    public static let otherAlbumToleranceMs: Int64 = 1_500

    public enum Rejection: Equatable, Sendable { case title, version, artist, isrc, explicit, duration, unknownDuration }
    public struct Evidence: Equatable, Sendable {
        public let isrc: Bool
        /// Nil: one side does not name an album.
        public let album: Bool?
        /// Nil: the source does not say; the file's own length decides after the download.
        public let durationDifferenceMs: Int64?
    }
    public enum Verdict: Equatable, Sendable { case match(Evidence), rejected(Rejection) }

    public static func compare(_ wanted: CatalogueItem, isrcs: [String] = [], with c: SourceCandidate) -> Verdict {
        let artist = wanted.artist ?? wanted.albumArtist ?? ""
        let a = SongTitle(wanted.name, artist: artist), b = SongTitle(c.title, artist: c.artist)
        guard !a.base.isEmpty, a.base == b.base else { return .rejected(.title) }
        guard a.versions == b.versions else { return .rejected(.version) }
        guard !artist.isEmpty, !c.artist.isEmpty, PrimaryArtist.sameLead(artist, c.artist) else { return .rejected(.artist) }
        // a recording can have several ISRCs (one for each time it was registered)
        let known = Set(isrcs.compactMap(code)), own = code(c.isrc), sameCode = own.map(known.contains) ?? false
        if own != nil, !known.isEmpty, !sameCode { return .rejected(.isrc) }
        if !sameCode, !RemasterMark.same(RemasterMark(title: wanted.name, album: wanted.album), RemasterMark(title: c.title, album: c.album)) { return .rejected(.version) }
        let explicit = c.explicit ?? (SongTitle.saysExplicit(c.title) ? true : nil)
        if let e = wanted.explicit, let explicit, e != explicit { return .rejected(.explicit) }
        // without the catalogue's length nothing could tell a full song from an excerpt
        guard let want = wanted.durationMs, want > 0 else { return .rejected(.unknownDuration) }
        let album: Bool?
        if let p = wanted.album, let q = c.album, !p.isEmpty, !q.isEmpty { album = albumKey(p) == albumKey(q) } else { album = nil }
        var difference: Int64?
        if let got = c.durationMs {
            let d = abs(got - want)
            guard d <= (album == false ? otherAlbumToleranceMs : toleranceMs) else { return .rejected(.duration) }
            difference = d
        } else if album == false { return .rejected(.unknownDuration) }
        return .match(Evidence(isrc: sameCode, album: album, durationDifferenceMs: difference))
    }

    /// The best confirmed file: ISRC first, then the right album, then the artist's own file before a converted
    /// one, then what makes the best AAC file (see `preference`), then the closest length.
    public static func best(_ wanted: CatalogueItem, isrcs: [String] = [], among list: [SourceCandidate]) -> SourceCandidate? {
        var found: [(SourceCandidate, [Int64])] = []
        for c in list {
            guard case .match(let e) = compare(wanted, isrcs: isrcs, with: c) else { continue }
            let copy: Int64 = c.converted == true && c.kind?.lossless != true ? 1 : 0
            let rank: [Int64] = [e.isrc ? 0 : 1, e.album == true ? 0 : (e.album == nil ? 1 : 2), copy, Int64(preference(c, wanted)),
                                 -(c.kind?.lossless == false ? c.fileSize ?? 0 : 0), e.durationDifferenceMs ?? toleranceMs]
            found.append((c, rank))
        }
        found.sort { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1.lexicographicallyPrecedes($1.1) }
        return found.first?.0
    }

    /// 0 is best. Good AAC needs no conversion at all; after it come lossless files, then other lossy ones.
    static func preference(_ c: SourceCandidate, _ wanted: CatalogueItem) -> Int {
        let ms = c.durationMs ?? wanted.durationMs ?? 0
        let rate = c.fileSize.flatMap { ms > 0 ? $0 * 8 / ms : nil }   // kbit/s
        switch c.kind {
        case .some(.m4a), .some(.aac):
            guard let rate else { return 1 }
            // an M4A file of a higher rate holds Apple Lossless
            return rate >= 180 ? 0 : 20
        case .some(let k) where k.lossless != false: return 10 - k.quality
        case .some(.ogg): return 21
        case .some(.mp3): return 22
        default: return 30
        }
    }

    /// A song of the library with one of these ISRCs and the same length.
    public static func sameRecording(_ isrcs: [String], length ms: Int64, in library: [Track]) -> UUID? {
        let k = Set(isrcs.compactMap(code))
        guard !k.isEmpty else { return nil }
        return library.first { t in
            abs(t.durationMs - ms) <= toleranceMs && ((t.catalogue?.credits?.isrcs ?? []) + [t.download?.isrc].compactMap { $0 }).contains { code($0).map(k.contains) == true }
        }?.id
    }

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
