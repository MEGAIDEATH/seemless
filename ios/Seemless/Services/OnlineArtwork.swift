import Foundation
import UIKit
import SeemlessCore

/// Finds missing cover art on MusicBrainz and the Cover Art Archive, as the Android app does — only
/// when the user allowed online artwork. Album and artist (or title and artist) are sent; never audio.
/// MusicBrainz asks for at most one request per second, which is respected.
enum OnlineArtwork {
    private static let lock = NSLock()
    private static var lastRequest = Date.distantPast

    static func find(title: String, artist: String?, album: String?) -> Data? {
        lock.lock(); defer { lock.unlock() }
        let wait = 1.1 - Date().timeIntervalSince(lastRequest)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        lastRequest = Date()
        let a = (artist ?? "").replacingOccurrences(of: "\"", with: "")
        if let album, !album.isEmpty {
            let q = "release:\"\(album.replacingOccurrences(of: "\"", with: ""))\" AND artist:\"\(a)\""
            guard let json = get("https://musicbrainz.org/ws/2/release/?fmt=json&limit=5&query=" + enc(q)),
                  let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let releases = o["releases"] as? [[String: Any]] else { return nil }
            for r in releases where (r["score"] as? Int ?? 0) >= 90 && (r["title"] as? String)?.caseInsensitiveCompare(album) == .orderedSame {
                if let id = r["id"] as? String, let img = cover(id) { return img }
            }
        } else {
            let q = "recording:\"\(title.replacingOccurrences(of: "\"", with: ""))\" AND artist:\"\(a)\""
            guard let json = get("https://musicbrainz.org/ws/2/recording/?fmt=json&limit=5&query=" + enc(q)),
                  let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let recs = o["recordings"] as? [[String: Any]] else { return nil }
            for r in recs where (r["score"] as? Int ?? 0) >= 90 && (r["title"] as? String)?.caseInsensitiveCompare(title) == .orderedSame {
                for rel in ((r["releases"] as? [[String: Any]]) ?? []).prefix(3) { if let id = rel["id"] as? String, let img = cover(id) { return img } }
            }
        }
        return nil
    }

    private static func cover(_ releaseId: String) -> Data? {
        guard let d = get("https://coverartarchive.org/release/\(releaseId)/front-500"), UIImage(data: d) != nil else { return nil }
        return d
    }

    private static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    private static func get(_ url: String) -> Data? {
        guard !BatterySaver.isOn, let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 10)
        req.setValue("Seemless/1.2.1 (iOS music player; local artwork lookup; https://github.com/MEGAIDEATH/seemless)", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200 { out = d }
            sem.signal()
        }.resume()
        sem.wait()
        return out
    }
}

extension LibraryModel {
    /// Looks up artwork for songs without any (online, with permission). Calls `done` with how many were found.
    func fetchMissingArtwork(_ ids: [UUID], done: @escaping (Int) -> Void) {
        guard settings.onlineArtwork else { done(0); return }
        let wanted = ids.compactMap(track).filter { !$0.hasArtwork }
        let dir = store.artworkDirectory
        DispatchQueue.global(qos: .utility).async {
            var found: [UUID] = []
            var byAlbum: [String: Data?] = [:]
            for t in wanted {
                let key = (t.album ?? "") + "\u{1}" + (t.albumArtist ?? t.artist ?? "")
                let data: Data?
                if let cached = byAlbum[key], t.album != nil { data = cached } else {
                    data = OnlineArtwork.find(title: t.title, artist: t.albumArtist ?? t.artist, album: t.album)
                    if t.album != nil { byAlbum[key] = data }
                }
                if let data, (try? data.write(to: dir.appendingPathComponent("\(t.id.uuidString).img"), options: .atomic)) != nil { found.append(t.id) }
            }
            DispatchQueue.main.async {
                for id in found { self.update(id) { $0.hasArtwork = true } }
                done(found.count)
            }
        }
    }
}
