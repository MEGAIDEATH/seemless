import Foundation

/// A playlist Apple's editors made, the same for everybody: nothing about the user's listening goes into it.
public struct EditorialPlaylist: Codable, Hashable, Sendable, Identifiable {
    /// Apple's identifier ("pl.…").
    public var id: String
    public var name: String
    public var url: String
    /// Any size can be asked for (`artwork(pixels:)`).
    public var artworkURL: String?
    public init(id: String, name: String, url: String, artworkURL: String? = nil) { self.id = id; self.name = name; self.url = url; self.artworkURL = artworkURL }

    public func artwork(pixels: Int) -> String? {
        artworkURL.map { u in
            let sized = u.replacingOccurrences(of: "{w}x{h}", with: "\(pixels)x\(pixels)").replacingOccurrences(of: "{c}", with: "").replacingOccurrences(of: "{f}", with: "jpg")
            return sized.replacingOccurrences(of: #"/\d+x\d+(?=[^/]*$)"#, with: "/\(pixels)x\(pixels)", options: .regularExpression)
        }
    }
}

/// Apple Music's own playlists: which ones are most played (Apple's public feed), and what is in them (the public page a link to
/// the playlist opens in any browser). No account and no key of Apple's is involved.
public struct EditorialPlaylistService: Sendable {
    let client: ITunesDiscoveryClient
    let limiter: RateLimiter
    static let pageHost = "https://music.apple.com"

    public init(_ catalogue: AppleMusicCatalogService, interval: TimeInterval = 2) { client = catalogue.client; limiter = RateLimiter(interval: interval) }

    public struct Contents: Codable, Equatable, Sendable {
        public var songs: [CatalogueItem]
        public var about: String?
        /// The playlist of its moving cover, where it has one.
        public var motion: URL?
    }

    /// The most played playlists of the country, without those users made.
    public func popular(limit: Int = 50) async throws -> [EditorialPlaylist] {
        var get = client.get; get.maxAge = CatalogueAge.charts
        var problem: Error = OnlineError.notFound
        for h in AppleMusicChartService.hosts {
            do {
                let o = try await get.json(URL(string: "https://\(h)/api/v2/\(client.country.lowercased())/music/most-played/\(limit)/playlists.json")!)
                guard let l = Self.list(o) else { throw OnlineError.badResponse("Apple Music charts") }
                return l
            } catch { if Task.isCancelled { throw error }; problem = error }
        }
        throw problem
    }

    /// The songs in Apple's order, complete with lengths and previews.
    public func contents(_ p: EditorialPlaylist) async throws -> Contents {
        guard Self.isId(p.id) else { throw OnlineError.notFound }
        await limiter.wait()
        let (d, code) = try await client.get.http.get(URL(string: "\(Self.pageHost)/\(client.country.lowercased())/playlist/\(p.id)")!, headers: ["Accept": "text/html"])
        if code == 404 { throw OnlineError.notFound }
        guard code == 200 else { throw OnlineError.unavailable("Apple Music", code) }
        let html = String(decoding: d, as: UTF8.self), ids = Self.songIds(html)
        guard !ids.isEmpty else { throw OnlineError.badResponse("Apple Music") }
        return Contents(songs: try await AppleMusicTrackService(client: client).tracks(ids: ids), about: Self.about(html), motion: MotionArtwork.parse(html, .playlist(p.id)))
    }

    static func isId(_ s: String) -> Bool { s.hasPrefix("pl.") && !s.hasPrefix("pl.u-") && s.count < 80 && s.dropFirst(3).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }

    static func list(_ o: Any) -> [EditorialPlaylist]? {
        guard let rows = ((o as? [String: Any])?["feed"] as? [String: Any])?["results"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return rows.compactMap { r in
            guard let id = r["id"] as? String, isId(id), let name = r["name"] as? String, let url = r["url"] as? String, url.hasPrefix(pageHost + "/"), seen.insert(id).inserted else { return nil }
            return EditorialPlaylist(id: id, name: name, url: url, artworkURL: (r["artworkUrl100"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil })
        }
    }

    private static let song = try! NSRegularExpression(pattern: #""(?:https:(?:\\?/){2}music\.apple\.com(?:\\?/)[a-z]{2}(?:\\?/)song(?:\\?/)[^"/\\]{1,200}(?:\\?/)(\d{5,15}))""#)
    private static let lockup = try! NSRegularExpression(pattern: #""kind":"song","identifiers":\{"storeAdamID":"(\d{5,15})""#)

    /// The songs named by the page's description for search engines, or by its own data, whichever knows more.
    static func songIds(_ html: String) -> [Int] {
        func ids(_ r: NSRegularExpression) -> [Int] {
            var seen = Set<Int>()
            return r.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { Range($0.range(at: 1), in: html).flatMap { Int(html[$0]) } }.filter { seen.insert($0).inserted }
        }
        let a = ids(song), b = ids(lockup)
        return Array((a.count > b.count ? a : b).prefix(300))
    }

    private static let meta = try! NSRegularExpression(pattern: #"<script[^>]*type="?application/ld\+json"?[^>]*>(.*?)</script>"#, options: [.dotMatchesLineSeparators])
    /// What the editors wrote. The sentence Apple writes for search engines ("Listen to the … playlist on Apple Music") says nothing.
    static func about(_ html: String) -> String? {
        for m in meta.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range(at: 1), in: html), let o = (try? JSONSerialization.jsonObject(with: Data(html[r].utf8))) as? [String: Any], o["@type"] as? String == "MusicPlaylist",
                  let t = (o["description"] as? String).map(AppleMusicAPI.plain), !t.isEmpty, !t.hasPrefix("Listen to ") else { continue }
            return t
        }
        return nil
    }
}
