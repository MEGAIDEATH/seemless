import Foundation

// Port of core/library/SmartPlaylists.kt and Duplicates.kt. Enum raw values are the Kotlin names,
// so smart playlists exported on Android import here unchanged and vice versa.

public enum LoopState: String, Codable, CaseIterable, Sendable {
    case loopable = "LOOPABLE", unloopable = "UNLOOPABLE", awaiting = "AWAITING", noLoop = "NO_LOOP", failed = "FAILED"
    public var label: String {
        switch self {
        case .loopable: return "Has a seamless loop"
        case .unloopable: return "Marked unloopable"
        case .awaiting: return "Not analysed yet"
        case .noLoop: return "No suitable loop"
        case .failed: return "Analysis failed"
        }
    }
}

public struct TrackFacts: Equatable, Sendable {
    public var id: UUID, title: String, artist: String?, album: String?, albumArtist: String?, genre: String?
    public var format: String?, sampleRate: Int?, bitDepth: Int?
    public var rating: Int, favorite: Bool, disliked: Bool, playCount: Int, skipCount: Int
    /// Epoch ms.
    public var dateAdded: Int64, lastPlayedAt: Int64?
    public var loopStatus: LoopState, hasLyrics: Bool?, hasArtwork: Bool
    public init(id: UUID, title: String, artist: String?, album: String?, albumArtist: String?, genre: String?, format: String?, sampleRate: Int?,
                bitDepth: Int?, rating: Int, favorite: Bool, disliked: Bool, playCount: Int, skipCount: Int, dateAdded: Int64, lastPlayedAt: Int64?,
                loopStatus: LoopState, hasLyrics: Bool?, hasArtwork: Bool) {
        self.id = id; self.title = title; self.artist = artist; self.album = album; self.albumArtist = albumArtist; self.genre = genre
        self.format = format; self.sampleRate = sampleRate; self.bitDepth = bitDepth; self.rating = rating; self.favorite = favorite
        self.disliked = disliked; self.playCount = playCount; self.skipCount = skipCount; self.dateAdded = dateAdded
        self.lastPlayedAt = lastPlayedAt; self.loopStatus = loopStatus; self.hasLyrics = hasLyrics; self.hasArtwork = hasArtwork
    }
}

public enum SmartField: String, Codable, CaseIterable, Sendable {
    case artist = "ARTIST", album = "ALBUM", genre = "GENRE", title = "TITLE", format = "FORMAT"
    case rating = "RATING", playCount = "PLAY_COUNT", skipCount = "SKIP_COUNT", sampleRate = "SAMPLE_RATE", bitDepth = "BIT_DEPTH"
    case addedDaysAgo = "ADDED_DAYS_AGO", playedDaysAgo = "PLAYED_DAYS_AGO"
    case favorite = "FAVORITE", disliked = "DISLIKED", hasLyrics = "HAS_LYRICS", hasArtwork = "HAS_ARTWORK", neverPlayed = "NEVER_PLAYED"
    case loopStatus = "LOOP_STATUS"

    public enum Kind: Sendable { case text, number, flag, choice }
    public var kind: Kind {
        switch self {
        case .artist, .album, .genre, .title, .format: return .text
        case .rating, .playCount, .skipCount, .sampleRate, .bitDepth, .addedDaysAgo, .playedDaysAgo: return .number
        case .favorite, .disliked, .hasLyrics, .hasArtwork, .neverPlayed: return .flag
        case .loopStatus: return .choice
        }
    }
    public var label: String {
        switch self {
        case .artist: return "Artist"; case .album: return "Album"; case .genre: return "Genre"; case .title: return "Title"
        case .format: return "File format"; case .rating: return "Rating"; case .playCount: return "Play count"; case .skipCount: return "Skip count"
        case .sampleRate: return "Sample rate (Hz)"; case .bitDepth: return "Bit depth"; case .addedDaysAgo: return "Added (days ago)"
        case .playedDaysAgo: return "Last played (days ago)"; case .favorite: return "Favourite"; case .disliked: return "Disliked"
        case .hasLyrics: return "Has lyrics"; case .hasArtwork: return "Has artwork"; case .neverPlayed: return "Never played"
        case .loopStatus: return "Loop status"
        }
    }
}

public enum SmartOp: String, Codable, CaseIterable, Sendable {
    case `is` = "IS", isNot = "IS_NOT", contains = "CONTAINS", notContains = "NOT_CONTAINS", eq = "EQ", gt = "GT", gte = "GTE", lt = "LT", lte = "LTE"
    public var label: String {
        switch self {
        case .is: return "is"; case .isNot: return "is not"; case .contains: return "contains"; case .notContains: return "does not contain"
        case .eq: return "="; case .gt: return ">"; case .gte: return "≥"; case .lt: return "<"; case .lte: return "≤"
        }
    }
    public static func forKind(_ k: SmartField.Kind) -> [SmartOp] {
        switch k {
        case .text: return [.is, .isNot, .contains, .notContains]
        case .number: return [.eq, .gt, .gte, .lt, .lte]
        case .flag, .choice: return [.is, .isNot]
        }
    }
}

public struct SmartRule: Codable, Equatable, Hashable, Sendable {
    public var field: SmartField, op: SmartOp, value: String
    /// Further values of a rule: "is" and "exactly" ask for any of them, "is not" for none.
    public var more: [String]
    public init(_ field: SmartField, _ op: SmartOp, _ value: String, more: [String] = []) { self.field = field; self.op = op; self.value = value; self.more = more }

    enum CodingKeys: String, CodingKey { case field, op, value, more }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        field = try c.decode(SmartField.self, forKey: .field); op = try c.decode(SmartOp.self, forKey: .op); value = try c.decode(String.self, forKey: .value)
        more = (try? c.decodeIfPresent([String].self, forKey: .more)) ?? []
    }
    /// A rule with one value is written as it always was.
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(field, forKey: .field); try c.encode(op, forKey: .op); try c.encode(value, forKey: .value)
        if !more.isEmpty { try c.encode(more, forKey: .more) }
    }
}

public enum SmartSort: String, Codable, CaseIterable, Sendable {
    case title = "TITLE", artist = "ARTIST", recentlyAdded = "RECENTLY_ADDED", mostPlayed = "MOST_PLAYED", leastPlayed = "LEAST_PLAYED"
    case mostSkipped = "MOST_SKIPPED", rating = "RATING", recentlyPlayed = "RECENTLY_PLAYED"
    public var label: String {
        switch self {
        case .title: return "Title"; case .artist: return "Artist"; case .recentlyAdded: return "Recently added"; case .mostPlayed: return "Most played"
        case .leastPlayed: return "Least played"; case .mostSkipped: return "Most skipped"; case .rating: return "Rating"; case .recentlyPlayed: return "Recently played"
        }
    }
}

public struct SmartPlaylist: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// true: every rule (AND); false: any rule (OR).
    public var matchAll: Bool
    public var rules: [SmartRule]
    public var sort: SmartSort
    /// 0 = no limit.
    public var limit: Int
    public var builtIn: Bool
    public init(id: String, name: String, matchAll: Bool, rules: [SmartRule], sort: SmartSort = .title, limit: Int = 0, builtIn: Bool = false) {
        self.id = id; self.name = name; self.matchAll = matchAll; self.rules = rules; self.sort = sort; self.limit = limit; self.builtIn = builtIn
    }

    enum CodingKeys: String, CodingKey { case id, name, matchAll, rules, sort, limit, builtIn }
    /// Lenient like the Kotlin reader: unknown fields/ops are dropped, missing values defaulted.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Smart playlist"
        matchAll = try c.decodeIfPresent(Bool.self, forKey: .matchAll) ?? true
        struct LooseRule: Decodable { let field: String?; let op: String?; let value: String?; let more: [String]? }
        let loose = (try? c.decodeIfPresent([LooseRule].self, forKey: .rules)) ?? []
        rules = loose.compactMap { r in
            guard let f = r.field.flatMap(SmartField.init(rawValue:)), let o = r.op.flatMap(SmartOp.init(rawValue:)) else { return nil }
            return SmartRule(f, o, r.value ?? "", more: r.more ?? [])
        }
        sort = (try? c.decodeIfPresent(String.self, forKey: .sort)).flatMap { $0 }.flatMap(SmartSort.init(rawValue:)) ?? .title
        limit = (try? c.decodeIfPresent(Int.self, forKey: .limit)).flatMap { $0 } ?? 0
        builtIn = (try? c.decodeIfPresent(Bool.self, forKey: .builtIn)).flatMap { $0 } ?? false
    }
}

public enum SmartPlaylists {
    private static let day: Int64 = 86_400_000

    public static func matches(_ r: SmartRule, _ t: TrackFacts, now: Int64) -> Bool {
        if !r.more.isEmpty {
            let each = r.values.lazy.map { matches(SmartRule(r.field, r.op, $0), t, now: now) }
            return r.op == .isNot || r.op == .notContains ? each.allSatisfy { $0 } : each.contains(true)
        }
        func text(_ v: String?) -> Bool {
            let a = TextKey.fold(v ?? ""), b = TextKey.fold(r.value)
            switch r.op {
            case .is: return a == b
            case .isNot: return a != b
            case .contains: return !b.isEmpty && a.contains(b)
            case .notContains: return b.isEmpty || !a.contains(b)
            default: return false
            }
        }
        func num(_ v: Int64?) -> Bool {
            guard let x = Double(r.value.trimmingCharacters(in: .whitespaces)), let v else { return false }
            let d = Double(v)
            switch r.op {
            case .eq: return d == x; case .gt: return d > x; case .gte: return d >= x; case .lt: return d < x; case .lte: return d <= x
            default: return false
            }
        }
        func flag(_ v: Bool?) -> Bool {
            guard let v else { return false }
            let want = !["false", "no", "0"].contains(r.value.trimmingCharacters(in: .whitespaces).lowercased())
            return r.op == .isNot ? v != want : v == want
        }
        // Kotlin's Long division truncates toward zero
        func days(_ ms: Int64) -> Int64 { ms / day }
        switch r.field {
        case .artist: return text(t.artist) || ((r.op == .is || r.op == .contains) && text(t.albumArtist))
        case .album: return text(t.album)
        case .genre: return text(t.genre)
        case .title: return text(t.title)
        case .format: return text(t.format)
        case .rating: return num(Int64(t.rating))
        case .playCount: return num(Int64(t.playCount))
        case .skipCount: return num(Int64(t.skipCount))
        case .sampleRate: return num(t.sampleRate.map(Int64.init))
        case .bitDepth: return num(t.bitDepth.map(Int64.init))
        case .addedDaysAgo: return num(days(now - t.dateAdded))
        case .playedDaysAgo: return num(t.lastPlayedAt.map { days(now - $0) })
        case .favorite: return flag(t.favorite)
        case .disliked: return flag(t.disliked)
        case .hasLyrics: return flag(t.hasLyrics)
        case .hasArtwork: return flag(t.hasArtwork)
        case .neverPlayed: return flag(t.playCount == 0)
        case .loopStatus: return (t.loopStatus.rawValue == r.value.trimmingCharacters(in: .whitespaces).uppercased()) == (r.op != .isNot)
        }
    }

    public static func evaluate(_ p: SmartPlaylist, _ tracks: [TrackFacts], now: Int64) -> [TrackFacts] {
        let hits = tracks.filter { t in
            p.rules.isEmpty ? true : p.matchAll ? p.rules.allSatisfy { matches($0, t, now: now) } : p.rules.contains { matches($0, t, now: now) }
        }
        let lc: (String?) -> String = { ($0 ?? "").lowercased() }
        let sorted: [TrackFacts]
        switch p.sort {
        case .title: sorted = hits.stableSorted { lc($0.title) < lc($1.title) }
        case .artist: sorted = hits.stableSorted { a, b in
            if lc(a.artist) != lc(b.artist) { return lc(a.artist) < lc(b.artist) }
            if lc(a.album) != lc(b.album) { return lc(a.album) < lc(b.album) }
            return lc(a.title) < lc(b.title)
        }
        case .recentlyAdded: sorted = hits.stableSorted { $0.dateAdded > $1.dateAdded }
        case .mostPlayed: sorted = hits.stableSorted { $0.playCount != $1.playCount ? $0.playCount > $1.playCount : lc($0.title) < lc($1.title) }
        case .leastPlayed: sorted = hits.stableSorted { $0.playCount != $1.playCount ? $0.playCount < $1.playCount : lc($0.title) < lc($1.title) }
        case .mostSkipped: sorted = hits.stableSorted { $0.skipCount != $1.skipCount ? $0.skipCount > $1.skipCount : lc($0.title) < lc($1.title) }
        case .rating: sorted = hits.stableSorted { $0.rating != $1.rating ? $0.rating > $1.rating : lc($0.title) < lc($1.title) }
        case .recentlyPlayed: sorted = hits.stableSorted { ($0.lastPlayedAt ?? 0) > ($1.lastPlayedAt ?? 0) }
        }
        return p.limit > 0 ? Array(sorted.prefix(p.limit)) : sorted
    }

    public static let builtIn: [SmartPlaylist] = [
        SmartPlaylist(id: "b:fav", name: "Favorite Songs", matchAll: true, rules: [SmartRule(.favorite, .is, "true")], sort: .artist, builtIn: true),
        SmartPlaylist(id: "b:loopable", name: "Loopable Songs", matchAll: true, rules: [SmartRule(.loopStatus, .is, "LOOPABLE")], builtIn: true),
        SmartPlaylist(id: "b:unloopable", name: "Unloopable Songs", matchAll: true, rules: [SmartRule(.loopStatus, .is, "UNLOOPABLE")], builtIn: true),
        SmartPlaylist(id: "b:awaiting", name: "Songs Awaiting Loop Analysis", matchAll: true, rules: [SmartRule(.loopStatus, .is, "AWAITING")], builtIn: true),
        SmartPlaylist(id: "b:never", name: "Never Played", matchAll: true, rules: [SmartRule(.neverPlayed, .is, "true")], builtIn: true),
        SmartPlaylist(id: "b:recent", name: "Recently Added", matchAll: true, rules: [SmartRule(.addedDaysAgo, .lte, "30")], sort: .recentlyAdded, builtIn: true),
        SmartPlaylist(id: "b:most", name: "Most Played", matchAll: true, rules: [SmartRule(.playCount, .gt, "0")], sort: .mostPlayed, limit: 50, builtIn: true),
        SmartPlaylist(id: "b:least", name: "Least Played", matchAll: true, rules: [], sort: .leastPlayed, limit: 50, builtIn: true),
        SmartPlaylist(id: "b:skipped", name: "Most Skipped", matchAll: true, rules: [SmartRule(.skipCount, .gt, "0")], sort: .mostSkipped, limit: 50, builtIn: true),
        SmartPlaylist(id: "b:rated", name: "Highly Rated", matchAll: true, rules: [SmartRule(.rating, .gte, "4")], sort: .rating, builtIn: true),
        SmartPlaylist(id: "b:nolyrics", name: "Songs Without Lyrics", matchAll: true, rules: [SmartRule(.hasLyrics, .is, "false")], sort: .artist, builtIn: true),
        SmartPlaylist(id: "b:noart", name: "Songs Without Artwork", matchAll: true, rules: [SmartRule(.hasArtwork, .is, "false")], sort: .artist, builtIn: true),
        SmartPlaylist(id: "b:flac", name: "FLAC Collection", matchAll: true, rules: [SmartRule(.format, .is, "FLAC")], sort: .artist, builtIn: true),
        SmartPlaylist(id: "b:alac", name: "ALAC Collection", matchAll: true, rules: [SmartRule(.format, .is, "ALAC")], sort: .artist, builtIn: true),
    ]
}

// MARK: - Duplicates

public struct DupCandidate: Equatable, Sendable {
    public var id: UUID, title: String, artist: String?, durationMs: Int64, sizeBytes: Int64, quickHash: String?
    public var codec: String?, sampleRate: Int?, bitDepth: Int?, bitrate: Int?
    public init(id: UUID, title: String, artist: String?, durationMs: Int64, sizeBytes: Int64, quickHash: String?, codec: String?, sampleRate: Int?, bitDepth: Int?, bitrate: Int?) {
        self.id = id; self.title = title; self.artist = artist; self.durationMs = durationMs; self.sizeBytes = sizeBytes; self.quickHash = quickHash
        self.codec = codec; self.sampleRate = sampleRate; self.bitDepth = bitDepth; self.bitrate = bitrate
    }
}

public enum DupKind: String, Sendable {
    case identicalFile, sameSong
    public var label: String { self == .identicalFile ? "Identical files" : "Same song, different files" }
}

/// Tracks that look like copies of each other; `keep` is the best-quality one. Nothing is ever deleted automatically.
public struct DuplicateGroup: Equatable, Sendable { public let kind: DupKind; public let tracks: [DupCandidate]; public let keep: UUID }

public enum Duplicates {
    public static let durationToleranceMs: Int64 = 2_000
    private static let lossless = ["flac", "alac", "wav", "pcm", "aiff", "aif", "ape", "wv", "wavpack", "tta"]

    public static func isLossless(_ c: DupCandidate) -> Bool {
        guard let codec = c.codec?.lowercased() else { return false }
        return lossless.contains { codec.contains($0) }
    }

    /// true when a is better than b: lossless, then bit depth, sample rate, bitrate, size.
    public static func better(_ a: DupCandidate, _ b: DupCandidate) -> Bool {
        let ka = [isLossless(a) ? 1 : 0, a.bitDepth ?? 0, a.sampleRate ?? 0, a.bitrate ?? 0]
        let kb = [isLossless(b) ? 1 : 0, b.bitDepth ?? 0, b.sampleRate ?? 0, b.bitrate ?? 0]
        if ka != kb { return ka.lexicographicallyPrecedes(kb) == false }
        if a.sizeBytes != b.sizeBytes { return a.sizeBytes > b.sizeBytes }
        return a.id.uuidString < b.id.uuidString
    }

    public static func find(_ tracks: [DupCandidate]) -> [DuplicateGroup] {
        var out: [DuplicateGroup] = []
        var identicalIds = Set<UUID>()
        var hashGroups: [String: [DupCandidate]] = [:], hashOrder: [String] = []
        for t in tracks { guard let h = t.quickHash else { continue }; let k = "\(h)/\(t.sizeBytes)"; if hashGroups[k] == nil { hashOrder.append(k) }; hashGroups[k, default: []].append(t) }
        for k in hashOrder { let g = hashGroups[k]!; if g.count > 1 { out.append(group(.identicalFile, g)); g.forEach { identicalIds.insert($0.id) } } }
        var songGroups: [String: [DupCandidate]] = [:], songOrder: [String] = []
        for t in tracks where !t.title.trimmingCharacters(in: .whitespaces).isEmpty && t.durationMs > 0 {
            let k = TextKey.track(t.artist, t.title); if songGroups[k] == nil { songOrder.append(k) }; songGroups[k, default: []].append(t)
        }
        for k in songOrder {
            let same = songGroups[k]!
            guard same.count > 1 else { continue }
            let sorted = same.stableSorted { $0.durationMs < $1.durationMs }
            var run = [sorted[0]]
            func flush() {
                var seen = Set<String>()
                let distinct = run.filter { seen.insert(identicalIds.contains($0.id) ? "\($0.quickHash ?? "")/\($0.sizeBytes)" : "id\($0.id)").inserted }
                if distinct.count > 1 { out.append(group(.sameSong, run)) }
            }
            for t in sorted.dropFirst() {
                if abs(t.durationMs - run.last!.durationMs) <= durationToleranceMs { run.append(t) } else { flush(); run = [t] }
            }
            flush()
        }
        return out
    }

    private static func group(_ kind: DupKind, _ g: [DupCandidate]) -> DuplicateGroup {
        let sorted = g.stableSorted(by: better)
        return DuplicateGroup(kind: kind, tracks: sorted, keep: sorted[0].id)
    }
}
