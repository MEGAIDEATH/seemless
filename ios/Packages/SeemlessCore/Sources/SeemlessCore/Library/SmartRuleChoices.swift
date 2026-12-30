import Foundation

// What the smart playlist page offers, so that a rule is chosen and never typed: the conditions of each field in
// words, the numbers that make sense for it, and the artists, albums, genres … the library really has.

/// Something from the library a rule can ask for.
public struct SmartChoice: Equatable, Hashable, Identifiable, Sendable {
    public let value: String
    public let songs: Int
    /// A song with this value, for its cover.
    public let trackId: UUID
    public var id: String { value }
}

public enum SmartGroup: String, CaseIterable, Sendable {
    case music, listening, file
    public var label: String {
        switch self { case .music: return "The Music"; case .listening: return "How You Listen"; case .file: return "The File" }
    }
    public var fields: [SmartField] {
        switch self {
        case .music: return [.artist, .album, .genre, .title]
        case .listening: return [.favorite, .rating, .playCount, .playedDaysAgo, .neverPlayed, .skipCount, .disliked]
        case .file: return [.addedDaysAgo, .format, .sampleRate, .bitDepth, .hasArtwork, .hasLyrics, .loopStatus]
        }
    }
}

extension SmartField {
    /// The name on its tile and card.
    public var name: String {
        switch self {
        case .playCount: return "Plays"; case .skipCount: return "Skips"; case .sampleRate: return "Sample Rate"; case .bitDepth: return "Bit Depth"
        case .addedDaysAgo: return "Date Added"; case .playedDaysAgo: return "Last Played"; case .format: return "File Format"
        case .hasLyrics: return "Lyrics"; case .hasArtwork: return "Artwork"; case .neverPlayed: return "Never Played"; case .loopStatus: return "Loop"
        case .artist, .album, .genre, .title, .rating, .favorite, .disliked: return label
        }
    }

    /// The conditions on offer. A rule made elsewhere may have another one: it is shown too.
    public func ops(with current: SmartOp? = nil) -> [SmartOp] {
        var l: [SmartOp]
        switch self {
        case .artist, .album, .genre, .title: l = [.is, .isNot, .contains, .notContains]
        case .format, .loopStatus: l = [.is, .isNot]
        case .rating, .playCount, .skipCount, .sampleRate, .bitDepth: l = [.gte, .eq, .lte]
        case .addedDaysAgo, .playedDaysAgo: l = [.lte, .gt]
        case .favorite, .disliked, .hasLyrics, .hasArtwork, .neverPlayed: l = []
        }
        if let current, !l.contains(current), kind != .flag, SmartOp.forKind(kind).contains(current) { l.append(current) }
        return l
    }

    public func phrase(_ op: SmartOp) -> String {
        switch self {
        case .addedDaysAgo, .playedDaysAgo:
            switch op {
            case .lte: return "in the last"; case .lt: return "less than"; case .gt: return "more than"; case .gte: return "at least"; default: return "exactly"
            }
        case .rating, .playCount, .skipCount, .sampleRate, .bitDepth:
            switch op {
            case .gte: return "at least"; case .gt: return "more than"; case .lte: return "at most"; case .lt: return "less than"; default: return "exactly"
            }
        default: return op.label
        }
    }

    /// Yes and no in words.
    public func answer(_ yes: Bool) -> String {
        switch self {
        case .favorite: return yes ? "Favourites" : "Not Favourites"
        case .disliked: return yes ? "Disliked" : "Not Disliked"
        case .hasLyrics: return yes ? "With Lyrics" : "Without Lyrics"
        case .hasArtwork: return yes ? "With Artwork" : "Without Artwork"
        case .neverPlayed: return yes ? "Never Played" : "Played Before"
        default: return yes ? "Yes" : "No"
        }
    }

    /// The numbers to choose from. `present`: what the songs have, for sample rate and bit depth.
    public func numbers(present: [Int] = [], current: [Int] = []) -> [Int] {
        let l: [Int]
        switch self {
        case .rating: l = Array(0...5)
        case .playCount, .skipCount: l = Array(0...10) + [15, 20, 25, 30, 40, 50, 75, 100, 200, 500]
        case .addedDaysAgo, .playedDaysAgo: l = [1, 2, 3, 7, 14, 21, 30, 60, 90, 180, 365, 730]
        case .sampleRate: l = present.isEmpty ? [44_100, 48_000, 96_000, 192_000] : present
        case .bitDepth: l = present.isEmpty ? [16, 24] : present
        default: return []
        }
        return Array(Set(l + current)).sorted()
    }

    public func valueLabel(_ value: String) -> String {
        let n = Int(value.trimmingCharacters(in: .whitespaces))
        switch self {
        case .rating: return n.map { $0 == 0 ? "no stars" : $0 == 1 ? "1 star" : "\($0) stars" } ?? value
        case .playCount: return n.map { $0 == 1 ? "1 play" : "\($0) plays" } ?? value
        case .skipCount: return n.map { $0 == 1 ? "1 skip" : "\($0) skips" } ?? value
        case .addedDaysAgo, .playedDaysAgo:
            guard let n else { return value }
            switch n {
            case 7: return "week"; case 14: return "2 weeks"; case 21: return "3 weeks"; case 30: return "month"; case 60: return "2 months"
            case 90: return "3 months"; case 180: return "6 months"; case 365: return "year"; case 730: return "2 years"
            case 1: return "day"; default: return "\(n) days"
            }
        case .sampleRate:
            guard let n else { return value }
            return n % 1000 == 0 ? "\(n / 1000) kHz" : String(format: "%.1f kHz", Double(n) / 1000)
        case .bitDepth: return n.map { "\($0)-bit" } ?? value
        case .loopStatus: return LoopState(rawValue: value.uppercased())?.label ?? value
        default: return value
        }
    }
}

extension SmartRule {
    /// A rule as it is when its tile is tapped. Rules on names wait for a choice from the library.
    public static func start(_ f: SmartField) -> SmartRule {
        switch f {
        case .artist, .album, .genre, .title, .format: return SmartRule(f, .is, "")
        case .rating: return SmartRule(f, .eq, "4", more: ["5"])
        case .playCount: return SmartRule(f, .gte, "5")
        case .skipCount: return SmartRule(f, .lte, "0")
        case .sampleRate: return SmartRule(f, .eq, "96000")
        case .bitDepth: return SmartRule(f, .eq, "24")
        case .addedDaysAgo, .playedDaysAgo: return SmartRule(f, .lte, "30")
        case .favorite, .disliked, .hasLyrics, .hasArtwork, .neverPlayed: return SmartRule(f, .is, "true")
        case .loopStatus: return SmartRule(f, .is, LoopState.loopable.rawValue)
        }
    }

    /// Every value, the first one included.
    public var values: [String] {
        get { [value] + more }
        set { value = newValue.first ?? ""; more = Array(newValue.dropFirst()) }
    }

    /// Whether the rule can ask for several values: names, loops, and numbers that are to be met exactly. "At least" and "in the last" are ranges.
    public var takesSeveral: Bool {
        switch field.kind { case .text, .choice: return true; case .number: return op == .eq; case .flag: return false }
    }

    /// The same rule with another condition. A range keeps the one of several numbers that takes in the others.
    public func asking(_ new: SmartOp) -> SmartRule {
        var r = self
        r.op = new
        guard !more.isEmpty, !r.takesSeveral else { return r }
        let n = values.compactMap { Int($0) }
        r.values = [(new == .lte || new == .lt ? n.max() : n.min()).map(String.init) ?? value]
        return r
    }

    /// One value more, or one less; the last one stays.
    public func toggling(_ v: String) -> SmartRule {
        var r = self, l = values.filter { !$0.isEmpty }
        if l.contains(v) { l.removeAll { $0 == v } } else { l.append(v) }
        guard !l.isEmpty else { return self }
        if field.kind == .number { l.sort { (Int($0) ?? 0) < (Int($1) ?? 0) } }
        r.values = l
        return r
    }

    /// The values in a few words: "Air", "Air or Moby", "Air, Moby or 3 more".
    public var valueText: String {
        let l = values.map { field.valueLabel($0) }, last = op == .isNot || op == .notContains ? "nor" : "or"
        switch l.count {
        case 1: return l[0]
        case 2: return "\(l[0]) \(last) \(l[1])"
        default: return "\(l[0]), \(l[1]) \(last) \(l.count - 2) more"
        }
    }

    /// Still waits for something to be chosen.
    public var isOpen: Bool { field.kind == .text && value.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The answer of a yes/no rule, whichever way it was written.
    public var isYes: Bool { !["false", "no", "0"].contains(value.trimmingCharacters(in: .whitespaces).lowercased()) != (op == .isNot) }

    /// The rule in words: "Last Played more than 3 months ago".
    public var sentence: String {
        if field.kind == .flag { return field.answer(isYes) }
        let v = isOpen ? "…" : valueText
        let ago = field == .addedDaysAgo || field == .playedDaysAgo
        return [field.name, field.phrase(op), v].joined(separator: " ") + (ago && op != .lte ? " ago" : "")
    }
}

extension SmartPlaylist {
    /// Without the rules nothing was chosen for yet.
    public var settled: SmartPlaylist { var p = self; p.rules.removeAll(where: \.isOpen); return p }

    /// A name for a playlist that was given none: what its first two rules ask for.
    public var suggestedName: String {
        let parts = settled.rules.prefix(2).map { r -> String in
            r.op == .is && r.field.kind == .text ? r.valueText : r.sentence
        }
        return parts.isEmpty ? "Smart Playlist" : parts.joined(separator: matchAll ? ", " : " or ")
    }
}

/// A ready-made start: its rules are on the page afterwards and can be changed like any other.
public struct SmartIdea: Equatable, Identifiable, Sendable {
    public let name: String
    public let rules: [SmartRule]
    public var sort: SmartSort = .title
    public var limit = 0
    public var id: String { name }

    public static let all: [SmartIdea] = [
        SmartIdea(name: "Not Heard for 3 Months", rules: [SmartRule(.playedDaysAgo, .gt, "90")], sort: .mostPlayed),
        SmartIdea(name: "Favourites I Forgot", rules: [SmartRule(.favorite, .is, "true"), SmartRule(.playedDaysAgo, .gt, "30")], sort: .mostPlayed),
        SmartIdea(name: "New This Month", rules: [SmartRule(.addedDaysAgo, .lte, "30")], sort: .recentlyAdded),
        SmartIdea(name: "New and Unheard", rules: [SmartRule(.addedDaysAgo, .lte, "90"), SmartRule(.neverPlayed, .is, "true")], sort: .recentlyAdded),
        SmartIdea(name: "On Repeat Lately", rules: [SmartRule(.playedDaysAgo, .lte, "30"), SmartRule(.playCount, .gte, "5")], sort: .mostPlayed, limit: 50),
        SmartIdea(name: "Top Rated", rules: [SmartRule(.rating, .gte, "4")], sort: .rating),
        SmartIdea(name: "Never Skipped", rules: [SmartRule(.skipCount, .lte, "0"), SmartRule(.playCount, .gte, "3")], sort: .mostPlayed),
        SmartIdea(name: "Best Quality", rules: [SmartRule(.bitDepth, .gte, "24")], sort: .artist),
    ]
}

public enum SmartChoices {
    /// The values of a field in the library, each spelling once, by name.
    public static func of(_ field: SmartField, in tracks: [Track]) -> [SmartChoice] {
        var spelling: [String: [String: Int]] = [:], first: [String: UUID] = [:], songs: [String: Int] = [:], covered = Set<String>()
        for t in tracks {
            let values: [String?]
            switch field {
            case .artist: values = [t.artist, t.albumArtist]
            case .album: values = [t.album]
            case .genre: values = [t.genre]
            case .title: values = [t.title]
            case .format: values = [t.format]
            default: return []
            }
            var here = Set<String>()
            for v in values {
                guard let s = v?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { continue }
                let k = TextKey.fold(s)
                spelling[k, default: [:]][s, default: 0] += 1
                guard here.insert(k).inserted else { continue }
                songs[k, default: 0] += 1
                if first[k] == nil || (t.hasArtwork && !covered.contains(k)) { first[k] = t.id }
                if t.hasArtwork { covered.insert(k) }
            }
        }
        return songs.map { k, n in
            let name = spelling[k]!.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }!.key
            return SmartChoice(value: name, songs: n, trackId: first[k]!)
        }
        .sorted { let c = $0.value.localizedCaseInsensitiveCompare($1.value); return c == .orderedSame ? $0.value < $1.value : c == .orderedAscending }
    }

    /// The sample rates or bit depths the songs have.
    public static func numbers(_ field: SmartField, in tracks: [Track]) -> [Int] {
        switch field {
        case .sampleRate: return Array(Set(tracks.compactMap { t -> Int? in Int(t.sampleRate) })).filter { $0 > 0 }.sorted()
        case .bitDepth: return Array(Set(tracks.compactMap(\.bitDepth))).filter { $0 > 0 }.sorted()
        default: return []
        }
    }
}
