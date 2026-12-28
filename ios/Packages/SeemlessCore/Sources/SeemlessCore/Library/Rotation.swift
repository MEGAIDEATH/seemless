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
    public init() {}

    enum CodingKeys: String, CodingKey { case trackIds, enteredOn, restingUntil, updatedAt, listensSeen, excludedTrackIds, direction, directionChosen, fitting, rules }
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
    }
    private static func days(_ m: [String: Int]?) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: (m ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }
}

/// Rotation: one playlist that follows what the user is listening to, computed on the device from the
/// library and the recorded listens. Nothing is random: the same library, history and day give the same
/// songs. It is updated when there is something new to go by (see `isDue`), and an update replaces at
/// most a third of the songs, so it changes over the days instead of at every look.
///
/// Rotation keeps to one genre and those closely related to it (`GenreTaxonomy`). This is a condition for
/// taking part, not a bonus: a song of another genre is never used to fill a gap. The direction changes only
/// when the user picks one, when it has too few songs left, or when recent listening is clearly elsewhere.
public enum Rotation {
    /// 2: with a genre direction.
    public static let rules = 2
    public static let name = "Rotation"
    public static let size = 40
    /// Fewer songs than this are not worth a playlist of their own.
    public static let minimum = 5
    static let longestStay = 21, rest = 14
    static let dayMs: Int64 = 86_400_000

    public struct Input: Sendable {
        public var tracks: [Track]
        public var history: [ListenRecord]
        public var preferences: ForYouPreferences
        /// `PrimaryArtist.key` of the artists the user follows.
        public var followedArtistKeys: Set<String>
        /// Songs whose audio is on this iPhone.
        public var available: Set<UUID>
        /// Genres of artists from downloaded artist information, by `PrimaryArtist.key`.
        public var artistGenres: [String: [String]]
        public var now: Date
        public var today: LocalDate
        public init(tracks: [Track], history: [ListenRecord], preferences: ForYouPreferences = .init(), followedArtistKeys: Set<String> = [],
                    available: Set<UUID>, artistGenres: [String: [String]] = [:], now: Date = Date(), today: LocalDate = .today()) {
            self.tracks = tracks; self.history = history; self.preferences = preferences; self.followedArtistKeys = followedArtistKeys
            self.available = available; self.artistGenres = artistGenres; self.now = now; self.today = today
        }
    }

    /// Whether listening has moved on enough for an update: at the first look, after 5 more genuine
    /// listens on a new day, after 25 more on the same day, or after a week.
    public static func isDue(_ s: RotationState, listens: Int, now: Date, calendar: Calendar = .current) -> Bool {
        guard let last = s.updatedAt, !s.trackIds.isEmpty, s.rules == rules else { return true }
        let new = abs(listens - s.listensSeen)
        if new >= 25 { return true }
        if now.timeIntervalSince(last) >= 7 * 86_400 { return true }
        return new >= 5 && !calendar.isDate(last, inSameDayAs: now)
    }

    /// The songs that may be shown now: those removed, missing, disliked or excluded since the last update are left out at once.
    public static func current(_ s: RotationState, tracks: (UUID) -> Track?, preferences: ForYouPreferences, artistKey: (Track) -> String) -> [Track] {
        s.trackIds.compactMap(tracks).filter {
            !$0.disliked && !s.excludedTrackIds.contains($0.id) && !preferences.excludedTrackIds.contains($0.id) && !preferences.excludedArtistKeys.contains(artistKey($0))
        }
    }

    struct Facts { var recent = 0.0, plays = 0, completed = 0, skips = 0.0, minutes30 = 0.0, last: Int64 = 0, rediscovered = false }

    public static func update(_ state: RotationState, _ input: Input) -> RotationState {
        let nowMs = Int64(input.now.timeIntervalSince1970 * 1000), day = input.today.epochDay
        let resolver = PrimaryArtist(tracks: input.tracks)
        var artistOf: [UUID: String] = [:], albumOf: [UUID: String] = [:]
        for t in input.tracks {
            artistOf[t.id] = PrimaryArtist.key(resolver.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "")
            albumOf[t.id] = TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString
        }
        let prefs = input.preferences
        let usable = input.tracks.filter {
            !$0.disliked && input.available.contains($0.id) && !state.excludedTrackIds.contains($0.id)
                && !prefs.excludedTrackIds.contains($0.id) && !prefs.excludedArtistKeys.contains(artistOf[$0.id] ?? "")
        }
        let ids = Set(usable.map(\.id))

        // what was heard, newest listens counting most
        var facts: [UUID: Facts] = [:], artistMinutes: [String: Double] = [:], listens = 0
        for r in input.history.sorted(by: { $0.startedAt < $1.startedAt }) {
            if r.genuine { listens += 1 }
            guard let id = r.localTrackId, ids.contains(id) else { continue }
            let age = max(0, Double(nowMs - r.startedAt) / Double(dayMs))
            var f = facts[id] ?? Facts()
            if r.skipped { f.skips += pow(0.5, age / 21) }
            if r.genuine {
                f.recent += pow(0.5, age / 14)
                f.plays += 1; if r.completed { f.completed += 1 }
                if f.last > 0, r.startedAt - f.last > 45 * dayMs, age <= 14 { f.rediscovered = true }
                f.last = max(f.last, r.startedAt)
            }
            // a loop left running is not a stronger wish to hear the song: only ordinary playback counts
            if r.loopPass == 0, age <= 30 {
                let m = Double(r.listenedMs) / 60_000
                f.minutes30 += m
                artistMinutes[artistOf[id] ?? "", default: 0] += m * pow(0.5, age / 14)
            }
            facts[id] = f
        }

        func score(_ t: Track) -> Double {
            let f = facts[t.id] ?? Facts(), artist = artistOf[t.id] ?? ""
            var s = 3 * log(1 + f.recent) + 0.35 * log(1 + Double(max(t.playCount, f.plays))) + 0.3 * log(1 + f.minutes30)
            if f.plays > 0 { s += 1.2 * Double(f.completed) / Double(f.plays) }
            s -= 1.5 * f.skips
            if t.favorite { s += 1.2 }
            if t.rating >= 4 { s += 0.4 }
            if !artist.isEmpty {
                s += min(1.5, 0.4 * log(1 + (artistMinutes[artist] ?? 0)))
                if input.followedArtistKeys.contains(artist) { s += 0.6 }
            }
            if f.rediscovered { s += 1.5 }
            // after two weeks in Rotation a song slowly makes room for others
            if let since = state.enteredOn[t.id] { s -= 0.2 * Double(max(0, day - since - 14)) }
            return s
        }
        var scores: [UUID: Double] = [:]
        for t in usable { scores[t.id] = score(t) }
        func ranked(_ list: [Track]) -> [Track] {
            list.sorted { a, b in
                let x = scores[a.id] ?? 0, y = scores[b.id] ?? 0
                return x != y ? x > y : a.id.uuidString < b.id.uuidString
            }
        }
        var resting = state.restingUntil.filter { $0.value > day && ids.contains($0.key) }
        for (id, since) in state.enteredOn where day - since >= longestStay && state.trackIds.contains(id) { resting[id] = day + rest }
        // ---- one genre and its neighbours: every other song is out, however much it is played
        let genres = LibraryGenres(tracks: input.tracks, artistOf: artistOf, albumOf: albumOf, artistGenres: input.artistGenres)
        let direction = Self.direction(state, usable: usable, genres: genres, history: input.history, nowMs: nowMs)
        var fit: [UUID: Double] = [:]
        if let direction { for t in usable { if let f = genres[t.id]?.fit(direction), f.relation != .unrelated { fit[t.id] = f.score } } }
        let coherent = direction == nil ? usable : usable.filter { fit[$0.id] != nil }
        // among songs that fit, those of the genre itself come a little before those of its neighbours
        for (id, f) in fit { scores[id, default: 0] += 0.6 * (f - 1) }
        let candidates = coherent.filter { resting[$0.id] == nil }

        func lastHeard(_ t: Track) -> Int64 { max(facts[t.id]?.last ?? 0, t.lastPlayedAt.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0) }
        let known = candidates.filter { ((facts[$0.id]?.plays ?? 0) + $0.playCount > 0 || $0.favorite) && (scores[$0.id] ?? 0) > 0 }
        // songs of today, older songs worth hearing again (or just found again), and songs of familiar artists never played
        let playing = ranked(known.filter { (facts[$0.id]?.recent ?? 0) > 0.01 || $0.favorite })
        let older = ranked(known.filter { t in
            let last = lastHeard(t)
            if facts[t.id]?.rediscovered == true { return true }
            return last > 0 && nowMs - last > 45 * dayMs && (t.favorite || max(t.playCount, facts[t.id]?.plays ?? 0) >= 3) && (facts[t.id]?.skips ?? 0) < 0.5
        })
        let unheard = ranked(candidates.filter { t in
            guard (facts[t.id]?.plays ?? 0) + t.playCount == 0, !t.favorite, (facts[t.id]?.skips ?? 0) < 0.5 else { return false }
            let a = artistOf[t.id] ?? ""
            return !a.isEmpty && ((artistMinutes[a] ?? 0) >= 3 || input.followedArtistKeys.contains(a)) || nowMs - Int64(t.addedAt.timeIntervalSince1970 * 1000) <= 30 * dayMs && !playing.isEmpty
        })

        // ---- choosing, with at most 3 songs of an artist and 2 of an album (more only in a small library)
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
        // the songs that stay: at least two thirds, unless they are gone, resting or now skipped
        let first = state.trackIds.isEmpty
        var place: [UUID: Int] = [:]
        for (i, id) in state.trackIds.enumerated() { place[id] = i }
        if !first {
            let staying = ranked(candidates.filter { place[$0.id] != nil && (scores[$0.id] ?? 0) > 0 })
            fill(staying, upTo: size * 2 / 3, perArtist: 3, perAlbum: 2)
        }
        let new = { (list: [Track]) in list.filter { place[$0.id] == nil } }
        fill(new(playing), upTo: size - 8, perArtist: 3, perAlbum: 2)
        fill(new(older), upTo: size - 4, perArtist: 3, perAlbum: 2)
        fill(new(unheard), upTo: size, perArtist: 3, perAlbum: 2)
        let rest = playing + older + unheard + ranked(known)
        fill(rest, upTo: size, perArtist: 3, perAlbum: 2)
        if chosen.count < size / 2 { fill(rest, upTo: size / 2, perArtist: 6, perAlbum: 4) }

        // ---- order: songs that stay keep their order, new ones go in between; no artist twice in a row if avoidable
        let stay = chosen.filter { place[$0.id] != nil }.sorted { place[$0.id]! < place[$1.id]! }
        let added = chosen.filter { place[$0.id] == nil }
        var mixed: [Track] = []
        if stay.isEmpty { mixed = added } else {
            let step = Double(chosen.count) / Double(max(added.count, 1))
            var s = 0, n = 0
            for i in 0..<chosen.count {
                if n < added.count, Double(i) >= Double(n) * step || s == stay.count { mixed.append(added[n]); n += 1 } else { mixed.append(stay[s]); s += 1 }
            }
        }
        func artist(_ t: Track) -> String { artistOf[t.id] ?? "" }
        var order: [Track] = [], left: [Track] = []
        for t in mixed { if let p = order.last, artist(p) == artist(t) { left.append(t) } else { order.append(t) } }
        for t in left {
            let spot = order.indices.first { i in artist(order[i]) != artist(t) && (i == 0 || artist(order[i - 1]) != artist(t)) }
            order.insert(t, at: spot ?? order.count)
        }

        var out = state
        out.trackIds = order.count >= minimum ? order.map(\.id) : []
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

        // listening by genre: recent listens, and more quietly what is loved and played at all
        let ids = Set(usable.map(\.id))
        var recent: [String: Double] = [:], base: [String: Double] = [:], listens = 0.0
        for r in history {
            guard r.genuine, r.loopPass == 0, let id = r.localTrackId, ids.contains(id), let g = genres[id]?.primary else { continue }
            let age = max(0, Double(nowMs - r.startedAt) / Double(dayMs))
            base[g.id, default: 0] += pow(0.5, age / 30)
            if age <= 14 { recent[g.id, default: 0] += 1; listens += 1 }
        }
        for t in usable { if let g = genres[t.id]?.primary { base[g.id, default: 0] += (t.favorite ? 0.5 : 0) + 0.03 * Double(min(t.playCount, 50)) + 0.001 } }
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
        let present = Set(tracks.compactMap { g[$0.id]?.primary })
        return present.map { d in (d, tracks.reduce(0) { $0 + ((g[$1.id]?.fit(d).relation ?? .unrelated) != .unrelated ? 1 : 0) }) }
            .filter { $0.1 >= minimum }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
    }

    /// Why Rotation is short, in words for its page; nil when it is full or has no direction.
    public static func explanation(_ s: RotationState) -> String? {
        guard let g = s.direction.flatMap(GenreTaxonomy.genre(id:)), s.trackIds.count < size * 3 / 4 else { return nil }
        if s.fitting < minimum { return "Your library has too few songs close to \(g.name) for a Rotation. Choose another genre, or add more music like it." }
        return "\(s.fitting) \(s.fitting == 1 ? "song" : "songs") in your library fit \(g.name). Rotation stays short rather than adding other genres."
    }
}
