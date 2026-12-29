import Foundation

/// The mixes Seemless makes beside Rotation: moods, favourites, new music and the four seasons. Each is made from the
/// user's own library and changes a little every day (about a seventh of the songs), so it stays the same mix.
public enum SeemlessMix: String, CaseIterable, Sendable {
    case favorites, chill, newMusic, energy, lateNight, winter, spring, summer, fall

    public static let rotation = "rotation", fastRotation = "rotation:fast", slowRotation = "rotation:slow", genreRotation = "rotation:genre:"
    public enum Season: String, CaseIterable, Sendable {
        case winter, spring, summer, fall
        public init(month: Int) { self = month == 12 || month < 3 ? .winter : month < 6 ? .spring : month < 9 ? .summer : .fall }
        var words: [String] {
            switch self {
            case .winter: return ["winter", "snow", "cold", "christmas", "december", "january", "ice", "frost"]
            case .spring: return ["spring", "april", "may", "bloom", "flower", "flowers", "rain"]
            case .summer: return ["summer", "sun", "sunshine", "july", "august", "beach", "heat", "hot"]
            case .fall: return ["autumn", "fall", "september", "october", "november", "leaves", "harvest"]
            }
        }
    }
    public var season: Season? { Season(rawValue: rawValue) }

    /// The name in two parts: large, and light below it. The cover shows both.
    public var name: (bold: String, light: String) {
        switch self {
        case .favorites: return ("Favorites", "Mix"); case .chill: return ("Chill", "Mix"); case .newMusic: return ("New Music", "Mix")
        case .energy: return ("Energy", "Mix"); case .lateNight: return ("Late Night", "Mix")
        case .winter: return ("Winter", "Mix"); case .spring: return ("Spring", "Mix"); case .summer: return ("Summer", "Mix"); case .fall: return ("Fall", "Mix")
        }
    }
    public var about: String {
        switch self {
        case .favorites: return "Songs you marked as favourites, in turn, a few new ones each day."
        case .chill: return "Slow, soft songs from your library to lean back to."
        case .newMusic: return "The newest in your library: just added, or just released."
        case .energy: return "The fastest and loudest songs you have."
        case .lateNight: return "What you play after ten, and quiet songs that go with it."
        case .winter: return "Quiet, darker songs, and what you play in the cold months."
        case .spring: return "Bright, easy songs, and what you play in spring."
        case .summer: return "Warm, fast, loud, and what you play in summer."
        case .fall: return "Mellow, warm songs, and what you play in autumn."
        }
    }

    public static func name(_ id: String) -> (bold: String, light: String)? {
        if let m = SeemlessMix(rawValue: id) { return m.name }
        if id == rotation { return ("Rotation", "Mix") }
        if id == fastRotation { return ("Fast", "Rotation") }
        if id == slowRotation { return ("Slow", "Rotation") }
        if id.hasPrefix(genreRotation), let g = GenreTaxonomy.genre(id: String(id.dropFirst(genreRotation.count))) { return (g.name, "Rotation") }
        return nil
    }

    public struct Input: Sendable {
        public var tracks: [Track], history: [ListenRecord], preferences: ForYouPreferences, available: Set<UUID>
        public var artistGenres: [String: [String]]
        public var tempo: [UUID: Double]
        public var now: Date, calendar: Calendar
        public init(tracks: [Track], history: [ListenRecord], preferences: ForYouPreferences = .init(), available: Set<UUID>, artistGenres: [String: [String]] = [:], tempo: [UUID: Double] = [:],
                    now: Date = Date(), calendar: Calendar = .current) {
            self.tracks = tracks; self.history = history; self.preferences = preferences; self.available = available; self.artistGenres = artistGenres; self.tempo = tempo
            self.now = now; self.calendar = calendar
        }
    }
    public static let size = 40, minimum = 8

    /// What can be told about how a song feels, 0…1; nil: not known.
    struct Feel { var calm: Double?; var minor: Bool?; var bpm: Double?; var family: String? }

    static func feel(_ t: Track, bpm: Double?, genre: String?) -> Feel {
        let family = MixEngine.family(of: genre)?.id
        var parts: [(Double, Double)] = []
        if let f = family { parts.append((["atmospheric": 0.95, "classical": 0.95, "folk": 0.8, "soul": 0.7, "world": 0.5, "pop": 0.45, "hiphop": 0.4, "electronic": 0.3, "rock": 0.2][f] ?? 0.5, 0.4)) }
        if let b = bpm, b > 0 { parts.append((min(max((130 - b) / 45, 0), 1), 0.3)) }
        if let l = t.loudness?.integratedLufs { parts.append((min(max((-7 - l) / 9, 0), 1), 0.3)) }
        let w = parts.reduce(0) { $0 + $1.1 }
        return Feel(calm: w == 0 ? nil : parts.reduce(0) { $0 + $1.0 * $1.1 } / w, minor: t.mixAnalysis.flatMap { $0.keyConfidence > 0.1 ? $0.keyMinor : nil }, bpm: bpm, family: family)
    }

    /// All mixes the library has enough songs for, by id.
    public static func make(_ input: Input) -> [String: [UUID]] {
        let resolver = PrimaryArtist(tracks: input.tracks), prefs = input.preferences
        var artistOf: [UUID: String] = [:]
        for t in input.tracks { artistOf[t.id] = PrimaryArtist.key(resolver.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "") }
        let usable = input.tracks.filter { !$0.disliked && !$0.broken && input.available.contains($0.id) && !prefs.excludedTrackIds.contains($0.id) && !prefs.excludedArtistKeys.contains(artistOf[$0.id] ?? "") }
        guard !usable.isEmpty else { return [:] }

        // listening by season and at night
        var seasons: [UUID: [Season: Double]] = [:], night: [UUID: Double] = [:], heard: [UUID: Double] = [:]
        for r in input.history where r.genuine && r.loopPass == 0 {
            guard let id = r.localTrackId else { continue }
            let local = r.startedAt / 1000 + Int64(r.utcOffsetSeconds), hour = ((local % 86_400) + 86_400) % 86_400 / 3600
            heard[id, default: 0] += 1
            if hour >= 22 || hour < 5 { night[id, default: 0] += 1 }
            seasons[id, default: [:]][Season(month: LocalDate(epochDay: Int((Double(local) / 86_400).rounded(.down))).month), default: 0] += 1
        }
        var feels: [UUID: Feel] = [:]
        for t in usable { feels[t.id] = feel(t, bpm: input.tempo[t.id], genre: t.genre ?? input.artistGenres[artistOf[t.id] ?? ""]?.first) }
        let day = Int(input.calendar.startOfDay(for: input.now).timeIntervalSince1970 / 86_400)

        func pick(_ id: String, _ score: (Track) -> Double?, minimum: Int = minimum, change: Double = 0.35) -> [UUID] {
            let turn = prefs.states[id]?.refreshCount ?? 0
            // chance that stays with a song for a week, renewed on a weekday of its own
            func chance(_ t: Track) -> Double {
                let h = MixCoverArt.hash(id + t.id.uuidString), week = (day + Int(h % 7)) / 7 + turn * 53
                return Double(MixCoverArt.hash("\(h)\(week)") % 10_000) / 10_000
            }
            let ranked = usable.compactMap { t in score(t).map { (t, $0 + change * chance(t)) } }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id.uuidString < $1.0.id.uuidString }
            var out: [Track] = []
            for most in [3, 6] where out.count < minimum || most == 3 {
                var n: [String: Int] = [:]; out = []
                for (t, _) in ranked where out.count < size {
                    let a = artistOf[t.id] ?? ""
                    if n[a, default: 0] < most { out.append(t); n[a, default: 0] += 1 }
                }
            }
            return out.count >= minimum ? apart(out, artistOf).map(\.id) : []
        }

        var out: [String: [UUID]] = [:]
        func add(_ m: SeemlessMix, _ ids: [UUID]) { if !ids.isEmpty { out[m.rawValue] = ids } }
        add(.favorites, pick("favorites", { $0.favorite ? 0 : nil }, minimum: 5, change: 1))
        add(.chill, pick("chill") { t in feels[t.id]?.calm.flatMap { $0 >= 0.6 ? $0 : nil } })
        add(.energy, pick("energy") { t in feels[t.id]?.calm.flatMap { $0 <= 0.35 ? 1 - $0 : nil } })
        let nowMs = input.now.timeIntervalSince1970, year = input.calendar.component(.year, from: input.now)
        add(.newMusic, pick("newMusic", { t in
            let age = (nowMs - t.addedAt.timeIntervalSince1970) / 86_400, fresh = t.year.map { $0 >= year } ?? false
            guard age <= 45 || (fresh && age <= 200) else { return nil }
            return 1 - max(0, age) / 200 + (fresh ? 0.3 : 0)
        }, minimum: 5, change: 0.2))
        add(.lateNight, pick("lateNight") { t in
            let share = heard[t.id].map { (night[t.id] ?? 0) / $0 } ?? 0, calm = feels[t.id]?.calm ?? 0.4
            let s = 0.7 * share * min((night[t.id] ?? 0) / 2, 1) + 0.5 * calm
            return s >= 0.42 ? s : nil
        })

        // a song belongs most to the season it fits better than the others
        func own(_ t: Track) -> [Season: Double] {
            let f = feels[t.id]!, calm = f.calm ?? 0.5, minor = f.minor.map { $0 ? 1.0 : 0 } ?? 0.5
            func family(_ s: [String]) -> Double { f.family.map { s.contains($0) ? 1 : 0 } ?? 0.3 }
            func near(_ x: Double, _ c: Double) -> Double { max(0, 1 - abs(x - c) / 0.4) }
            var v: [Season: Double] = [
                .winter: 0.4 * near(calm, 0.85) + 0.3 * minor + 0.2 * family(["classical", "atmospheric", "soul"]),
                .spring: 0.4 * near(calm, 0.55) + 0.3 * (1 - minor) + 0.2 * family(["folk", "pop", "classical"]),
                .summer: 0.4 * near(calm, 0.15) + 0.3 * (1 - minor) + 0.2 * family(["pop", "world", "electronic", "hiphop"]),
                .fall: 0.4 * near(calm, 0.6) + 0.3 * minor + 0.2 * family(["soul", "folk", "rock"]),
            ]
            let all = seasons[t.id]?.values.reduce(0, +) ?? 0
            let words = Set(TextKey.fold(t.title).split { !$0.isLetter }.map(String.init))
            for s in Season.allCases {
                if all > 0 { v[s]! += 0.5 * (seasons[t.id]?[s] ?? 0) / all * min(all / 3, 1) }
                if !words.isDisjoint(with: s.words) { v[s]! += 0.6 }
            }
            return v
        }
        // without genre, tempo, loudness or listening there is nothing to tell a season by
        let known = usable.filter { feels[$0.id]?.calm != nil || seasons[$0.id] != nil }
        let values = Dictionary(uniqueKeysWithValues: known.map { ($0.id, own($0)) })
        for s in Season.allCases {
            add(SeemlessMix(rawValue: s.rawValue)!, pick(s.rawValue, { t in
                guard let v = values[t.id] else { return nil }
                let others = Season.allCases.filter { $0 != s }.map { v[$0]! }
                // the best or second-best season of a song
                return others.filter { $0 > v[s]! }.count <= 1 ? v[s]! + 0.5 * (v[s]! - others.reduce(0, +) / 3) : nil
            }, change: 0.2))
        }
        return out
    }

    /// The same songs, no artist twice in a row where it can be helped.
    static func apart(_ l: [Track], _ artistOf: [UUID: String]) -> [Track] {
        var left = l, out: [Track] = []
        while !left.isEmpty {
            let last = out.last.map { artistOf[$0.id] ?? "" }
            out.append(left.remove(at: left.firstIndex { artistOf[$0.id] ?? "" != last } ?? 0))
        }
        return out
    }
}

/// Which mixes are on show. One that is not opened on three days on which the app was used is put away for two weeks,
/// and another takes its place.
public struct MixShelf: Codable, Equatable, Sendable {
    /// Songs of the mixes, by id, as they were last made.
    public var songs: [String: [UUID]] = [:]
    /// The day they were made.
    public var madeOn = 0
    /// The Rotations beside the first one, by mix id.
    public var rotations: [String: RotationState] = [:]
    var shown: [String] = []
    /// Days with the app on which a mix on show was not opened, since it last was.
    var missed: [String: Int] = [:]
    var countedOn = 0
    var restingUntil: [String: Int] = [:]
    public static let size = 10, patience = 3, rest = 14
    /// The last day that was counted; 0 before the first.
    public var lastDay: Int { countedOn }
    public init() {}

    enum CodingKeys: String, CodingKey { case songs, madeOn, rotations, shown, missed, countedOn, restingUntil }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        songs = (try? c.decode([String: [UUID]].self, forKey: .songs)) ?? [:]
        madeOn = (try? c.decode(Int.self, forKey: .madeOn)) ?? 0
        rotations = (try? c.decode([String: RotationState].self, forKey: .rotations)) ?? [:]
        shown = (try? c.decode([String].self, forKey: .shown)) ?? []
        missed = (try? c.decode([String: Int].self, forKey: .missed)) ?? [:]
        countedOn = (try? c.decode(Int.self, forKey: .countedOn)) ?? 0
        restingUntil = (try? c.decode([String: Int].self, forKey: .restingUntil)) ?? [:]
    }

    /// The order in which mixes get a place: the season that is now early, the other seasons last.
    public static func order(rotations: [String], others: [String], season: SeemlessMix.Season) -> [String] {
        let first = [SeemlessMix.rotation, "favorites", season.rawValue, "chill", "newMusic"]
        let more = rotations.filter { $0 != SeemlessMix.rotation }, moods = ["energy", "lateNight"]
        // in turn, so that no kind crowds out the others
        var mixed: [String] = []
        for i in 0..<max(more.count, others.count, moods.count) { for l in [more, others, moods] where i < l.count { mixed.append(l[i]) } }
        return first + mixed + SeemlessMix.Season.allCases.map(\.rawValue).filter { $0 != season.rawValue }
    }

    /// The mixes to show, of those there are (`order`, best first). `keep`: always shown (saved as a playlist).
    public mutating func show(_ order: [String], keep: Set<String> = [], day: Int) -> [String] {
        let there = Set(order)
        shown.removeAll { !there.contains($0) }
        if countedOn == 0 { countedOn = day }
        if day != countedOn {
            for id in shown { missed[id, default: 0] += 1 }
            countedOn = day
        }
        for id in shown where missed[id, default: 0] >= Self.patience && id != SeemlessMix.rotation && !keep.contains(id) {
            restingUntil[id] = day + Self.rest; missed[id] = nil
        }
        restingUntil = restingUntil.filter { $0.value > day && !keep.contains($0.key) }
        shown.removeAll { restingUntil[$0] != nil }
        for id in order where !shown.contains(id) && restingUntil[id] == nil && (shown.count < Self.size || keep.contains(id) || id == SeemlessMix.rotation) { shown.append(id) }
        // those that are opened stay in front of new ones only by the fixed order: nothing jumps about
        shown = order.filter(Set(shown).contains)
        return shown
    }
    /// Those put away, the latest first.
    public func resting(_ order: [String]) -> [String] { order.filter { restingUntil[$0] != nil }.sorted { restingUntil[$0]! > restingUntil[$1]! } }
    public mutating func opened(_ id: String) { missed[id] = nil; bringBack(id) }
    public mutating func bringBack(_ id: String) {
        guard restingUntil.removeValue(forKey: id) != nil else { return }
        if !shown.contains(id) { shown.append(id) }
    }
}

/// A playlist that is a saved mix: it takes over the mix's songs whenever the mix changes.
public struct MixLink: Codable, Equatable, Sendable {
    public var id: String
    /// The songs the mix gave last. What else is in the playlist was added by the user, and what is missing they took out.
    public var given: [UUID]
    public var removed: Set<UUID> = []
    public init(id: String, given: [UUID]) { self.id = id; self.given = given }
}

public extension Playlist {
    /// Takes over the mix as it is now. Songs the user added stay (at the end), songs they removed stay away.
    /// Returns false when nothing changes. A mix that is empty for the moment leaves the playlist as it is.
    mutating func update(from songs: [UUID]) -> Bool {
        guard var link = mix, !songs.isEmpty else { return false }
        let here = Set(trackIds), before = Set(link.given)
        link.removed.formUnion(before.subtracting(here))
        let new = songs.filter { !link.removed.contains($0) }, set = Set(new)
        let own = trackIds.filter { !before.contains($0) && !set.contains($0) }
        // what was given is what is in the playlist now
        link.given = new
        guard new + own != trackIds || link.removed != mix?.removed || Set(link.given) != before else { return false }
        mix = link; trackIds = new + own
        return true
    }
}
