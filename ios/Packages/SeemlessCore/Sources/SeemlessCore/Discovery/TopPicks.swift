import Foundation

/// "Top Picks for You" on Home: albums, artists, playlists and For You mixes chosen from what is on
/// this iPhone, never at random.
///
/// Every candidate gets a score from local signals only:
/// - **Listening**: each listen of one of its songs counts 1 when finished (the heard share otherwise),
///   −0.5 when skipped, halved every 30 days, so the picks follow what is played now.
/// - **Favourites** (+1.5 a song) and the stored **play counts** (for libraries with little history).
/// - A group (album, artist, playlist, mix) takes the mean of its five best songs plus a little for size,
///   so one loved song does not make a whole artist, and a long playlist does not win by length alone.
/// - **Just heard** (in the last 36 hours) is weakened: Recently Played already shows it.
/// - **Rediscover**: loved or much-played, but not heard for 60 days, is raised.
/// - **New**: an album added in the last 14 days and not played yet is raised.
/// - Favourite playlists and the daily mix are raised a little.
///
/// The order then varies by **day**: each score is multiplied by a factor between 0.85 and 1.15 taken
/// from a hash of the item and the date, plus up to 0.1 from the same hash (so items nobody has played
/// yet take turns). Within a day the picks stay the same; from day to day close
/// candidates trade places, and as listening changes the scores move. Finally the list is kept varied:
/// at most three of a kind, one pick per artist, and a mix when there is one.
public enum TopPicks {
    public enum Kind: String, Sendable { case album, artist, playlist, mix }

    public struct Pick: Equatable, Sendable, Identifiable {
        public let kind: Kind
        /// Album or artist identifier, playlist UUID or mix id.
        public let itemId: String
        /// Why it was picked, in a few words ("Rediscover", "Because you play Air often").
        public let reason: String
        public let score: Double
        public var id: String { kind.rawValue + ":" + itemId }
    }

    public struct Input: Sendable {
        public var albums: [AlbumSummary]
        public var artists: [ArtistSummary]
        public var playlists: [Playlist]
        public var mixes: [Mix]
        public var tracks: [UUID: Track]
        public var history: [ListenRecord]
        public var now: Date
        public init(albums: [AlbumSummary], artists: [ArtistSummary], playlists: [Playlist], mixes: [Mix], tracks: [UUID: Track], history: [ListenRecord], now: Date = Date()) {
            self.albums = albums; self.artists = artists; self.playlists = playlists; self.mixes = mixes; self.tracks = tracks; self.history = history; self.now = now
        }
    }

    static let day: Double = 86_400

    public static func pick(_ input: Input, count: Int = 8, utcOffsetSeconds: Int = TimeZone.current.secondsFromGMT()) -> [Pick] {
        let now = input.now.timeIntervalSince1970
        var listened: [UUID: Double] = [:], lastHeard: [UUID: Double] = [:]
        for r in input.history {
            guard let id = r.localTrackId else { continue }
            let t = Double(r.startedAt) / 1000
            let age = max(0, now - t) / day
            let heard = r.completed ? 1 : min(1, Double(r.listenedMs) / Double(max(r.durationMs, 1)))
            listened[id, default: 0] += (heard - (r.skipped ? 0.5 : 0)) * pow(0.5, age / 30)
            lastHeard[id] = max(lastHeard[id] ?? 0, t)
        }
        func lastPlayed(_ id: UUID) -> Double? {
            let h = lastHeard[id], s = input.tracks[id]?.lastPlayedAt?.timeIntervalSince1970
            return [h, s].compactMap { $0 }.max()
        }
        func base(_ id: UUID) -> Double {
            guard let t = input.tracks[id] else { return 0 }
            return (listened[id] ?? 0) + (t.favorite ? 1.5 : 0) + Double(min(t.playCount, 50)) * 0.02
        }
        func group(_ ids: [UUID]) -> Double {
            let v = ids.map(base).sorted(by: >)
            guard !v.isEmpty else { return 0 }
            let top = v.prefix(5)
            return top.reduce(0, +) / Double(top.count) + 0.05 * log(1 + Double(v.count))
        }
        func lastOf(_ ids: [UUID]) -> Double? { ids.compactMap(lastPlayed).max() }
        func loved(_ ids: [UUID]) -> Bool { ids.contains { input.tracks[$0]?.favorite == true || (input.tracks[$0]?.playCount ?? 0) >= 5 } }
        /// Just heard: weaker. Loved but not heard for 60 days: stronger.
        func timing(_ ids: [UUID]) -> (factor: Double, bonus: Double, rediscover: Bool) {
            guard let last = lastOf(ids) else { return (1, 0, false) }
            let age = (now - last) / day
            if age < 1.5 { return (0.6, 0, false) }
            if age > 60 && loved(ids) { return (1, 0.5, true) }
            return (1, 0, false)
        }

        struct Candidate { var pick: Pick; var artist: String? }
        var all: [Candidate] = []
        let artistAffinity = input.artists.map { ($0.id, group($0.trackIds)) }.sorted { $0.1 > $1.1 }
        let topArtists = Set(artistAffinity.prefix(5).filter { $0.1 > 0.5 }.map(\.0))

        for a in input.albums where !a.isUnknownAlbum && a.artworkTrackId != nil {
            let tm = timing(a.trackIds)
            var s = group(a.trackIds) * tm.factor + tm.bonus + 0.1
            var reason = "From your library"
            if tm.rediscover { reason = "Rediscover" }
            else if now - a.addedAt.timeIntervalSince1970 < 14 * day && a.playCount == 0 && lastOf(a.trackIds) == nil { s += 0.6; reason = "New in your library" }
            else if a.trackCount >= 3 && Double(a.favoriteCount) / Double(a.trackCount) >= 0.5 { reason = "Full of favourites" }
            else if s > 0.6 { reason = "You play it often" }
            all.append(Candidate(pick: Pick(kind: .album, itemId: a.id.raw, reason: reason, score: s), artist: TextKey.fold(a.artist)))
        }
        for ar in input.artists where ar.name != "Unknown Artist" && !PrimaryArtist.isCompilation(ar.name) && ar.trackIds.count >= 3 {
            let tm = timing(ar.trackIds)
            let s = group(ar.trackIds) * tm.factor + tm.bonus
            let reason = tm.rediscover ? "Rediscover" : (topArtists.contains(ar.id) ? "Because you play \(ar.name) often" : "From your library")
            all.append(Candidate(pick: Pick(kind: .artist, itemId: ar.id.raw, reason: reason, score: s), artist: TextKey.fold(ar.name)))
        }
        for p in input.playlists where !p.trackIds.isEmpty {
            let tm = timing(p.trackIds)
            let s = group(p.trackIds) * tm.factor + tm.bonus + (p.favorite ? 0.5 : 0) + 0.1
            all.append(Candidate(pick: Pick(kind: .playlist, itemId: p.id.uuidString, reason: p.favorite ? "One of your favourite playlists" : "Your playlist", score: s), artist: nil))
        }
        for m in input.mixes where !m.trackIds.isEmpty {
            let s = group(m.trackIds) * 0.9 + 0.3 + (m.kind == .daily ? 0.3 : 0)
            all.append(Candidate(pick: Pick(kind: .mix, itemId: m.id, reason: "Made for you", score: s), artist: nil))
        }

        // the same day gives the same picks; another day lets close candidates trade places
        let dayNumber = Int((now + Double(utcOffsetSeconds)) / day)
        func vary(_ c: Candidate) -> Double {
            let h = unit("\(c.pick.id)|\(dayNumber)")
            // the small added part lets items without any listening take turns too
            return c.pick.score * (0.85 + 0.3 * h) + 0.1 * h
        }
        let ranked = all.map { ($0, vary($0)) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.pick.id < $1.0.pick.id }.map(\.0)

        var out: [Pick] = [], perKind: [Kind: Int] = [:], artists = Set<String>()
        func take(_ c: Candidate) -> Bool {
            guard out.count < count, (perKind[c.pick.kind] ?? 0) < 3, !out.contains(where: { $0.id == c.pick.id }) else { return false }
            if let a = c.artist, artists.contains(a) { return false }
            out.append(c.pick); perKind[c.pick.kind, default: 0] += 1
            if let a = c.artist { artists.insert(a) }
            return true
        }
        // a mix first when there is one, then the best of the rest
        if let m = ranked.first(where: { $0.pick.kind == .mix }) { _ = take(m) }
        for c in ranked where out.count < count { _ = take(c) }
        // with few kinds in the library, fill up beyond three of a kind rather than show too little
        if out.count < count { for c in ranked where out.count < count && !out.contains(where: { $0.id == c.pick.id }) && !(c.artist.map(artists.contains) ?? false) { out.append(c.pick); if let a = c.artist { artists.insert(a) } } }
        // shown best first, the mix wherever it ranks
        return out.sorted { vary(Candidate(pick: $0, artist: nil)) > vary(Candidate(pick: $1, artist: nil)) }
    }

    /// A stable number in 0..<1 for a text (FNV-1a; the same on every launch and device).
    public static func unit(_ s: String) -> Double {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        // FNV alone hardly moves the top bits for a change at the end of the text: mix them (SplitMix64)
        h ^= h >> 30; h = h &* 0xbf58_476d_1ce4_e5b9
        h ^= h >> 27; h = h &* 0x94d0_49bb_1331_11eb
        h ^= h >> 31
        return Double(h >> 11) / Double(1 << 53)
    }
}
