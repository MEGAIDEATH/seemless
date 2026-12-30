import Foundation

/// Moving covers of albums and moving pictures of artists. Apple's public page of an album or artist (the one a link
/// opens in any browser) names the short, silent clip it shows; no account and no key of Apple's is involved. The clip is saved
/// once, as one MP4 file, and then plays without a connection. Protected videos are never touched.
public struct MotionArtwork: Sendable {
    public enum Subject: Hashable, Sendable {
        case album(Int), artist(Int), playlist(String)
        var path: String { switch self { case .album(let i): return "album/\(i)"; case .artist(let i): return "artist/\(i)"; case .playlist(let i): return "playlist/\(i)" } }
        /// The file's name without its ending.
        public var name: String { switch self { case .album(let i): return "album-\(i)"; case .artist(let i): return "artist-\(i)"; case .playlist(let i): return "playlist-\(i)" } }
    }
    let http: HTTPFetching
    let limiter: RateLimiter
    let country: String
    /// Larger clips are not worth the space.
    static let largest = 24 << 20

    public init(http: HTTPFetching, country: String = "US", interval: TimeInterval = 2) {
        self.http = http; limiter = RateLimiter(interval: interval)
        let c = country.lowercased()
        self.country = c.count == 2 && c.allSatisfy { $0.isASCII && $0.isLetter } ? c : "us"
    }

    /// The playlist of the clip on the page, or nil when there is none.
    public func address(_ s: Subject) async throws -> URL? {
        await limiter.wait()
        let page = URL(string: "https://music.apple.com/\(country)/\(s.path)")!
        let (d, code) = try await http.get(page, headers: ["Accept": "text/html"])
        if code == 404 { return nil }
        guard code == 200 else { throw OnlineError.unavailable("Apple Music", code) }
        return Self.parse(String(decoding: d, as: UTF8.self), s)
    }

    /// The clip as one MP4 file, sharp at `pixels` across. Nil when it cannot be saved (protected, too large).
    public func clip(_ playlist: URL, pixels: Int = 720) async throws -> Data? {
        func text(_ u: URL) async throws -> String {
            let (d, code) = try await http.get(u, headers: [:])
            guard code == 200 else { throw OnlineError.unavailable("Apple Music", code) }
            return String(decoding: d, as: UTF8.self)
        }
        guard let v = VideoPlaylist.choose(VideoPlaylist.variants(try await text(playlist), at: playlist), pixels: pixels),
              let pieces = VideoPlaylist.pieces(try await text(v.url), at: v.url) else { return nil }
        guard pieces.reduce(0, { $0 + ($1.range?.count ?? 0) }) <= Self.largest else { return nil }
        var out = Data()
        for p in pieces {
            try Task.checkCancellation()
            let (d, code) = try await http.get(p.url, headers: p.range.map { ["Range": "bytes=\($0.lowerBound)-\($0.upperBound - 1)"] } ?? [:])
            switch (code, p.range) {
            case (206, let r?) where d.count == r.count: out += d
            case (200, nil): out += d
            // a server that sends the whole file all the same
            case (200, let r?) where d.count >= r.upperBound: out += d.dropFirst(r.lowerBound).prefix(r.count)
            default: throw OnlineError.unavailable("Apple Music", code)
            }
            guard out.count <= Self.largest else { return nil }
        }
        // an MP4 file starts with its type
        return out.count > 16 && out[out.startIndex + 4..<out.startIndex + 8] == Data("ftyp".utf8) ? out : nil
    }

    private static let named = try! NSRegularExpression(pattern: #""(motion\w+)":\{"previewFrame":.{0,2000}?"video":"(https:[^"]{1,300}?\.m3u8)""#, options: [.dotMatchesLineSeparators])
    private static let shown = try! NSRegularExpression(pattern: #"<amp-ambient-video[^>]*editorial-video--cover[^>]*\ssrc="(https:[^"]{1,300}?\.m3u8)""#)

    /// Square ones first: that is how covers are shown.
    static func parse(_ html: String, _ s: Subject) -> URL? {
        let all = NSRange(html.startIndex..., in: html)
        var by: [String: String] = [:]
        for m in named.matches(in: html, range: all) {
            guard let k = Range(m.range(at: 1), in: html), let u = Range(m.range(at: 2), in: html) else { continue }
            if by[String(html[k])] == nil { by[String(html[k])] = String(html[u]) }
        }
        var found: String?
        switch s {
        case .album:
            found = by["motionDetailSquare"] ?? by["motionSquareVideo1x1"] ?? shown.firstMatch(in: html, range: all).flatMap { Range($0.range(at: 1), in: html) }.map { String(html[$0]) }
        case .playlist:
            // the tall one is made for the top of a phone's page
            found = by["motionDetailTall"] ?? by["motionTallVideo3x4"] ?? by["motionDetailSquare"] ?? by["motionSquareVideo1x1"] ?? shown.firstMatch(in: html, range: all).flatMap { Range($0.range(at: 1), in: html) }.map { String(html[$0]) }
        case .artist:
            // the page also shows releases, and their covers are not the artist
            found = by["motionArtistSquare1x1"] ?? by["motionArtistFullscreen16x9"] ?? by["motionArtistWide16x9"]
        }
        guard let t = found?.replacingOccurrences(of: #"\/"#, with: "/").replacingOccurrences(of: #"\u002F"#, with: "/"),
              let u = URL(string: t), u.scheme == "https", u.host?.hasSuffix(".apple.com") == true else { return nil }
        return u
    }
}
