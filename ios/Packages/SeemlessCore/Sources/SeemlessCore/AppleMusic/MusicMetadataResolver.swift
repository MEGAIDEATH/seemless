import Foundation

/// What Apple's public catalogue does not say about a recording. Every field stays empty unless a source names it.
public struct SongCredits: Codable, Hashable, Sendable {
    public struct Credit: Codable, Hashable, Sendable {
        public var role: String
        public var name: String
        public init(role: String, name: String) { self.role = role; self.name = name }
    }
    /// A recording can have been registered more than once.
    public var isrcs: [String] = []
    /// The barcode of this edition.
    public var upc: String?
    public var label: String?
    public var catalogNumber: String?
    /// When the recording first came out, on any edition.
    public var originalDate: String?
    /// "Album", "EP", "Single", "Compilation", "Live"…
    public var albumType: String?
    /// Everyone credited as artist, one by one.
    public var artists: [String] = []
    public var composers: [String] = []
    public var songwriters: [String] = []
    public var producers: [String] = []
    /// Mixing, mastering, engineering and so on.
    public var others: [Credit] = []
    public var genres: [String] = []
    public var recordingId: String?
    public var releaseId: String?
    public var artistIds: [String] = []
    public var source: String

    public init(source: String) { self.source = source }
    /// The ISRC, when there is no doubt which one.
    public var isrc: String? { isrcs.count == 1 ? isrcs[0] : nil }
}

/// Adds to the catalogue's entries what MusicBrainz knows about the same recordings: ISRC, original
/// release, label, barcode, writers, producers. Titles, artists and lengths have to agree, and facts
/// about an edition (label, barcode) are taken only from the same edition.
public struct MusicMetadataResolver: Sendable {
    public static let sourceName = "MusicBrainz"
    let client: MusicBrainzClient
    public init(client: MusicBrainzClient) { self.client = client }

    /// By the songs' identifiers. Songs without a certain match are missing. Two requests for an album, whatever its size.
    public func credits(for songs: [CatalogueItem]) async throws -> [String: SongCredits] {
        var out: [String: SongCredits] = [:]
        for (_, l) in Dictionary(grouping: songs, by: { $0.albumId.map(String.init) ?? TextKey.fold(($0.album ?? "") + "\u{1}" + ($0.artist ?? "")) }) {
            try Task.checkCancellation()
            guard let first = l.first, let r = try await release(for: first) else { continue }
            for s in l { out[s.id] = Self.credits(s, in: r.release, sameEdition: r.sameEdition) }
        }
        return out
    }
    /// One song; when its album is not known, the recording alone is looked for (two more requests).
    public func credits(for song: CatalogueItem) async throws -> SongCredits? {
        if let c = try await credits(for: [song])[song.id] { return c }
        return try await recording(song)
    }

    // MARK: album

    private func release(for s: CatalogueItem) async throws -> (release: [String: Any], sameEdition: Bool)? {
        guard let album = s.album, let artist = s.albumArtist ?? s.artist else { return nil }
        let name = Self.plain(album), lead = PrimaryArtist.withoutFeaturing(artist)
        let rows = try await client.searchReleases(title: name, artist: lead)
        let want = NewMusic.base(album)
        var best: (rank: [Int], id: String, same: Bool)?
        for r in rows {
            guard let id = r["id"] as? String, let title = r["title"] as? String, NewMusic.base(title) == want,
                  PrimaryArtist.sameLead(Self.credit(r["artist-credit"]).map(\.name).joined(separator: " & "), lead) || Self.credit(r["artist-credit"]).first.map({ PrimaryArtist.sameLead($0.name, lead) }) == true else { continue }
            let media = (r["media"] as? [[String: Any]]) ?? []
            let counts = media.compactMap { $0["track-count"] as? Int }
            let sameCount = s.trackCount.map { n in (s.discCount ?? 1) <= 1 ? (r["track-count"] as? Int ?? counts.reduce(0, +)) == n : counts.count == s.discCount && counts.contains(n) } ?? false
            // "Album (Deluxe)" and "Album" share their name but not their edition
            let sameName = TextKey.fold(title) == TextKey.fold(name)
            let sameYear = Int((r["date"] as? String ?? "").prefix(4)) == s.year && s.year != nil
            let digital = media.contains { ($0["format"] as? String) == "Digital Media" }
            let rank = [sameName && sameCount ? 0 : 1, sameName ? 0 : 1, sameCount ? 0 : 1, sameYear ? 0 : 1, (r["status"] as? String) == "Official" ? 0 : 1, digital ? 0 : 1]
            if best == nil || rank.lexicographicallyPrecedes(best!.rank) { best = (rank, id, sameName && sameCount && sameYear) }
        }
        guard let best else { return nil }
        return (try await client.release(id: best.id), best.same)
    }

    /// "Album - Single" and "Album (Deluxe Edition) - EP" as MusicBrainz writes them.
    static func plain(_ album: String) -> String {
        album.replacingOccurrences(of: #"\s+-\s+(Single|EP)$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    static func credits(_ s: CatalogueItem, in r: [String: Any], sameEdition: Bool) -> SongCredits? {
        var found: (rank: [Int64], rec: [String: Any], track: [String: Any])?
        for m in (r["media"] as? [[String: Any]]) ?? [] {
            for t in (m["tracks"] as? [[String: Any]]) ?? [] {
                guard let rec = t["recording"] as? [String: Any] else { continue }
                let artist = s.artist ?? ""
                let title = t["title"] as? String ?? "", want = SongTitle(s.name, artist: artist)
                guard SongTitle(title, artist: artist) == want || SongTitle(rec["title"] as? String ?? "", artist: artist) == want else { continue }
                var off: Int64 = 0
                if let ms = s.durationMs, let l = (t["length"] ?? rec["length"]) as? Int {
                    off = abs(Int64(l) - ms)
                    guard off <= TrackMatchingService.toleranceMs else { continue }
                }
                let place: Int64 = (m["position"] as? Int) == (s.discNumber ?? 1) && (t["position"] as? Int) == s.trackNumber ? 0 : 1
                if found == nil || [place, off].lexicographicallyPrecedes(found!.rank) { found = ([place, off], rec, t) }
            }
        }
        guard let found else { return nil }
        var c = facts(found.rec)
        c.releaseId = r["id"] as? String
        let group = r["release-group"] as? [String: Any]
        c.albumType = ((group?["secondary-types"] as? [String])?.first) ?? group?["primary-type"] as? String
        if c.originalDate == nil { c.originalDate = SongDates.normalize(group?["first-release-date"] as? String) }
        if sameEdition {
            let label = (r["label-info"] as? [[String: Any]])?.first { ($0["label"] as? [String: Any])?["name"] is String }
            c.label = (label?["label"] as? [String: Any])?["name"] as? String
            c.catalogNumber = label?["catalog-number"] as? String
            c.upc = (r["barcode"] as? String).flatMap { $0.count >= 8 && $0.allSatisfy(\.isASCIIDigit) ? $0 : nil }
        }
        return c
    }

    // MARK: one recording

    private func recording(_ s: CatalogueItem) async throws -> SongCredits? {
        guard let artist = s.artist, let ms = s.durationMs else { return nil }
        let want = SongTitle(s.name, artist: artist)
        let hit = try await client.searchRecordings(title: s.name.replacingOccurrences(of: #"\s*[(\[].*$"#, with: "", options: .regularExpression), artist: PrimaryArtist.withoutFeaturing(artist))
            .first { r in SongTitle(r.title, artist: r.artistCredit) == want && r.lengthMs.map { abs(Int64($0) - ms) <= TrackMatchingService.toleranceMs } == true && PrimaryArtist.sameLead(r.artistCredit, artist) }
        guard let hit else { return nil }
        return Self.facts(try await client.recordingWithCredits(id: hit.id))
    }

    /// What a recording entry says: codes, first release, artists, and the people behind it.
    static func facts(_ rec: [String: Any]) -> SongCredits {
        var c = SongCredits(source: sourceName)
        func add(_ v: String?, _ p: WritableKeyPath<SongCredits, [String]>) { if let v, !v.isEmpty, !c[keyPath: p].contains(v) { c[keyPath: p].append(v) } }
        c.recordingId = rec["id"] as? String
        c.isrcs = (rec["isrcs"] as? [String]) ?? []
        c.originalDate = SongDates.normalize(rec["first-release-date"] as? String)
        for a in credit(rec["artist-credit"]) { add(a.name, \.artists); add(a.id, \.artistIds) }
        c.genres = ((rec["genres"] as? [[String: Any]]) ?? []).sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }.compactMap { $0["name"] as? String }
        for r in (rec["relations"] as? [[String: Any]]) ?? [] {
            let type = r["type"] as? String ?? ""
            if let a = (r["artist"] as? [String: Any])?["name"] as? String {
                switch type {
                case "producer": add(a, \.producers)
                case "mix", "engineer", "recording", "mastering", "arranger", "remixer", "programming":
                    let role = ["mix": "Mixing", "engineer": "Engineering", "recording": "Recording", "mastering": "Mastering", "arranger": "Arrangement", "remixer": "Remix", "programming": "Programming"][type]!
                    let x = SongCredits.Credit(role: role, name: a)
                    if !c.others.contains(x) { c.others.append(x) }
                default: break
                }
            }
            for w in ((r["work"] as? [String: Any])?["relations"] as? [[String: Any]]) ?? [] {
                guard let n = (w["artist"] as? [String: Any])?["name"] as? String else { continue }
                switch w["type"] as? String {
                case "composer": add(n, \.composers); add(n, \.songwriters)
                case "writer": add(n, \.composers); add(n, \.songwriters)
                case "lyricist": add(n, \.songwriters)
                default: break
                }
            }
        }
        return c
    }

    private static func credit(_ v: Any?) -> [(name: String, id: String?)] {
        ((v as? [[String: Any]]) ?? []).compactMap { x in
            let a = x["artist"] as? [String: Any]
            return ((x["name"] ?? a?["name"]) as? String).map { ($0, a?["id"] as? String) }
        }
    }
}

extension MusicBrainzClient {
    func searchReleases(title: String, artist: String) async throws -> [[String: Any]] {
        // "House of Balloons (Original)" is only "House of Balloons" there
        let short = title.replacingOccurrences(of: #"\s*[(\[].*$"#, with: "", options: .regularExpression)
        let names = short.isEmpty || short == title ? luceneQuoted(title) : "(\(luceneQuoted(title)) OR \(luceneQuoted(short)))"
        let u = URL(string: Self.base + "release/?fmt=json&limit=50&query=" + enc("release:" + names + " AND artist:" + luceneQuoted(artist)))!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return (o["releases"] as? [[String: Any]]) ?? []
    }
    /// A release with its songs, their codes and the people credited on them.
    func release(id: String) async throws -> [String: Any] {
        try await entry("release/\(enc(id))?fmt=json&inc=recordings+artist-credits+labels+isrcs+release-groups+genres+recording-level-rels+work-rels+work-level-rels+artist-rels")
    }
    func recordingWithCredits(id: String) async throws -> [String: Any] {
        try await entry("recording/\(enc(id))?fmt=json&inc=artist-credits+isrcs+genres+work-rels+work-level-rels+artist-rels")
    }
    private func entry(_ s: String) async throws -> [String: Any] {
        guard let o = try await get.json(URL(string: Self.base + s)!) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        return o
    }
}
