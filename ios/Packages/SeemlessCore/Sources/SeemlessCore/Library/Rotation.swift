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
    public init() {}

    enum CodingKeys: String, CodingKey { case trackIds, enteredOn, restingUntil, updatedAt, listensSeen, excludedTrackIds }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        trackIds = (try? c.decode([UUID].self, forKey: .trackIds)) ?? []
        enteredOn = Self.days(try? c.decode([String: Int].self, forKey: .enteredOn))
        restingUntil = Self.days(try? c.decode([String: Int].self, forKey: .restingUntil))
        updatedAt = try? c.decode(Date.self, forKey: .updatedAt)
        listensSeen = (try? c.decode(Int.self, forKey: .listensSeen)) ?? 0
        excludedTrackIds = (try? c.decode(Set<UUID>.self, forKey: .excludedTrackIds)) ?? []
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(trackIds, forKey: .trackIds)
        try c.encode(Dictionary(uniqueKeysWithValues: enteredOn.map { ($0.key.uuidString, $0.value) }), forKey: .enteredOn)
        try c.encode(Dictionary(uniqueKeysWithValues: restingUntil.map { ($0.key.uuidString, $0.value) }), forKey: .restingUntil)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encode(listensSeen, forKey: .listensSeen)
        try c.encode(excludedTrackIds.sorted { $0.uuidString < $1.uuidString }, forKey: .excludedTrackIds)
    }
    private static func days(_ m: [String: Int]?) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: (m ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }
}

/// Rotation: one playlist that follows what the user is listening to, computed on the device from the
/// library and the recorded listens. Nothing is random: the same library, history and day give the same
/// songs. It is updated when there is something new to go by (see `isDue`), and an update replaces at
/// most a third of the songs, so it changes over the days instead of at every look.
public enum Rotation {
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
        public var now: Date
        public var today: LocalDate
        public init(tracks: [Track], history: [ListenRecord], preferences: ForYouPreferences = .init(), followedArtistKeys: Set<String> = [],
                    available: Set<UUID>, now: Date = Date(), today: LocalDate = .today()) {
            self.tracks = tracks; self.history = history; self.preferences = preferences; self.followedArtistKeys = followedArtistKeys
            self.available = available; self.now = now; self.today = today
        }
    }

    /// Whether listening has moved on enough for an update: at the first look, after 5 more genuine
    /// listens on a new day, after 25 more on the same day, or after a week.
    public static func isDue(_ s: RotationState, listens: Int, now: Date, calendar: Calendar = .current) -> Bool {
        guard let last = s.updatedAt, !s.trackIds.isEmpty else { return true }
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
        let candidates = usable.filter { resting[$0.id] == nil }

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
        return out
    }
}
