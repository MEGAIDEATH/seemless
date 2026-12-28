import Foundation

/// What the user did with suggestions, kept on the device only.
public struct SuggestionFeedback: Codable, Equatable, Sendable {
    /// Songs ("artist␁title") not wanted any more.
    public private(set) var ignored: Set<String> = []
    /// Artists and genres of songs taken (+1) and ignored (−1), by key.
    public private(set) var artists: [String: Double] = [:]
    public private(set) var genres: [String: Double] = [:]
    public init() {}
    static func key(_ artist: String?, _ title: String) -> String { TextKey.track(artist, title) }

    public mutating func added(artist: String?, title: String, genre: String?) { learn(artist, genre, 1); ignored.remove(Self.key(artist, title)) }
    public mutating func ignore(artist: String?, title: String, genre: String?) { ignored.insert(Self.key(artist, title)); learn(artist, genre, -1) }
    public func isIgnored(artist: String?, title: String) -> Bool { ignored.contains(Self.key(artist, title)) }
    public mutating func forget() { self = SuggestionFeedback() }

    private mutating func learn(_ artist: String?, _ genre: String?, _ d: Double) {
        func add(_ m: inout [String: Double], _ k: String) { m[k] = min(8, max(-8, (m[k] ?? 0) * 0.98 + d)) }
        if let a = artist { add(&artists, PrimaryArtist.key(a)) }
        if let g = GenreTaxonomy.genre(genre) { add(&genres, g.id) }
    }
    /// −0.6…0.6: learned taste moves a suggestion, it never lets in what does not fit.
    func bias(artist: String, genre: Genre?) -> Double {
        0.35 * tanh((artists[artist] ?? 0) / 3) + 0.25 * tanh((genre.flatMap { genres[$0.id] } ?? 0) / 4)
    }
}

/// "You Might Also Like" beside a playlist: songs that go with what is in it. The user's own songs first; the
/// catalogue's are a list of their own and never pose as files.
public enum PlaylistSuggestions {
    public struct Local: Equatable, Sendable, Identifiable {
        public let trackId: UUID
        public let reason: String
        public let score: Double
        public var id: UUID { trackId }
    }
    public struct Catalogue: Equatable, Sendable, Identifiable {
        public let item: CatalogueItem
        public let reason: String
        public var id: String { item.id }
    }
    public struct Input: Sendable {
        /// The songs the suggestions should go with: those in the playlist and those being added.
        public var seeds: [Track]
        /// Songs already in the playlist or on their way into it.
        public var taken: Set<UUID>
        public var library: [Track]
        public var available: Set<UUID>
        public var history: [ListenRecord]
        /// Similar artists that are known, by the artist's `PrimaryArtist.key` (keys as well).
        public var similar: [String: Set<String>]
        public var artistGenres: [String: [String]]
        public var feedback: SuggestionFeedback
        public var preferences: ForYouPreferences
        public var now: Date
        public init(seeds: [Track], taken: Set<UUID>, library: [Track], available: Set<UUID>, history: [ListenRecord] = [], similar: [String: Set<String>] = [:],
                    artistGenres: [String: [String]] = [:], feedback: SuggestionFeedback = .init(), preferences: ForYouPreferences = .init(), now: Date = Date()) {
            self.seeds = seeds; self.taken = taken; self.library = library; self.available = available; self.history = history; self.similar = similar
            self.artistGenres = artistGenres; self.feedback = feedback; self.preferences = preferences; self.now = now
        }
    }

    /// What a playlist is made of.
    struct Character {
        var artists: [String: Double] = [:], albums: Set<String> = [], genres: [(genre: Genre, share: Double)] = [], close: [String: String] = [:]
        /// How well a genre goes with the playlist: with any genre that makes up an eighth of it. Nil: not at all.
        func fit(_ p: GenreProfile) -> Double? {
            var best = 0.0
            for g in genres where g.share >= 0.12 { let f = p.fit(g.genre); if f.relation != .unrelated { best = max(best, f.score * (0.6 + 0.4 * g.share)) } }
            return best > 0 ? best : nil
        }
    }
    static func artistOf(_ tracks: [Track], _ r: PrimaryArtist) -> [UUID: String] {
        Dictionary(tracks.map { ($0.id, PrimaryArtist.key(r.resolve($0.albumArtist ?? $0.artist, explicit: $0.primaryArtist) ?? "")) }, uniquingKeysWith: { a, _ in a })
    }

    static func character(_ seeds: [Track], artistOf: [UUID: String], genres: LibraryGenres, similar: [String: Set<String>]) -> Character {
        var c = Character(), weight: [Genre: Double] = [:], known = 0.0, names: [String: String] = [:]
        for t in seeds {
            let a = artistOf[t.id] ?? ""
            if !a.isEmpty { c.artists[a, default: 0] += 1 / Double(seeds.count); names[a] = names[a] ?? PrimaryArtist.withoutFeaturing(t.albumArtist ?? t.artist ?? "") }
            if let k = TextKey.album(t.albumArtist ?? t.artist, t.album) { c.albums.insert(k) }
            if let g = genres[t.id]?.primary { weight[g, default: 0] += 1; known += 1 }
        }
        c.genres = weight.map { ($0.key, $0.value / known) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id }
        let strongest = c.artists.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
        for (a, _) in strongest {
            for s in similar[a] ?? [] where c.artists[s] == nil && c.close[s] == nil { c.close[s] = names[a] ?? a }
        }
        return c
    }

    /// Songs of the library, best first. A song of another genre is never offered; a song without any genre
    /// only when it is by an artist of the playlist or one similar to them.
    public static func local(_ input: Input, limit: Int = 12, perArtist: Int = 2) -> [Local] {
        guard !input.seeds.isEmpty else { return [] }
        let r = PrimaryArtist(tracks: input.library), all = input.library + input.seeds, by = artistOf(all, r)
        var albumOf: [UUID: String] = [:]
        for t in all { albumOf[t.id] = TextKey.album(t.albumArtist ?? t.artist, t.album) }
        let genres = LibraryGenres(tracks: all, artistOf: by, albumOf: albumOf, artistGenres: input.artistGenres)
        let c = character(input.seeds, artistOf: by, genres: genres, similar: input.similar)
        let now = input.now.timeIntervalSince1970
        var listened: [UUID: Double] = [:], skipped: [UUID: Double] = [:]
        for h in input.history where h.loopPass == 0 {
            guard let id = h.localTrackId else { continue }
            let w = pow(0.5, max(0, now - Double(h.startedAt) / 1000) / 86_400 / 60)
            if h.skipped { skipped[id, default: 0] += w } else if h.genuine { listened[id, default: 0] += w }
        }
        // the same recording under another file is there already
        var have = Set(input.seeds.map { SuggestionFeedback.key($0.artist, $0.title) })
        for t in input.library where input.taken.contains(t.id) { have.insert(SuggestionFeedback.key(t.artist, t.title)) }
        var out: [(Local, String)] = []
        for t in input.library {
            let a = by[t.id] ?? ""
            guard !input.taken.contains(t.id), input.available.contains(t.id), !t.disliked, !input.preferences.excludedTrackIds.contains(t.id), !input.preferences.excludedArtistKeys.contains(a),
                  !have.contains(SuggestionFeedback.key(t.artist, t.title)), !input.feedback.isIgnored(artist: t.artist, title: t.title) else { continue }
            let own = c.artists[a], near = c.close[a], p = genres[t.id]
            let fit = p.flatMap(c.fit)
            // when both sides have genres they must go together, also for an artist of the playlist
            if p != nil && !c.genres.isEmpty { guard fit != nil else { continue } } else { guard own != nil || near != nil else { continue } }
            var s = 1.2 * (fit ?? 0.5), reason = p.map { "\($0.primary.name), like this playlist" } ?? "From your library"
            if let near { s += 0.9; reason = "Similar to \(near)" }
            if let own { s += 0.6 + 0.4 * min(1, own * 3); reason = "More by \(PrimaryArtist.withoutFeaturing(t.albumArtist ?? t.artist ?? "this artist"))" }
            if let k = albumOf[t.id], c.albums.contains(k) { s += 0.3; reason = "From an album in this playlist" }
            let heard: Double = 0.35 * log(1 + (listened[t.id] ?? 0)) + 0.1 * log(1 + Double(t.playCount))
            let disliked: Double = 0.5 * min(2, skipped[t.id] ?? 0)
            s += heard - disliked
            if t.favorite { s += 0.4 }
            s += input.feedback.bias(artist: a, genre: p?.primary)
            guard s > 0.4 else { continue }
            out.append((Local(trackId: t.id, reason: reason, score: s), a))
        }
        out.sort { $0.0.score != $1.0.score ? $0.0.score > $1.0.score : $0.0.trackId.uuidString < $1.0.trackId.uuidString }
        var per: [String: Int] = [:], titles = Set<String>(), byId: [UUID: Track] = [:]
        for t in input.library { byId[t.id] = t }
        return Array(out.filter { l, a in
            guard let t = byId[l.trackId], per[a, default: 0] < perArtist, titles.insert(SuggestionFeedback.key(t.artist, t.title)).inserted else { return false }
            per[a, default: 0] += 1; return true
        }.map(\.0).prefix(limit))
    }

    /// Songs of the catalogue (`items`: popular songs of the playlist's artists and of similar ones) that the
    /// user does not have, by the same rules.
    public static func catalogue(_ items: [CatalogueItem], _ input: Input, limit: Int = 6, perArtist: Int = 2) -> [Catalogue] {
        guard !input.seeds.isEmpty else { return [] }
        let r = PrimaryArtist(tracks: input.library), all = input.library + input.seeds, by = artistOf(all, r)
        var albumOf: [UUID: String] = [:]
        for t in all { albumOf[t.id] = TextKey.album(t.albumArtist ?? t.artist, t.album) }
        let c = character(input.seeds, artistOf: by, genres: LibraryGenres(tracks: all, artistOf: by, albumOf: albumOf, artistGenres: input.artistGenres), similar: input.similar)
        let owned = OwnedSongs(all)
        var out: [(Catalogue, Double, Int, String)] = [], seen = Set<String>()
        for (n, i) in items.enumerated() where i.kind == .track {
            let lead = PrimaryArtist.withoutFeaturing(i.artist ?? ""), a = PrimaryArtist.key(lead), p = GenreProfile(own: [i.genre].compactMap { $0 }, around: input.artistGenres[a] ?? [])
            guard !a.isEmpty, owned.find(i) == nil, !input.preferences.excludedArtistKeys.contains(a), !input.feedback.isIgnored(artist: i.artist, title: i.name),
                  c.artists[a] != nil || c.close[a] != nil else { continue }
            let fit = p.flatMap(c.fit)
            if p != nil && !c.genres.isEmpty && fit == nil { continue }
            guard seen.insert(SuggestionFeedback.key(lead, i.name)).inserted else { continue }
            var s: Double = (fit ?? 0.5) - 0.02 * Double(min(n, 20))
            if c.artists[a] != nil { s += 0.2 }
            s += input.feedback.bias(artist: a, genre: p?.primary)
            out.append((Catalogue(item: i, reason: c.artists[a] != nil ? "More by \(lead)" : "Similar to \(c.close[a] ?? "")"), s, n, a))
        }
        out.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
        var per: [String: Int] = [:]
        return Array(out.filter { per[$0.3, default: 0] += 1; return per[$0.3]! <= perArtist }.map(\.0).prefix(limit))
    }
}
