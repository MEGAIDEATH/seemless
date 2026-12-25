import Foundation
import SeemlessCore

/// Looks up lyrics on LRCLIB (lrclib.net, a free, open lyrics database with a documented public API)
/// — only when the user has allowed online lyrics, and only the title, artist, album and duration are
/// sent; never audio. Results are cached on the track.
enum OnlineLyrics {
    struct Found { let synced: String?; let plain: String? }

    static func lookup(_ t: Track, http: HttpTransport = URLSessionTransport()) throws -> Found? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [URLQueryItem(name: "track_name", value: t.title), URLQueryItem(name: "artist_name", value: t.artist ?? t.albumArtist ?? ""),
                        URLQueryItem(name: "album_name", value: t.album ?? ""), URLQueryItem(name: "duration", value: String(t.durationMs / 1000))]
        let r = try http.request(method: "GET", url: c.url!.absoluteString, headers: ["Lrclib-Client": "Seemless 1.2.1 (https://github.com/MEGAIDEATH/seemless)"], body: nil, contentType: nil)
        if r.code == 404 { return nil }
        guard r.code == 200, let o = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any] else { throw NetworkError("LRCLIB HTTP \(r.code)") }
        let synced = (o["syncedLyrics"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let plain = (o["plainLyrics"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return synced == nil && plain == nil ? nil : Found(synced: synced, plain: plain)
    }
}
