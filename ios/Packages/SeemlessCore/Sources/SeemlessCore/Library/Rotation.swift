import Foundation

/// What Rotation remembers between updates (stored in the library, in backups and in sync).
public struct RotationState: Codable, Equatable, Sendable {
    /// The songs now in Rotation, in order.
    public var trackIds: [UUID] = []
    /// The day each song came in (epoch day), so that no song stays for ever.
    public var enteredOn: [UUID: Int] = [:]
    /// Songs that left after a long stay, and the day from which they may come back.
    public var restingUntil: [UUID: Int] = [:]
    public var updatedAt: Date?
    /// Genuine listens in the history at the last update.
    public var listensSeen: Int = 0
    /// Songs the user took out of Rotation.
    public var excludedTrackIds: Set<UUID> = []
    /// The genre Rotation keeps to now (a `Genre.id`); nil while the library has no genres to go by.
    public var direction: String?
    /// The user picked the genre; it stays until they pick another or go back to automatic.
    public var directionChosen = false
    /// Songs of the library that fit the direction, at the last update.
    public var fitting = 0
    /// The rules the songs were chosen with. An older Rotation is made anew.
    public var rules = Rotation.rules
    /// Songs of the catalogue in Rotation that are not in the library, each with its place among the others.
    public var missing: [MissingSong] = []
    /// Every song that was missing in Rotation, until the user takes it off the list.
    public var wanted: [WantedSong] = []
    /// Catalogue songs the user does not want to see in Rotation (`CatalogueItem.id`).
    public var refused: Set<String> = []
    public init() {}

    enum CodingKeys: String, CodingKey { case trackIds, enteredOn, restingUntil, updatedAt, listensSeen, excludedTrackIds, direction, directionChosen, fitting, rules, missing, wanted, refused }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        trackIds = (try? c.decode([UUID].self, forKey: .trackIds)) ?? []
        enteredOn = Self.days(try? c.decode([String: Int].self, forKey: .enteredOn))
        restingUntil = Self.days(try? c.decode([String: Int].self, forKey: .restingUntil))
        updatedAt = try? c.decode(Date.self, forKey: .updatedAt)
        listensSeen = (try? c.decode(Int.self, forKey: .listensSeen)) ?? 0
        excludedTrackIds = (try? c.decode(Set<UUID>.self, forKey: .excludedTrackIds)) ?? []
        direction = try? c.decode(String.self, forKey: .direction)
        directionChosen = (try? c.decode(Bool.self, forKey: .directionChosen)) ?? false
        fitting = (try? c.decode(Int.self, forKey: .fitting)) ?? 0
        rules = (try? c.decode(Int.self, forKey: .rules)) ?? 1
        missing = (try? c.decode([MissingSong].self, forKey: .missing)) ?? []
        wanted = (try? c.decode([WantedSong].self, forKey: .wanted)) ?? []
        refused = (try? c.decode(Set<String>.self, forKey: .refused)) ?? []
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(trackIds, forKey: .trackIds)
        try c.encode(Dictionary(uniqueKeysWithValues: enteredOn.map { ($0.key.uuidString, $0.value) }), forKey: .enteredOn)
        try c.encode(Dictionary(uniqueKeysWithValues: restingUntil.map { ($0.key.uuidString, $0.value) }), forKey: .restingUntil)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encode(listensSeen, forKey: .listensSeen)
        try c.encode(excludedTrackIds.sorted { $0.uuidString < $1.uuidString }, forKey: .excludedTrackIds)
        try c.encodeIfPresent(direction, forKey: .direction)
        try c.encode(directionChosen, forKey: .directionChosen)
        try c.encode(fitting, forKey: .fitting)
        try c.encode(rules, forKey: .rules)
        if !missing.isEmpty { try c.encode(missing, forKey: .missing) }
        if !wanted.isEmpty { try c.encode(wanted, forKey: .wanted) }
        if !refused.isEmpty { try c.encode(refused.sorted(), forKey: .refused) }
    }
    private static func days(_ m: [String: Int]?) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: (m ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }
}

/// A song of the catalogue in Rotation that the user does not have.
public struct MissingSong: Codable, Equatable, Sendable, Identifiable {
    public var item: CatalogueItem
    /// Measured from the catalogue's 30-second preview; nil when it could not be.
    public var bpm: Double?
    public var reason: String
    public var enteredOn: Int
    /// How many songs of the library come before it.
    public var after: Int
    public var id: String { item.id }
    public init(item: CatalogueItem, bpm: Double?, reason: String, enteredOn: Int, after: Int) {
        self.item = item; self.bpm = bpm; self.reason = reason; self.enteredOn = enteredOn; self.after = after
    }
}

/// A missing song that is kept track of: still to get, or in the library by now.
public struct WantedSong: Codable, Equatable, Sendable, Identifiable {
    public var item: CatalogueItem
    public var addedOn: Int
    /// The day it was first seen in the library.
    public var foundOn: Int?
    public var id: String { item.id }
    public init(item: CatalogueItem, addedOn: Int, foundOn: Int? = nil) { self.item = item; self.addedOn = addedOn; self.foundOn = foundOn }
}

/// Rotation: songs that go with what the user is listening to, from the library and, about half, from the
/// catalogue. A song is judged by three things and nothing else:
///
/// - its **artist**: one the user listens to now, or one named as similar to them,
/// - its **genre**: the direction's genre or a close neighbour (a condition, see below),
/// - its **tempo**: how near it is to the tempos the user listens to now (double and half time are the same).
///
/// How often the song itself was played, skipped or whether it is a favourite does not count, for or against.
/// Recent listening only says which artists, genre and tempos to look near.
///
/// Nothing is random: the same library, history and day give the same songs. It is updated when there is
/// something new to go by (see `isDue`), and an update replaces about a third of the songs.
///
/// Rotation keeps to one genre and those closely related to it (`GenreTaxonomy`): a song of another genre is
/// never used to fill a gap. The direction changes only when the user picks one, when it has too few songs
/// left, or when recent listening is clearly elsewhere.
public enum Rotation {
    /// 2: with a genre direction. 3: only artist, genre and tempo; with songs of the catalogue.
    public static let rules = 3
    public static let name = "Rotation"
    public static let size = 40
    /// So many of them at most are not in the library.
    public static let missingSize = 20
    /// Fewer songs than this are not worth a playlist of their own.
    public static let minimum = 5
    static let longestStay = 21, rest = 14
    static let dayMs: Int64 = 86_400_000
    static let artistWeight = 0.4, genreWeight = 0.35, tempoWeight = 0.25

    /// A song of the catalogue that may take part.
    public struct Candidate: Equatable, Sendable {
        public var item: CatalogueItem
        public var bpm: Double?
        public init(item: CatalogueItem, bpm: Double? = nil) { self.item = item; self.bpm = bpm }
    }

    public struct Input: Sendable {
        public var tracks: [Track]
        public var history: [ListenRecord]
        public var preferences: ForYouPreferences
        /// Songs whose audio is on this iPhone.
        public var available: Set<UUID>
        /// Genres of artists from downloaded artist information, by `PrimaryArtist.key`.
        public var artistGenres: [String: [String]]
        /// Artists named as similar, by the artist's `PrimaryArtist.key` (keys as well).
        public var similar: [String: Set<String>]
        /// Beats per minute, where they have been measured.
        public var tempo: [UUID: Double]
        public var catalogue: [Candidate]
        /// Only songs with a measured tempo in here (a fast or slow Rotation).
        public var tempoRange: ClosedRange<Double>?
        public var now: Date
        public var today: LocalDate
        public init(tracks: [Track], history: [ListenRecord], preferences: ForYouPreferences = .init(), available: Set<UUID>, artistGenres: [String: [String]] = [:],
                    similar: [String: Set<String>] = [:], tempo: [UUID: Double] = [:], catalogue: [Candidate] = [], now: Date = Date(), today: LocalDate = .today()) {
            self.tracks = tracks; self.history = history; self.preferences = preferences
            self.available = available; self.artistGenres = artistGenres; self.similar = similar; self.tempo = tempo; self.catalogue = catalogue
            self.now = now; self.today = today
        }
    }

    /// Whether listening has moved on enough for an update: at the first look, after 5 more genuine
    /// listens on a new day, after 25 more on the same day, or after a week.
    public static func isDue(_ s: RotationState, listens: Int, now: Date, calendar: Calendar = .current) -> Bool {
        guard let last = s.updatedAt, !(s.trackIds.isEmpty && s.missing.isEmpty), s.rules == rules else { return true }
        let new = abs(listens - s.listensSeen)
        if new >= 25 { return true }
        if now.timeIntervalSince(last) >= 7 * 86_400 { return true }
        return new >= 5 && !calendar.isDate(last, inSameDayAs: now)
    }

    /// The songs that may be shown now: those removed, missing, disliked or excluded since the last update are left out at once.
    public static func current(_ s: RotationState, tracks: (UUID) -> Track?, preferences: ForYouPreferences, artistKey: (Track) -> String) -> [Track] {
        s.trackIds.compactMap(tracks).filter {
            !$0.disliked && !$0.broken && !s.excludedTrackIds.contains($0.id) && !preferences.excludedTrackIds.contains($0.id) && !preferences.excludedArtistKeys.contains(artistKey($0))
        }
    }

    /// Rotation as it is shown: songs of the library and, between them, those that are missing. A missing song
    /// that has come into the library since the last update takes its place as a song that plays.
    public enum Entry: Equatable, Sendable, Identifiable {
        case song(Track), missing(MissingSong)
        public var id: String { switch self { case .song(let t): return t.id.uuidString; case .missing(let m): return m.id } }
    }
    public static func entries(_ s: RotationState, songs: [Track], find: (CatalogueItem) -> Track?) -> [Entry] {
        // counted in the stored order, so that a song taken out since does not move the others
        var place: [UUID: Int] = [:]
        for (i, id) in s.trackIds.enumerated() { place[id] = i }
        var rest = s.missing.filter { !s.refused.contains($0.id) }.sorted { $0.after < $1.after }[...]
        var out: [Entry] = [], seen = Set(songs.map(\.id))
        func add(_ m: MissingSong) {
            guard let t = find(m.item) else { out.append(.missing(m)); return }
            if !t.disliked, !t.broken, seen.insert(t.id).inserted { out.append(.song(t)) }
        }
        for t in songs {
            while let m = rest.first, m.after <= place[t.id] ?? 0 { add(m); rest = rest.dropFirst() }
            out.append(.song(t))
        }
        rest.forEach(add)
        return out
    }

    /// 1 for the same tempo, 0.5 about 6 % apart, near 0 from 12 %. Double and half time count as the same.
    public static func tempoFit(_ a: Double, _ b: Double) -> Double {
        guard a > 0, b > 0 else { return 0 }
        var d = log2(a / b); d -= d.rounded()
        return exp(-pow(d / 0.1, 2))
    }

    /// What to look near: the artists and tempos of the last weeks' listening.
    struct Taste {
        /// By artist key, 1 for the one heard most.
        var artists: [String: Double] = [:]
        /// Artists similar to those, with the strongest of them.
        var close: [String: (weight: Double, to: String)] = [:]
        var tempos: [(bpm: Double, weight: Double)] = []

        init(_ input: Input, usable: Set<UUID>, artistOf: [UUID: String], nowMs: Int64) {
            var heard: [UUID: Double] = [:]
            for r in input.history where r.genuine && r.loopPass == 0 {
                guard let id = r.localTrackId, usable.contains(id) else { continue }
                heard[id, default: 0] += pow(0.5, max(0, Double(nowMs - r.startedAt) / Double(dayMs)) / 14)
            }
            // without a history: what was ever played
            if heard.isEmpty { for t in input.tracks where usable.contains(t.id) && t.playCount > 0 { heard[t.id] = 1 } }
            // one song on repeat says no more about taste than a few listens do
            let by = Dictionary(grouping: heard.filter { !(artistOf[$0.key] ?? "").isEmpty }, by: { artistOf[$0.key]! }).mapValues { $0.map { min($0.value, 3) }.sorted().reduce(0, +) }
            let most = by.values.max() ?? 1
            artists = by.filter { $0.value > 0.02 * most }.mapValues { 0.6 + 0.4 * $0 / most }
            for (a, w) in artists.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) {
                for s in input.similar[a] ?? [] where artists[s] == nil && close[s] == nil { close[s] = (w, a) }
            }
            tempos = heard.compactMap { id, w in input.tempo[id].flatMap { $0 > 0 ? ($0, min(w, 3)) : nil } }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        }
        /// How near an artist is; nil: neither heard nor similar to one who is.
        func artist(_ k: String) -> Double? { close[k]?.weight ?? artists[k].map { $0 * 0.9 } }
        /// The share of listening near this tempo, 1 where most of it is.
        func tempo(_ b: Double?) -> Double? {
            guard let b, b > 0, !tempos.isEmpty else { return nil }
            func density(_ x: Double) -> Double { tempos.reduce(0) { $0 + $1.weight * tempoFit(x, $1.bpm) } }
            let peak = tempos.map { density($0.bpm) }.max() ?? 0
            return peak > 0 ? min(1, density(b) / peak) : nil
        }
    }

    /// The three things a song is judged by, 0…1. What is not known counts as middling, never as a match.
    static func score(artist: Double?, genre: Double?, tempo: Double?) -> Double {
        artistWeight * (artist ?? 0) + genreWeight * (genre ?? 0.5) + tempoWeight * (tempo ?? 0.4)
    }

    public static func update(_ state: RotationState, _ input: Input) -> RotationState {
        let nowMs = Int64(input.now.timeIntervalSince1970 * 1000), day = input.today.epochDay
        let resolver = PrimaryArtist(tracks: input.tracks)
        var artistOf: [UUID: String] = [:], albumOf: [UUID: String] = [:], nameOf: [String: String] = [:]
        for t in input.tracks {
            let n = resolver.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "", k = PrimaryArtist.key(n)
            artistOf[t.id] = k; if nameOf[k] == nil { nameOf[k] = n }
            albumOf[t.id] = TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString
        }
        let prefs = input.preferences
        let usable = input.tracks.filter {
            !$0.disliked && !$0.broken && input.available.contains($0.id) && !state.excludedTrackIds.contains($0.id)
                && !prefs.excludedTrackIds.contains($0.id) && !prefs.excludedArtistKeys.contains(artistOf[$0.id] ?? "")
        }
        let ids = Set(usable.map(\.id)), listens = input.history.reduce(0) { $0 + ($1.genuine ? 1 : 0) }
        let genres = LibraryGenres(tracks: input.tracks, artistOf: artistOf, albumOf: albumOf, artistGenres: input.artistGenres)
        let direction = Self.direction(state, usable: usable, genres: genres, history: input.history, nowMs: nowMs)

        // the artists and tempos to look near: of the direction's songs only
        func fit(_ p: GenreProfile?) -> Double? {
            guard let direction else { return nil }
            guard let f = p?.fit(direction), f.relation != .unrelated else { return nil }
            return f.score
        }
        let related = direction == nil ? usable : usable.filter { fit(genres[$0.id]) != nil }
        let taste = Taste(input, usable: Set(related.map(\.id)), artistOf: artistOf, nowMs: nowMs)
        func inRange(_ bpm: Double?) -> Bool { input.tempoRange.map { r in bpm.map(r.contains) ?? false } ?? true }
        // within a range every tempo is as good as the others
        func tempo(_ bpm: Double?) -> Double? { input.tempoRange == nil ? taste.tempo(bpm) : 1 }
        let coherent = related.filter { inRange(input.tempo[$0.id]) }

        var scores: [UUID: Double] = [:]
        for t in coherent {
            let a = taste.artist(artistOf[t.id] ?? "")
            // without a genre to go by, only artists tell what belongs
            if direction == nil && a == nil { continue }
            scores[t.id] = score(artist: a, genre: fit(genres[t.id]), tempo: tempo(input.tempo[t.id]))
        }
        if taste.artists.isEmpty && !state.directionChosen { scores = [:] }
        var resting = state.restingUntil.filter { $0.value > day && ids.contains($0.key) }
        for (id, since) in state.enteredOn where day - since >= longestStay && state.trackIds.contains(id) { resting[id] = day + rest }
        let ranked = coherent.filter { scores[$0.id] != nil && resting[$0.id] == nil }.sorted { a, b in
            let x = scores[a.id]!, y = scores[b.id]!
            return x != y ? x > y : a.id.uuidString < b.id.uuidString
        }

        // ---- songs that are not in the library, judged in the same way
        struct Found { let song: MissingSong; let score: Double; let artist: String; let album: String }
        let owned = OwnedSongs(input.tracks), before = Dictionary(state.missing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var offered: [String: Candidate] = [:]
        // those that are in Rotation stay possible when the catalogue cannot be asked
        for m in state.missing { offered[m.id] = Candidate(item: m.item, bpm: m.bpm) }
        for c in input.catalogue { offered[c.item.id] = Candidate(item: c.item, bpm: c.bpm ?? offered[c.item.id]?.bpm) }
        var found: [Found] = [], titles = Set<String>()
        for c in offered.values.sorted(by: { $0.item.id < $1.item.id }) where c.item.kind == .track && !scores.isEmpty {
            let i = c.item, lead = PrimaryArtist.withoutFeaturing(i.artist ?? ""), k = PrimaryArtist.key(lead)
            guard !k.isEmpty, !state.refused.contains(i.id), !prefs.excludedArtistKeys.contains(k), let a = taste.artist(k), inRange(c.bpm), owned.find(i) == nil else { continue }
            if let m = before[i.id], day - m.enteredOn >= longestStay { continue }
            let g = fit(GenreProfile(own: [i.genre].compactMap { $0 }, around: input.artistGenres[k] ?? []))
            if direction != nil && g == nil { continue }
            guard titles.insert(TextKey.track(lead, i.name)).inserted else { continue }
            let near = taste.close[k].map { nameOf[$0.to] ?? $0.to }
            found.append(Found(song: MissingSong(item: i, bpm: c.bpm, reason: near.map { "Similar to \($0)" } ?? "More by \(lead)", enteredOn: before[i.id]?.enteredOn ?? day, after: 0),
                               score: score(artist: a, genre: g, tempo: tempo(c.bpm)), artist: k, album: k + "|" + TextKey.fold(i.album ?? i.name)))
        }
        found.sort { $0.score != $1.score ? $0.score > $1.score : $0.song.id < $1.song.id }
        var artists: [String: Int] = [:], albums: [String: Int] = [:], absent: [Found] = []
        func takeMissing(_ l: [Found], upTo limit: Int) {
            for f in l where absent.count < limit && !absent.contains(where: { $0.song.id == f.song.id }) {
                guard artists[f.artist, default: 0] < 2, albums[f.album, default: 0] < 1 else { continue }
                artists[f.artist, default: 0] += 1; albums[f.album, default: 0] += 1
                absent.append(f)
            }
        }
        takeMissing(found.filter { before[$0.song.id] != nil }, upTo: missingSize * 2 / 3)
        takeMissing(found, upTo: missingSize)

        // ---- songs of the library, with at most 3 of an artist and 2 of an album (more only in a small library)
        let room = size - absent.count
        var chosen: [Track] = [], taken = Set<UUID>()
        func fill(_ list: [Track], upTo limit: Int, perArtist: Int, perAlbum: Int) {
            var artists: [String: Int] = [:], albums: [String: Int] = [:]
            for t in chosen { artists[artistOf[t.id] ?? "", default: 0] += 1; albums[albumOf[t.id] ?? "", default: 0] += 1 }
            for t in list where chosen.count < limit && !taken.contains(t.id) {
                let a = artistOf[t.id] ?? "", b = albumOf[t.id] ?? ""
                guard artists[a, default: 0] < perArtist, albums[b, default: 0] < perAlbum else { continue }
                artists[a, default: 0] += 1; albums[b, default: 0] += 1
                chosen.append(t); taken.insert(t.id)
            }
        }
        // two thirds stay, unless they are gone, resting or do not fit any more
        let was = Set(state.trackIds)
        fill(ranked.filter { was.contains($0.id) }, upTo: room * 2 / 3, perArtist: 3, perAlbum: 2)
        fill(ranked.filter { !was.contains($0.id) }, upTo: room, perArtist: 3, perAlbum: 2)
        fill(ranked, upTo: room, perArtist: 3, perAlbum: 2)
        if chosen.count < room / 2 { fill(ranked, upTo: room / 2, perArtist: 6, perAlbum: 4) }

        // ---- order: tempos flow into each other, and no artist comes twice in a row if avoidable
        struct Item { let track: Track?; let missing: Found?; let artist: String; let bpm: Double?; let score: Double; let id: String }
        var left = chosen.map { Item(track: $0, missing: nil, artist: artistOf[$0.id] ?? "", bpm: input.tempo[$0.id], score: scores[$0.id] ?? 0, id: $0.id.uuidString) }
        var others = absent.map { Item(track: nil, missing: $0, artist: $0.artist, bpm: $0.song.bpm, score: $0.score, id: $0.song.id) }
        let total = left.count + others.count, every = Double(total) / Double(max(others.count, 1))
        var order: [Item] = []
        while !(left.isEmpty && others.isEmpty) {
            // missing songs are spread evenly, after a first one that plays
            let wantMissing = !others.isEmpty && (left.isEmpty || Double(order.count) >= Double(order.reduce(0) { $0 + ($1.missing == nil ? 0 : 1) }) * every + 1)
            let pool = wantMissing ? others : left, last = order.last
            let share = Dictionary(grouping: pool, by: \.artist).mapValues(\.count)
            func next(_ i: Item) -> Double {
                // an artist with half of what is left has to come now, or would come twice in a row at the end
                var v = i.score + (share[i.artist, default: 0] * 2 >= pool.count ? 5 : 0)
                if let last {
                    if i.artist == last.artist { v -= 10 }
                    if let a = i.bpm, let b = last.bpm { v += 0.6 * tempoFit(a, b) } else { v += 0.2 }
                }
                return v
            }
            let n = pool.indices.max { a, b in let x = next(pool[a]), y = next(pool[b]); return x != y ? x < y : pool[a].id > pool[b].id }!
            order.append(pool[n])
            if wantMissing { others.remove(at: n) } else { left.remove(at: n) }
        }

        var out = state
        let enough = order.count >= minimum
        out.trackIds = enough ? order.compactMap { $0.track?.id } : []
        out.missing = []
        if enough {
            var n = 0
            for i in order { if let m = i.missing { var s = m.song; s.after = n; out.missing.append(s) } else { n += 1 } }
        }
        out.wanted = track(state.wanted, adding: out.missing, owned: owned, day: day)
        out.enteredOn = Dictionary(uniqueKeysWithValues: out.trackIds.map { ($0, state.enteredOn[$0] ?? day) })
        out.restingUntil = resting
        out.updatedAt = Date(timeIntervalSince1970: input.now.timeIntervalSince1970.rounded(.down))
        out.listensSeen = listens
        out.direction = direction?.id
        if direction == nil { out.directionChosen = false }
        out.fitting = direction == nil ? 0 : coherent.count
        out.rules = rules
        return out
    }

    // MARK: more Rotations

    /// The Rotations beside the first one: other genres of the library that do not go with it, and the first one's
    /// kind of music only fast or only slow. Each is chosen by the same rules and keeps its own songs. By mix id.
    public static func more(_ main: RotationState, _ states: [String: RotationState], _ given: Input, genres: Int = 3, force: Bool = false,
                            directions known: [(genre: Genre, songs: Int)]? = nil) -> [String: RotationState] {
        let listens = given.history.reduce(0) { $0 + ($1.genuine ? 1 : 0) }
        var out: [String: RotationState] = [:], good = 0
        func make(_ id: String, direction: String?, range: ClosedRange<Double>? = nil) {
            var s = states[id] ?? RotationState()
            // what the user took out of Rotation stays out of all of them
            let same = s.excludedTrackIds == main.excludedTrackIds && s.refused == main.refused && (direction == nil || s.direction == direction)
            s.excludedTrackIds = main.excludedTrackIds; s.refused = main.refused
            if direction != nil || !same { s.direction = direction; s.directionChosen = direction != nil }
            // one that could not be made is kept empty, and tried again on another day: not after every change
            let failed = s.trackIds.isEmpty && s.missing.isEmpty && s.rules == rules && s.updatedAt.map { Calendar.current.isDate($0, inSameDayAs: given.now) } ?? false
            if force || !same || (!failed && isDue(s, listens: listens, now: given.now)) {
                var i = given; i.tempoRange = range
                s = update(s, i)
                // missing songs are tracked in one list
                s.wanted = []
            }
            if s.trackIds.count + s.missing.count >= minimum { good += 1 }
            out[id] = s
        }
        var taken = [main.direction.flatMap(GenreTaxonomy.genre(id:))].compactMap { $0 }
        let all = (known ?? directions(tracks: given.tracks, artistGenres: given.artistGenres)).filter { $0.songs >= 8 }.map(\.genre)
        // those there were stay; an exact genre comes before a broad one
        let order = all.filter { g in states[SeemlessMix.genreRotation + g.id].map { !($0.trackIds.isEmpty && $0.missing.isEmpty) } ?? false } + all.filter { !$0.broad } + all.filter(\.broad)
        for g in order where good < genres && !taken.contains(where: { GenreTaxonomy.relation($0, g) != .unrelated }) {
            taken.append(g)
            make(SeemlessMix.genreRotation + g.id, direction: g.id)
        }
        make(SeemlessMix.fastRotation, direction: main.direction, range: 122...260)
        make(SeemlessMix.slowRotation, direction: main.direction, range: 40...98)
        return out
    }

    // MARK: missing songs

    /// The list of missing songs: new ones are added, and those that have come into the library are marked.
    public static func track(_ wanted: [WantedSong], adding missing: [MissingSong] = [], owned: OwnedSongs, day: Int) -> [WantedSong] {
        var out = wanted
        let known = Set(wanted.map(\.id))
        for m in missing where !known.contains(m.id) { out.append(WantedSong(item: m.item, addedOn: day)) }
        for i in out.indices {
            let here = owned.find(out[i].item) != nil
            if here, out[i].foundOn == nil { out[i].foundOn = day } else if !here { out[i].foundOn = nil }
        }
        // found long ago, or simply too many: the oldest go first
        out.removeAll { $0.foundOn.map { day - $0 > 60 } ?? false }
        return Array(out.suffix(400))
    }

    /// The artists whose popular songs are worth asking the catalogue for: similar ones first, then those heard most.
    /// In turn for each artist heard, so that nobody's neighbours crowd out the others'. Names are not unfolded
    /// here: the caller knows how the similar artists are written.
    public static func artistsToAsk(_ input: Input, state: RotationState, limit: Int = 14) -> (heard: [String], similar: [String]) {
        let resolver = PrimaryArtist(tracks: input.tracks)
        var artistOf: [UUID: String] = [:], albumOf: [UUID: String] = [:]
        for t in input.tracks {
            artistOf[t.id] = PrimaryArtist.key(resolver.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "")
            albumOf[t.id] = TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString
        }
        let genres = LibraryGenres(tracks: input.tracks, artistOf: artistOf, albumOf: albumOf, artistGenres: input.artistGenres)
        let nowMs = Int64(input.now.timeIntervalSince1970 * 1000)
        let d = direction(state, usable: input.tracks, genres: genres, history: input.history, nowMs: nowMs)
        let fits = input.tracks.filter { t in d.map { (genres[t.id]?.fit($0).relation ?? .unrelated) != .unrelated } ?? true }
        let taste = Taste(input, usable: Set(fits.map(\.id)), artistOf: artistOf, nowMs: nowMs)
        let heard = taste.artists.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        // a different part of the neighbourhood every day
        let turn = input.today.epochDay
        let lists = heard.map { a -> [String] in
            let l = taste.close.filter { $0.value.to == a }.map(\.key).sorted()
            return l.isEmpty ? [] : (0..<l.count).map { l[($0 + turn) % l.count] }
        }
        var near: [String] = []
        for i in 0..<(lists.map(\.count).max() ?? 0) { for l in lists where i < l.count && near.count < limit { near.append(l[i]) } }
        return (Array(heard.prefix(limit)), near)
    }

    // MARK: the genre direction

    /// What makes recent listening strong enough to turn an automatic direction: enough listens in the last
    /// two weeks, most of them elsewhere, and at least twice as many as for the present direction.
    static let turnListens = 12, turnShare = 0.6

    static func direction(_ state: RotationState, usable: [Track], genres: LibraryGenres, history: [ListenRecord], nowMs: Int64) -> Genre? {
        var present: [String: Genre] = [:], count: [String: Int] = [:]
        for t in usable { if let g = genres[t.id]?.primary { present[g.id] = g; count[g.id, default: 0] += 1 } }
        guard !present.isEmpty else { return nil }
        func songs(_ g: Genre) -> Int { usable.reduce(0) { $0 + ((genres[$1.id]?.fit(g).relation ?? .unrelated) != .unrelated ? 1 : 0) } }

        let now = state.direction.flatMap(GenreTaxonomy.genre(id:))
        // the user's choice stays, however few songs it has (the page says so)
        if state.directionChosen, let now { return now }

        // listening by genre: recent listens, and more quietly what was played at all
        let ids = Set(usable.map(\.id))
        var recent: [String: Double] = [:], base: [String: Double] = [:], listens = 0.0
        for r in history {
            guard r.genuine, r.loopPass == 0, let id = r.localTrackId, ids.contains(id), let g = genres[id]?.primary else { continue }
            let age = max(0, Double(nowMs - r.startedAt) / Double(dayMs))
            base[g.id, default: 0] += pow(0.5, age / 30)
            if age <= 14 { recent[g.id, default: 0] += 1; listens += 1 }
        }
        for t in usable { if let g = genres[t.id]?.primary { base[g.id, default: 0] += 0.03 * Double(min(t.playCount, 50)) + 0.001 } }
        /// A genre with the listening of its neighbours counted at half.
        func pull(_ g: Genre, _ w: [String: Double]) -> Double {
            w.reduce(0) { s, e in present[e.key].map { s + e.value * ($0 == g ? 1 : 0.5 * GenreTaxonomy.compatibility($0, g)) } ?? s }
        }
        func share(_ g: Genre) -> Double { listens == 0 ? 0 : recent.reduce(0) { s, e in s + (present[e.key].map { GenreTaxonomy.relation($0, g) != .unrelated } == true ? e.value : 0) } / listens }
        func best(_ w: [String: Double]) -> Genre? {
            let able = present.values.filter { songs($0) >= minimum }
            // an exact genre before a broad one, unless the broad one is clearly ahead
            func value(_ g: Genre) -> Double { pull(g, w) * (g.broad ? 0.7 : 1) }
            return able.map { ($0, value($0)) }.max { $0.1 != $1.1 ? $0.1 < $1.1 : (count[$0.0.id]!, $1.0.id) < (count[$1.0.id]!, $0.0.id) }?.0
        }
        if let now, songs(now) >= minimum {
            guard listens >= Double(turnListens), let other = best(recent), GenreTaxonomy.relation(other, now) == .unrelated,
                  share(other) >= turnShare, share(other) >= 2 * share(now) else { return now }
            return other
        }
        return best(base) ?? present.values.max { (count[$0.id]!, $1.id) < (count[$1.id]!, $0.id) }
    }

    /// The genres of the library Rotation can keep to, those with the most fitting songs first.
    public static func directions(tracks: [Track], artistGenres: [String: [String]] = [:]) -> [(genre: Genre, songs: Int)] {
        let resolver = PrimaryArtist(tracks: tracks)
        var artistOf: [UUID: String] = [:], albumOf: [UUID: String] = [:]
        for t in tracks {
            artistOf[t.id] = PrimaryArtist.key(resolver.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "")
            albumOf[t.id] = TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString
        }
        let g = LibraryGenres(tracks: tracks, artistOf: artistOf, albumOf: albumOf, artistGenres: artistGenres)
        // songs of one kind of music are judged once, not one by one for every genre
        var kinds: [String: (profile: GenreProfile, songs: Int)] = [:]
        for t in tracks { if let p = g[t.id] { kinds[p.mark, default: (p, 0)].songs += 1 } }
        let present = Set(kinds.values.map(\.profile.primary))
        return present.map { d in (d, kinds.values.reduce(0) { $0 + ($1.profile.fit(d).relation != .unrelated ? $1.songs : 0) }) }
            .filter { $0.1 >= minimum }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
    }

    /// Why Rotation is short, in words for its page; nil when it is full or has no direction.
    public static func explanation(_ s: RotationState) -> String? {
        guard let g = s.direction.flatMap(GenreTaxonomy.genre(id:)), s.trackIds.count + s.missing.count < size * 3 / 4 else { return nil }
        if s.fitting < minimum { return "Your library has too few songs close to \(g.name) for a Rotation. Choose another genre, or add more music like it." }
        // enough of them, but by the same few artists
        if s.fitting > s.trackIds.count * 3 / 2 { return "\(s.fitting) songs in your library fit \(g.name), many by the same artists. Rotation takes only a few of each." }
        return "\(s.fitting) \(s.fitting == 1 ? "song" : "songs") in your library fit \(g.name). Rotation stays short rather than adding other genres."
    }
}
