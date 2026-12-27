import Foundation

/// An album's description, from the same approved sources as artist information: the artist's
/// MusicBrainz release groups (already known from the artist's profile) give the album's
/// MusicBrainz entry, its Wikidata link gives the Wikipedia article, and the article's summary is
/// the description. Nothing is guessed: no exact title match, or no article, means no description.
public struct AlbumInfo: Codable, Equatable, Sendable {
    public var releaseGroupId: String
    public var firstReleaseDate: String?
    public var summary: WikiSummary?
}

public struct AlbumInfoFetcher: Sendable {
    public let musicBrainz: MusicBrainzClient
    public let wikipedia: WikipediaClient
    public init(musicBrainz: MusicBrainzClient, wikipedia: WikipediaClient) { self.musicBrainz = musicBrainz; self.wikipedia = wikipedia }

    public func fetch(artistMusicBrainzId: String, album: String) async throws -> AlbumInfo {
        let groups = try await musicBrainz.releaseGroups(artistId: artistMusicBrainzId)
        guard let g = Self.match(album, in: groups), let id = g["id"] as? String else { throw OnlineError.notFound }
        var info = AlbumInfo(releaseGroupId: id, firstReleaseDate: g["first-release-date"] as? String)
        if let q = try await musicBrainz.wikidataId(releaseGroup: id) { info.summary = try? await wikipedia.summary(wikidataId: q) }
        return info
    }

    /// The release group whose title is the album's, ignoring edition words in brackets
    /// ("Deluxe Edition", "Remastered", "Expanded"…) and letter case; nil when none or several differ.
    static func match(_ album: String, in groups: [[String: Any]]) -> [String: Any]? {
        let want = core(album)
        guard !want.isEmpty else { return nil }
        let hits = groups.filter { core($0["title"] as? String ?? "") == want }
        let ids = Set(hits.compactMap { $0["id"] as? String })
        return ids.count == 1 ? hits.first : nil
    }

    static func core(_ title: String) -> String {
        let edition = try! NSRegularExpression(pattern: "\\s*[\\(\\[][^\\)\\]]*(deluxe|edition|remaster|expanded|anniversary|bonus|version)[^\\)\\]]*[\\)\\]]", options: [.caseInsensitive])
        let s = edition.stringByReplacingMatches(in: title, range: NSRange(title.startIndex..., in: title), withTemplate: "")
        return TextKey.fold(s)
    }
}

extension MusicBrainzClient {
    /// The Wikidata item linked from a release group, if any.
    public func wikidataId(releaseGroup id: String) async throws -> String? {
        let u = URL(string: Self.base + "release-group/\(enc(id))?fmt=json&inc=url-rels")!
        guard let o = try await get.json(u) as? [String: Any] else { throw OnlineError.badResponse("MusicBrainz") }
        for r in (o["relations"] as? [[String: Any]]) ?? [] where (r["type"] as? String) == "wikidata" {
            if let u = (r["url"] as? [String: Any])?["resource"] as? String { return u.components(separatedBy: "/").last }
        }
        return nil
    }
}
