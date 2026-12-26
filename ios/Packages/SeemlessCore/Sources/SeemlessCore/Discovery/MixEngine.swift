import Foundation

/// The user's choices about personalised mixes (stored in the library, included in backups).
public struct MixPreferences: Codable, Equatable, Sendable {
    public struct State: Codable, Equatable, Sendable {
        public var customTitle: String?
        public var removed: Bool = false
        public var refreshCount: Int = 0
        /// Contents and generated name last shown, so the name only changes when the contents change a lot.
        public var lastTrackIds: [UUID] = []
        public var lastTitle: String?
        public init() {}
    }
    public var enabled: Bool = true
    public var excludedTrackIds: Set<UUID> = []
    public var excludedArtistKeys: Set<String> = []
    public var states: [String: State] = [:]
    public init() {}
}

public struct Mix: Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case daily, onRepeat, rediscover, discoveries, genre, artist }
    public var id: String
    public var kind: Kind
    public var title: String
    public var generatedTitle: String
    /// What the mix is made of, in plain words ("Mostly electronic · songs you finish and repeat").
    public var subtitle: String
    public var trackIds: [UUID]
    /// The family of sounds the name was taken from (nil when the library has no genre information).
    public var family: String?
}

public struct DiscoveryFeed: Equatable, Sendable {
    public var mixes: [Mix] = []
    public var continueListening: [UUID] = []
    public var recommendedAlbums: [AlbumID] = []
    public var discoveredArtists: [String] = []
    /// Shown when there is not enough listening yet for mixes.
    public var note: String?
}

/// Local, transparent recommendations: everything is computed on the device from the library and the
/// listening history that was actually recorded. Nothing is sent anywhere. Mixes are reproducible:
/// the same library, history, day and choices give the same mixes; they change day by day (the daily
/// mix), when listening changes, or when the user refreshes one.
public enum MixEngine {
    public struct Input: Sendable {
        public var tracks: [Track]
        public var history: [ListenRecord]
        public var loops: [SavedLoop]
        public var playlists: [Playlist]
        /// Artist key → genres (from cached artist information; may be empty).
        public var artistGenres: [String: [String]]
        public var preferences: MixPreferences
        public var now: Date
        public var calendar: Calendar
        public init(tracks: [Track], history: [ListenRecord], loops: [SavedLoop] = [], playlists: [Playlist] = [], artistGenres: [String: [String]] = [:],
                    preferences: MixPreferences = MixPreferences(), now: Date = Date(), calendar: Calendar = .current) {
            self.tracks = tracks; self.history = history; self.loops = loops; self.playlists = playlists; self.artistGenres = artistGenres
            self.preferences = preferences; self.now = now; self.calendar = calendar
        }
    }

    // MARK: families and names

    struct Family { let id: String; let label: String; let keywords: [String]; let prefixes: [String]; let nouns: [String] }
    static let families: [Family] = [
        Family(id: "electronic", label: "electronic", keywords: ["electronic", "techno", "house", "trance", "synth", "edm", "dubstep", "drum and bass", "electro", "idm", "chiptune", "breakbeat"],
               prefixes: ["Neon", "Electric", "Chrome", "Circuit"], nouns: ["Circuit", "Pulse", "Dreams", "Rush", "Signal"]),
        Family(id: "atmospheric", label: "atmospheric and soundtrack", keywords: ["ambient", "soundtrack", "score", "video game", "game", "cinematic", "new age", "drone", "orchestral", "film", "post-rock"],
               prefixes: ["Cosmic", "Distant", "Silent", "Stellar"], nouns: ["Drift", "Horizons", "Orbit", "Nebula", "Skies"]),
        Family(id: "rock", label: "rock", keywords: ["rock", "metal", "punk", "grunge", "alternative", "hardcore", "shoegaze"],
               prefixes: ["Dark", "Iron", "Wild", "Electric"], nouns: ["Horizons", "Voltage", "Thunder", "Static"]),
        Family(id: "soul", label: "jazz, soul and blues", keywords: ["jazz", "soul", "blues", "r&b", "rnb", "funk", "gospel", "swing"],
               prefixes: ["Slow", "Velvet", "Smoky", "Late"], nouns: ["Burn", "Hours", "Groove", "Lounge"]),
        Family(id: "classical", label: "classical", keywords: ["classical", "piano", "baroque", "romantic", "chamber", "opera", "symphony", "concerto", "minimalism"],
               prefixes: ["Quiet", "Ivory", "Silver", "Still"], nouns: ["Hours", "Keys", "Light", "Movements"]),
        Family(id: "hiphop", label: "hip-hop", keywords: ["hip hop", "hip-hop", "rap", "trap", "grime", "drill", "boom bap"],
               prefixes: ["City", "Concrete", "Afterhours", "Street"], nouns: ["Lights", "Rhythm", "Verses", "Blocks"]),
        Family(id: "pop", label: "pop", keywords: ["pop", "k-pop", "j-pop", "dance", "disco", "synthpop", "electropop"],
               prefixes: ["Golden", "Neon", "Bright", "Velvet"], nouns: ["Afterglow", "Hour", "Hearts", "Lights"]),
        Family(id: "folk", label: "folk and acoustic", keywords: ["folk", "acoustic", "country", "singer-songwriter", "americana", "bluegrass"],
               prefixes: ["Open", "Amber", "Wooden", "Wandering"], nouns: ["Roads", "Fields", "Fireside", "Rivers"]),
        Family(id: "world", label: "world and latin", keywords: ["latin", "reggae", "afro", "world", "bossa", "samba", "salsa", "flamenco", "arabic", "khaleeji"],
               prefixes: ["Warm", "Sun", "Desert", "Island"], nouns: ["Waves", "Rhythms", "Coast", "Winds"]),
    ]

    static func family(of genre: String?) -> Family? {
        guard let g = genre?.lowercased(), !g.isEmpty else { return nil }
        return families.first { f in f.keywords.contains { g.contains($0) } }
    }

    /// When most listening happens (from recorded listen times): used for names, never for mood.
    static func timeWord(_ records: [ListenRecord]) -> String? {
        guard records.count >= 10 else { return nil }
        var buckets = [0, 0, 0, 0] // night, morning, day, evening
        for r in records {
            let h = Int(((r.startedAt / 1000 + Int64(r.utcOffsetSeconds)) % 86_400 + 86_400) % 86_400 / 3600)
            switch h { case 0..<5, 22...23: buckets[0] += 1; case 5..<11: buckets[1] += 1; case 11..<17: buckets[2] += 1; default: buckets[3] += 1 }
        }
        let i = buckets.indices.max { buckets[$0] < buckets[$1] }!
        guard Double(buckets[i]) >= Double(records.count) * 0.45 else { return nil }
        return ["Midnight", "Sunrise", "Daylight", "Dusk"][i]
    }

    static func hash(_ ids: [UUID]) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for id in ids.map(\.uuidString).sorted() { for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 } }
        return h
    }

    /// A name made from what the mix holds: the dominant family's words (and the listening time when it
    /// is clear), chosen by the contents so the same songs always give the same name.
    static func name(for ids: [UUID], family f: Family?, timeWord: String?) -> String {
        let h = hash(ids)
        guard let f else { return (timeWord ?? "Your") + " " + ["Mix", "Rotation", "Selection"][Int(h % 3)] }
        let noun = f.nouns[Int(h % UInt64(f.nouns.count))]
        let prefix = timeWord.map { $0 == "Midnight" || $0 == "Dusk" ? $0 : nil } ?? nil
        return (prefix ?? f.prefixes[Int((h >> 8) % UInt64(f.prefixes.count))]) + " " + noun
    }

    // MARK: engine

    struct Features { var plays = 0; var completed = 0; var skips = 0; var loopReps = 0; var recentPlays = 0; var last: Int64 = 0; var first: Int64 = .max; var listenedMs: Int64 = 0 }

    public static func feed(_ input: Input) -> DiscoveryFeed {
        var feed = DiscoveryFeed()
        guard input.preferences.enabled else { return feed }
        let nowMs = Int64(input.now.timeIntervalSince1970 * 1000)
        let day: Int64 = 86_400_000
        let resolver = PrimaryArtist(tracks: input.tracks)
        let artistKey: (Track) -> String = { t in PrimaryArtist.key(resolver.resolve(t.albumArtist ?? t.artist, explicit: t.primaryArtist) ?? "") }
        let prefs = input.preferences
        let usable = input.tracks.filter { !$0.disliked && !prefs.excludedTrackIds.contains($0.id) && !prefs.excludedArtistKeys.contains(artistKey($0)) }
        guard !usable.isEmpty else { feed.note = "Add songs to your library to get mixes."; return feed }

        var f: [UUID: Features] = [:]
        let recent = input.history.filter { nowMs - $0.startedAt <= 90 * day }
        for r in recent {
            guard let id = r.localTrackId else { continue }
            var x = f[id] ?? Features()
            if r.loopPass > 0 { x.loopReps += 1 } else if r.skipped { x.skips += 1 } else {
                x.plays += 1; if r.completed { x.completed += 1 }
                if nowMs - r.startedAt <= 30 * day { x.recentPlays += 1 }
            }
            x.last = max(x.last, r.startedAt); x.first = min(x.first, r.startedAt); x.listenedMs += r.listenedMs
            f[id] = x
        }
        for (id, n) in Dictionary(grouping: input.loops, by: \.trackId).mapValues({ $0.reduce(0) { $0 + $1.passCount } }) { f[id, default: Features()].loopReps += n }
        let favPlaylistTracks = Set(input.playlists.filter(\.favorite).flatMap(\.trackIds))
        let favArtists = Set(usable.filter(\.favorite).map(artistKey))

        func skipRate(_ t: Track) -> Double {
            let x = f[t.id]
            let plays = Double((x?.plays ?? 0) + t.playCount), skips = Double((x?.skips ?? 0) + t.skipCount)
            return plays + skips > 0 ? skips / (plays + skips) : 0
        }
        func score(_ t: Track) -> Double {
            let x = f[t.id] ?? Features()
            var s = (t.favorite ? 2.5 : 0) + log(1 + Double(x.plays)) + 0.5 * log(1 + Double(t.playCount))
            if x.plays > 0 { s += 1.5 * Double(x.completed) / Double(x.plays) }
            s -= 2.5 * skipRate(t)
            s += 0.6 * log(1 + Double(x.loopReps))
            if favPlaylistTracks.contains(t.id) { s += 0.8 }
            if favArtists.contains(artistKey(t)) { s += 0.7 }
            return s
        }
        let scores = Dictionary(uniqueKeysWithValues: usable.map { ($0.id, score($0)) })
        let byScore = usable.sorted { scores[$0.id]! != scores[$1.id]! ? scores[$0.id]! > scores[$1.id]! : $0.id.uuidString < $1.id.uuidString }
        func genre(_ t: Track) -> String? { t.genre ?? input.artistGenres[artistKey(t)]?.first }
        let tw = timeWord(recent)
        let dayNumber = Int64(input.calendar.startOfDay(for: input.now).timeIntervalSince1970 / 86_400)

        /// At most `perArtist` songs per artist, keeping order.
        func diverse(_ list: [Track], limit: Int, perArtist: Int = 3) -> [Track] {
            var n: [String: Int] = [:], out: [Track] = []
            for t in list where out.count < limit {
                let k = artistKey(t)
                if n[k, default: 0] < perArtist { out.append(t); n[k, default: 0] += 1 }
            }
            return out
        }
        func dominantFamily(_ ts: [Track]) -> Family? {
            var c: [String: Int] = [:]
            for t in ts { if let fam = family(of: genre(t)) { c[fam.id, default: 0] += 1 } }
            guard let best = c.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }), best.value * 2 >= ts.count else { return nil }
            return families.first { $0.id == best.key }
        }
        func make(_ id: String, _ kind: Mix.Kind, _ ts: [Track], describe: String, minCount: Int = 8) {
            guard ts.count >= minCount, prefs.states[id]?.removed != true else { return }
            let ids = ts.map(\.id)
            let fam = kind == .genre ? families.first(where: { "genre:" + $0.id == id }) : dominantFamily(ts)
            var generated = name(for: ids, family: fam, timeWord: tw)
            if let st = prefs.states[id], let last = st.lastTitle, !st.lastTrackIds.isEmpty {
                let a = Set(ids), b = Set(st.lastTrackIds)
                if Double(a.intersection(b).count) / Double(a.union(b).count) >= 0.5 { generated = last } // not a material change
            }
            let prefix: String
            switch kind { case .daily: prefix = "Daily Mix · "; case .onRepeat: prefix = "On Repeat · "; case .rediscover: prefix = "Rediscover · "; default: prefix = "" }
            let title = prefs.states[id]?.customTitle ?? (prefix + generated)
            let what = fam.map { "Mostly \($0.label)" }
            feed.mixes.append(Mix(id: id, kind: kind, title: title, generatedTitle: generated, subtitle: [what, describe].compactMap { $0 }.joined(separator: " · "),
                                  trackIds: ids, family: fam?.id))
        }

        let heard = usable.filter { (f[$0.id]?.plays ?? 0) + $0.playCount > 0 || $0.favorite }
        if heard.count < 5 {
            feed.note = "Listen to a few more songs (or mark favourites): mixes are made from what you actually play."
        }

        // Daily mix: the best-liked third of the library, sampled with the day as seed.
        do {
            let pool = Array(byScore.filter { scores[$0.id]! > 0 }.prefix(max(40, usable.count / 3)))
            var rng = SeededShuffleRandom(seed: UInt64(bitPattern: dayNumber) &* 31 &+ UInt64(prefs.states["daily"]?.refreshCount ?? 0))
            var weighted = pool.map { t -> (Track, Double) in (t, rng.nextDouble() * (1 + max(0, scores[t.id]!))) }
            weighted.sort { $0.1 > $1.1 }
            make("daily", .daily, diverse(weighted.map(\.0), limit: 25), describe: "your favourites and most played, new each day")
        }
        // On repeat: most played and looped in the last 30 days.
        do {
            let ts = usable.filter { (f[$0.id]?.recentPlays ?? 0) + (f[$0.id]?.loopReps ?? 0) >= 2 }
                .sorted { let a = (f[$0.id]?.recentPlays ?? 0) * 2 + (f[$0.id]?.loopReps ?? 0), b = (f[$1.id]?.recentPlays ?? 0) * 2 + (f[$1.id]?.loopReps ?? 0); return a != b ? a > b : $0.id.uuidString < $1.id.uuidString }
            make("onRepeat", .onRepeat, Array(ts.prefix(25)), describe: "what you played and looped most this month", minCount: 5)
        }
        // Rediscover: liked or often played, but not heard for 45 days.
        do {
            let ts = usable.filter { t in
                let last = max(f[t.id]?.last ?? 0, t.lastPlayedAt.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0)
                return (t.favorite || t.playCount >= 3) && skipRate(t) < 0.5 && last > 0 && nowMs - last > 45 * day
            }.sorted { scores[$0.id]! != scores[$1.id]! ? scores[$0.id]! > scores[$1.id]! : $0.id.uuidString < $1.id.uuidString }
            make("rediscover", .rediscover, diverse(ts, limit: 25), describe: "songs you liked but have not heard in a while")
        }
        // Discoveries: added or first heard in the last 30 days.
        do {
            let ts = usable.filter { t in nowMs - Int64(t.addedAt.timeIntervalSince1970 * 1000) <= 30 * day || (f[t.id].map { nowMs - $0.first <= 30 * day } ?? false) }
                .sorted { scores[$0.id]! != scores[$1.id]! ? scores[$0.id]! > scores[$1.id]! : $0.id.uuidString < $1.id.uuidString }
            make("discoveries", .discoveries, diverse(ts, limit: 25), describe: "music new to your library or to you this month")
        }
        // Genre families you listen to most (by time actually listened).
        do {
            var time: [String: Int64] = [:]
            for t in usable { if let fam = family(of: genre(t)) { time[fam.id, default: 0] += (f[t.id]?.listenedMs ?? 0) + Int64(t.playCount) * t.durationMs / 2 + (t.favorite ? t.durationMs : 0) } }
            for (famId, ms) in time.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(3) where ms > 0 {
                let ts = byScore.filter { family(of: genre($0))?.id == famId && skipRate($0) < 0.6 }
                make("genre:" + famId, .genre, diverse(ts, limit: 25), describe: "built from the \(families.first { $0.id == famId }!.label) you play")
            }
        }
        // The artist you listened to most this month, with library artists of the same genres.
        do {
            var t30: [String: Int64] = [:]
            for t in usable { if let x = f[t.id], nowMs - x.last <= 30 * day { t30[artistKey(t), default: 0] += x.listenedMs } }
            if let top = t30.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key, !top.isEmpty {
                let topGenres = Set((input.artistGenres[top] ?? usable.filter { artistKey($0) == top }.compactMap(\.genre)).map { $0.lowercased() })
                let near = Set(input.artistGenres.filter { $0.key != top && !Set($0.value.map { $0.lowercased() }).isDisjoint(with: topGenres) }.map(\.key))
                let own = byScore.filter { artistKey($0) == top }
                let others = byScore.filter { near.contains(artistKey($0)) || (artistKey($0) != top && $0.genre.map { topGenres.contains($0.lowercased()) } == true) }
                let name = usable.first { artistKey($0) == top }.flatMap { resolver.resolve($0.albumArtist ?? $0.artist, explicit: $0.primaryArtist) } ?? top
                var ts = Array(own.prefix(12)) + diverse(others, limit: 13, perArtist: 2)
                ts = Array(ts.prefix(25))
                make("artist:" + top, .artist, ts, describe: "\(name) and artists with the same sound in your library")
                if let i = feed.mixes.firstIndex(where: { $0.id == "artist:" + top }), prefs.states["artist:" + top]?.customTitle == nil {
                    feed.mixes[i].title = name + " & Similar"
                }
            }
        }

        // Continue listening: songs left unfinished in the last 3 days.
        var seen = Set<UUID>()
        feed.continueListening = input.history.filter { nowMs - $0.startedAt <= 3 * day && !$0.completed && !$0.skipped && $0.loopPass == 0 && $0.listenedMs >= 30_000 }
            .sorted { $0.startedAt > $1.startedAt }.compactMap(\.localTrackId).filter { id in usable.contains { $0.id == id } && seen.insert(id).inserted }
            .prefix(10).map { $0 }
        // Artists first heard in the last 30 days.
        var firstHeard: [String: Int64] = [:]
        for r in input.history { if let id = r.localTrackId, let t = input.tracks.first(where: { $0.id == id }) { let k = artistKey(t); firstHeard[k] = min(firstHeard[k] ?? .max, r.startedAt) } }
        feed.discoveredArtists = firstHeard.filter { nowMs - $0.value <= 30 * day && !$0.key.isEmpty }.sorted { $0.value > $1.value }.map(\.key).prefix(10).map { $0 }
        // Albums by artists you favour or play, not heard in 30 days.
        let index = LibraryIndex(tracks: usable)
        let likedArtists = Set(byScore.prefix(30).map(artistKey))
        feed.recommendedAlbums = index.albums.values.filter { a in
            let last = a.lastPlayedAt.map { nowMs - Int64($0.timeIntervalSince1970 * 1000) } ?? .max
            return likedArtists.contains(a.artistId.raw) && last > 30 * day && !a.isUnknownAlbum
        }.sorted { ($0.favoriteCount, $0.playCount, $0.id.raw) > ($1.favoriteCount, $1.playCount, $1.id.raw) }.prefix(10).map(\.id)
        return feed
    }

    /// After showing a feed: remembers contents and names so names stay stable until contents change.
    public static func remember(_ feed: DiscoveryFeed, in prefs: inout MixPreferences) {
        for m in feed.mixes {
            var s = prefs.states[m.id] ?? MixPreferences.State()
            s.lastTrackIds = m.trackIds; s.lastTitle = m.generatedTitle
            prefs.states[m.id] = s
        }
    }
}
