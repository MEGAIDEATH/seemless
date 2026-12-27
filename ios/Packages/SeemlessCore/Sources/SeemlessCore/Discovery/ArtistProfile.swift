import Foundation

/// What Seemless knows about an artist from online sources, cached so it works offline. Every part
/// records where it came from; nothing is guessed. Fields a source does not have stay empty.
public struct ArtistProfile: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Sendable { public var name: String; public var begin: String?; public var end: String?; public var current: Bool }
    public struct Link: Codable, Equatable, Sendable { public var kind: String; public var url: String }
    public struct Release: Codable, Equatable, Sendable { 
        public var title: String; public var year: Int?; public var type: String
        public init(title: String, year: Int?, type: String) { self.title = title; self.year = year; self.type = type }
    }

    /// Library artist key (`PrimaryArtist.key`).
    public var key: String
    public var name: String
    public var musicBrainzId: String?
    public var disambiguation: String?
    public var type: String?
    public var country: String?
    public var area: String?
    public var begin: String?
    public var end: String?
    public var ended: Bool
    public var genres: [String]
    public var members: [Member]
    public var formerMembers: [Member]
    public var links: [Link]
    public var discography: [Release]
    public var wikidataId: String?
    public var summary: WikiSummary?
    /// Similar artists named by Last.fm (only when the user connected Last.fm), in its order.
    public var similar: [String]
    public var fetchedAt: Date
    /// e.g. ["MusicBrainz", "Wikipedia"]
    public var sources: [String]
    /// MusicBrainz matched this artist only loosely (shown as "may not be this artist").
    public var uncertain: Bool
    /// From the Metadata Fetcher, when it is set up.
    public var catalogueId: Int?
    public var catalogueURL: String?
    public var catalogueGenre: String?

    public init(key: String, name: String, fetchedAt: Date = Date()) {
        self.key = key; self.name = name; ended = false; genres = []; members = []; formerMembers = []; links = []; discography = []
        similar = []; sources = []; uncertain = false
        self.fetchedAt = Date(timeIntervalSince1970: fetchedAt.timeIntervalSince1970.rounded(.down)) // stored to the second
    }

    /// Active years as MusicBrainz states them, e.g. "1994 – present" or "1970 – 1982".
    public var activeYears: String? {
        guard let b = begin?.prefix(4) else { return nil }
        if let e = end?.prefix(4) { return "\(b) – \(e)" }
        return ended ? "\(b) – ?" : "\(b) – present"
    }

    /// Builds a profile from a MusicBrainz artist (with url-rels and artist-rels) and release groups.
    public static func from(musicBrainz a: [String: Any], releaseGroups: [[String: Any]], key: String, matchScore: Int, now: Date = Date()) -> ArtistProfile {
        var p = ArtistProfile(key: key, name: a["name"] as? String ?? key, fetchedAt: now)
        p.musicBrainzId = a["id"] as? String
        p.disambiguation = (a["disambiguation"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        p.type = a["type"] as? String
        p.country = a["country"] as? String
        p.area = (a["area"] as? [String: Any])?["name"] as? String
        if let ls = a["life-span"] as? [String: Any] { p.begin = ls["begin"] as? String; p.end = ls["end"] as? String; p.ended = ls["ended"] as? Bool ?? false }
        let g = ((a["genres"] as? [[String: Any]]) ?? []).sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }.compactMap { $0["name"] as? String }
        let tags = ((a["tags"] as? [[String: Any]]) ?? []).filter { ($0["count"] as? Int ?? 0) >= 2 }.sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }.compactMap { $0["name"] as? String }
        var seen = Set<String>()
        p.genres = Array((g + tags).filter { seen.insert($0.lowercased()).inserted }.prefix(8))
        for r in (a["relations"] as? [[String: Any]]) ?? [] {
            let type = r["type"] as? String ?? ""
            if r["target-type"] as? String == "url", let u = (r["url"] as? [String: Any])?["resource"] as? String {
                if type == "wikidata" { p.wikidataId = u.components(separatedBy: "/").last }
                let kind: String? = ["official homepage": "Official website", "bandcamp": "Bandcamp", "soundcloud": "SoundCloud", "youtube": "YouTube",
                                     "social network": Self.socialName(u), "streaming": nil, "wikipedia": "Wikipedia"][type] ?? nil
                if let kind, !p.links.contains(where: { $0.url == u }) { p.links.append(Link(kind: kind, url: u)) }
            } else if type == "member of band", r["direction"] as? String == "backward", let m = r["artist"] as? [String: Any], let n = m["name"] as? String {
                let ended = r["ended"] as? Bool ?? false
                let mem = Member(name: n, begin: r["begin"] as? String, end: r["end"] as? String, current: !ended)
                if ended { if !p.formerMembers.contains(mem) { p.formerMembers.append(mem) } } else if !p.members.contains(mem) { p.members.append(mem) }
            }
        }
        p.discography = releaseGroups.compactMap { rg in
            guard let t = rg["title"] as? String else { return nil }
            let type = ([rg["primary-type"] as? String] + ((rg["secondary-types"] as? [String]) ?? []).map { Optional($0) }).compactMap { $0 }.joined(separator: " · ")
            return Release(title: t, year: (rg["first-release-date"] as? String).flatMap { Int($0.prefix(4)) }, type: type.isEmpty ? "Release" : type)
        }
        .sorted { ($0.year ?? 9999, $0.title) < ($1.year ?? 9999, $1.title) }
        p.sources = ["MusicBrainz"]
        p.uncertain = matchScore < 90
        return p
    }

    static func socialName(_ u: String) -> String? {
        let host = URL(string: u)?.host?.lowercased() ?? ""
        for (h, n) in [("instagram", "Instagram"), ("twitter", "X (Twitter)"), ("x.com", "X (Twitter)"), ("facebook", "Facebook"), ("tiktok", "TikTok"), ("bsky", "Bluesky"), ("mastodon", "Mastodon")] where host.contains(h) { return n }
        return "Social"
    }
}

/// Cached artist profiles (artist-info.json next to the library; included in backups).
public struct ArtistProfileStore: Codable, Equatable, Sendable {
    public var profiles: [String: ArtistProfile] = [:]
    /// Artists looked up without a match, so they are not asked about again for a while.
    public var notFound: [String: Date] = [:]
    /// Library artists already seen, so only later ones count as new (nil until the first look).
    public var known: Set<String>?
    public init() {}

    public static let retryNotFoundAfter: TimeInterval = 30 * 86_400
    /// Whether an artist has nothing cached and was not looked up without a match recently.
    public func isMissing(_ key: String, now: Date = Date()) -> Bool {
        guard key != "unknown-artist", !key.isEmpty, profiles[key] == nil else { return false }
        return notFound[key].map { now.timeIntervalSince($0) >= Self.retryNotFoundAfter } ?? true
    }

    /// Artists who appeared in the library since the last look. The first look only takes stock: an
    /// existing library is never downloaded without being asked for.
    /// With `wanted` false everything counts as seen, so switching the option on later starts from there.
    public mutating func newArtists(in library: Set<String>, wanted: Bool, now: Date = Date()) -> [String] {
        guard let seen = known, wanted else { known = library; return [] }
        let new = library.subtracting(seen)
        let missing = new.filter { isMissing($0, now: now) }
        // artists who left the library count as new if they return; the missing ones are marked by `markSeen`
        known = library.subtracting(missing)
        return missing.sorted()
    }
    public mutating func markSeen(_ key: String) { known?.insert(key) }

    public static func load(_ url: URL) -> ArtistProfileStore {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.seemless.decode(ArtistProfileStore.self, from: $0) } ?? ArtistProfileStore()
    }
    public func save(_ url: URL) throws { try JSONEncoder.seemless.encode(self).write(to: url, options: .atomic) }

    /// Library artists sharing genres with `key`, most shared first (only artists with cached genres).
    public func similarInLibrary(to key: String, libraryKeys: Set<String>, limit: Int = 8) -> [String] {
        guard let g = profiles[key].map({ Set($0.genres.map { $0.lowercased() }) }), !g.isEmpty else { return [] }
        var scored: [(key: String, shared: Int)] = []
        for p in profiles.values where p.key != key && libraryKeys.contains(p.key) {
            let shared = Set(p.genres.map { $0.lowercased() }).intersection(g).count
            if shared > 0 { scored.append((p.key, shared)) }
        }
        scored.sort { a, b in a.shared != b.shared ? a.shared > b.shared : a.key < b.key }
        return scored.prefix(limit).map { $0.key }
    }
}

/// Downloads an artist's profile: MusicBrainz search → artist (+ release groups) → Wikipedia summary.
public struct ArtistInfoFetcher: Sendable {
    public let musicBrainz: MusicBrainzClient
    public let wikipedia: WikipediaClient?
    public init(musicBrainz: MusicBrainzClient, wikipedia: WikipediaClient?) { self.musicBrainz = musicBrainz; self.wikipedia = wikipedia }

    /// `knownMusicBrainzId`: from an earlier recognition or tag, used instead of searching.
    public func fetch(name: String, key: String, knownMusicBrainzId: String? = nil) async throws -> ArtistProfile {
        var id = knownMusicBrainzId, score = 100
        if id == nil {
            let found = try await musicBrainz.searchArtists(name)
            guard let best = found.first(where: { PrimaryArtist.key($0.name) == key }) ?? found.first, best.score >= 70 else { throw OnlineError.notFound }
            id = best.id
            score = PrimaryArtist.key(best.name) == key ? best.score : min(best.score, 80)
        }
        let a = try await musicBrainz.artist(id: id!)
        let rgs = (try? await musicBrainz.releaseGroups(artistId: id!)) ?? []
        var p = ArtistProfile.from(musicBrainz: a, releaseGroups: rgs, key: key, matchScore: score)
        if let w = wikipedia, let q = p.wikidataId, let s = try? await w.summary(wikidataId: q) { p.summary = s; p.sources.append("Wikipedia") }
        return p
    }
}
