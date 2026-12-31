import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SeemlessCore

/// Asks the real services (Apple's catalogue, MusicBrainz, ListenBrainz).
/// Only with SEEMLESS_LIVE=1, since results depend on services nobody here controls: the "sources" job
/// of ios.yml runs it. Lines that start with LIVE are the report.
final class LiveSourceTests: XCTestCase {
    #if os(Linux)
    /// A connection the server closed must not end the whole test program (it does with Linux's URLSession).
    override class func setUp() { signal(SIGPIPE, SIG_IGN); setvbuf(stdout, nil, _IOLBF, 0) }
    #endif
    private struct Web: HTTPFetching {
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
            var r = URLRequest(url: url, timeoutInterval: 30)
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            return try await withCheckedThrowingContinuation { c in
                URLSession.shared.dataTask(with: r) { d, a, e in
                    if let e { c.resume(throwing: e) } else { c.resume(returning: (d ?? Data(), (a as? HTTPURLResponse)?.statusCode ?? 0)) }
                }.resume()
            }
        }
    }
    /// The first bytes only, or the whole file; answers with the final server, the status and whether ranges work.
    private func fetch(_ s: String, range: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: s)!, timeoutInterval: 120)
        r.setValue(SeemlessClient.userAgent(version: "test"), forHTTPHeaderField: "User-Agent")
        if let range { r.setValue(range, forHTTPHeaderField: "Range") }
        return try await withCheckedThrowingContinuation { c in
            URLSession.shared.dataTask(with: r) { d, a, e in
                if let e { c.resume(throwing: e) } else { c.resume(returning: (d ?? Data(), a as! HTTPURLResponse)) }
            }.resume()
        }
    }
    private func say(_ s: String) { print("LIVE " + s) }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SEEMLESS_LIVE"] == "1", "asks real services")
    }

    /// Apple's own playlists: the feed, the page of each, its songs and its moving cover.
    func testEditorialPlaylists() async throws {
        let s = EditorialPlaylistService(AppleMusicCatalogService(http: Web(), cache: nil, country: "US"))
        let l: [EditorialPlaylist]
        do { l = try await s.popular() } catch { say("playlists feed failed: \(error)"); return }
        say("playlists: \(l.count): " + l.prefix(20).map { "\($0.name) [\($0.id)]" }.joined(separator: " | ")); if let a = l.first?.artwork(pixels: 1200) { let (d, r) = try await fetch(a); say("  artwork \(r.statusCode) \(d.count) bytes \(a)") }
        for p in l.prefix(6) {
            do {
                let (d, r) = try await fetch("https://music.apple.com/us/playlist/\(p.id)"), html = String(decoding: d, as: UTF8.self)
                say("\(p.name): page \(r.statusCode), \(d.count) bytes, ids \(EditorialPlaylistService.songIds(html).count), about \(EditorialPlaylistService.about(html)?.prefix(80) ?? "none")")
                let keys = Set(html.components(separatedBy: "\"motion").dropFirst().map { "motion" + $0.prefix { $0 != "\"" } }); say("  motion keys \(keys.sorted())")
                for mark in ["storeAdamID", "MusicPlaylist", "/song/"] { if let x = html.range(of: mark) { say("  \(mark): " + html[(html.index(x.lowerBound, offsetBy: -120, limitedBy: html.startIndex) ?? html.startIndex)...].prefix(420).replacingOccurrences(of: "\n", with: " ")) } }
                let c = try await s.contents(p)
                say("  songs \(c.songs.count), previews \(c.songs.filter { $0.previewURL != nil }.count), motion \(c.motion?.absoluteString ?? "none"): " + c.songs.prefix(4).map(\.name).joined(separator: " | "))
                if let m = c.motion { let v = try await MotionArtwork(http: Web(), interval: 0).clip(m, pixels: 720); say("  clip \(v?.count ?? 0) bytes") }
            } catch { say("\(p.name) failed: \(error)") }
        }
    }

    /// New artists by genre, and Apple's 30-second previews with the tempo measured from their first bytes.
    func testGenreArtistsAndPreviews() async throws {
        let apple = ITunesDiscoveryClient(http: Web(), cache: nil, country: "US")
        for g in ["R&B/Soul", "Hip-Hop/Rap", "Ambient"] {
            do {
                let s = try await apple.songs(genre: g)
                say("genre \(g): \(s.count) songs, \(s.filter { $0.previewURL != nil }.count) previews, genres \(Set(s.compactMap(\.genre)).sorted().prefix(6)); artists: " + SimilarArtist.ofGenre(s, of: "Nobody", genres: [g], limit: 12).map(\.name).joined(separator: ", "))
                if let p = s.compactMap(\.previewURL).first { let (d, r) = try await fetch(p); say("  preview \(r.statusCode) \(r.mimeType ?? "?") \(d.count) bytes") }
            } catch { say("genre \(g) failed: \(error)") }
        }
    }

    /// The artist page's sources: picture on Apple Music, popular songs, similar artists.
    func testArtistPageSources() async throws {
        let apple = ITunesDiscoveryClient(http: Web(), cache: nil, country: "US")
        let pictures = AppleArtistPictures(http: Web(), cache: nil, country: "US")
        for name in ["The Weeknd", "Taylor Swift", "Broke For Free"] {
            guard let id = try? await apple.artistId(name) else { say("\(name): no identifier"); continue }
            do {
                let p = try await pictures.picture(artistId: id)
                say("\(name) (\(id)): picture \(p ?? "none")")
                if let u = p.flatMap({ AppleArtistPictures.url($0, width: 1200, height: 1200) }) { let (d, r) = try await fetch(u.absoluteString); say("  \(r.statusCode) \(r.mimeType ?? "?") \(d.count) bytes") }
            } catch { say("\(name): picture failed: \(error)") }
            if let s = try? await apple.songs(artistIds: [id], perArtist: 8, newest: false) { say("  popular: " + s.map(\.name).joined(separator: " | ")) }
            if let s = try? await apple.songs(artistIds: [id], perArtist: 8) { say("  newest: " + s.map { "\($0.name) \($0.releaseDate?.prefix(10) ?? "")" }.joined(separator: " | ")) }
        }
        let similar = ListenBrainzSimilar(http: Web(), cache: nil, version: "test")
        for (n, id) in [("The Weeknd", "c8b03190-306c-4120-bb0b-6f2ebfc06ea9"), ("Taylor Swift", "20244d07-534f-4eff-b4d4-930878889970")] {
            do { say("similar to \(n): " + (try await similar.similar(to: id)).map(\.name).joined(separator: ", ")) } catch { say("similar to \(n) failed: \(error)") }
        }
    }

    /// The catalogue as New shows it: charts, search, a discography by kind, and the credits added to it.
    func testAppleMusicCatalogue() async throws {
        let c = AppleMusicCatalogService(http: Web(), cache: nil, country: "US")
        for kind in [CatalogueItem.Kind.track, .album] {
            do {
                let l = try await c.charts.mostPlayed(kind, limit: 25)
                say("chart of \(kind.rawValue)s: \(l.count), complete \(l.filter { kind == .track ? $0.durationMs != nil : $0.trackCount != nil }.count): " + l.prefix(3).map { "\($0.name) by \($0.artist ?? "?")" }.joined(separator: " | "))
            } catch { say("chart of \(kind.rawValue)s FAILED \(error)") }
        }
        for kind in [CatalogueItem.Kind.track, .album, .artist] {
            do { let p = try await c.search.search("the weeknd", kind: kind); say("search for \(kind.rawValue)s: \(p.items.count), more: \(p.mayHaveMore): " + p.items.prefix(3).map(\.name).joined(separator: " | ")) } catch { say("search for \(kind.rawValue)s FAILED \(error)") }
        }
        let credits = MusicMetadataResolver(client: MusicBrainzClient(getter: PoliteGetter(name: "MusicBrainz", http: Web(), cache: nil, limiter: RateLimiter(interval: 1.5),
            headers: ["User-Agent": SeemlessClient.userAgent(version: "test"), "Accept": "application/json"], retries: 5)))   // GitHub's machines share their addresses, so it is often busy
        for name in ["The Weeknd", "Pink Floyd", "Broke For Free"] {
            do {
                guard let id = try await c.artists.identifier(name) else { say("\(name): not found"); continue }
                let d = try await c.discographies.discography(id, name: name)
                say("\(name): complete \(d.isComplete), " + d.groups.map { "\($0.releases.count) \($0.type.plural)" }.joined(separator: ", "))
                guard let a = d.releases([.album]).last else { continue }
                let songs = try await c.albums.songs(a.albumId ?? 0), k = try await credits.credits(for: songs)
                say("  \(a.name) (\(a.releaseDate?.prefix(10) ?? "")): credits for \(k.count) of \(songs.count) songs")
                if let s = songs.first(where: { k[$0.id] != nil }), let x = k[s.id] {
                    say("  \(s.name): song \(s.releaseDate?.prefix(10) ?? "") edition \(s.albumReleaseDate?.prefix(10) ?? "") original \(x.originalDate ?? "?"), ISRC \(x.isrcs), label \(x.label ?? "?"), UPC \(x.upc ?? "?"), composers \(x.composers), producers \(x.producers)")
                }
            } catch { say("\(name): FAILED \(error)") }
        }
    }

    /// Releases for which the catalogue returns fewer songs than it says they have: asked together and alone.
    func testShortAlbums() async throws {
        let apple = ITunesDiscoveryClient(http: Web(), cache: nil, country: "US")
        for name in ["The Weeknd", "Skrillex"] {
            guard let id = try await apple.artistId(name) else { say("\(name): not found"); continue }
            let all = try await apple.discography(id), albums = Array(all.prefix(30))
            var got: [Int: Int] = [:]
            for b in ITunesDiscoveryClient.batches(albums) { for s in try await apple.albumSongs(b) { got[s.albumId ?? 0, default: 0] += 1 } }
            let short = albums.filter { (got[$0.albumId ?? 0] ?? 0) < ($0.trackCount ?? 0) }
            say("SHORT \(name): \(all.count) releases in all, \(short.count) of 30 short")
            for a in short.prefix(5) {
                let raw = try await Web().get(URL(string: "https://itunes.apple.com/lookup?id=\(a.albumId!)&entity=song&limit=200&country=US")!, headers: [:])
                let rows = ((try JSONSerialization.jsonObject(with: raw.0) as? [String: Any])?["results"] as? [[String: Any]]) ?? []
                let kinds = Dictionary(grouping: rows) { "\($0["wrapperType"] ?? "?")/\($0["kind"] ?? "-")" }.map { "\($0.key) \($0.value.count)" }.sorted()
                say("SHORT   \(a.name): says \(a.trackCount ?? 0), together \(got[a.albumId!] ?? 0), alone \(kinds)")
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }


    /// Moving covers: the public pages name them, and the clips can be saved.
    func testMotionArtwork() async throws {
        let m = MotionArtwork(http: Web(), interval: 0.5)
        for s in [MotionArtwork.Subject.album(1499378108), .album(1649434004)] {
            do {
                guard let u = try await m.address(s) else { say("motion \(s.name): none"); continue }
                let (d, _) = try await Web().get(u, headers: [:]); let v = VideoPlaylist.variants(String(decoding: d, as: UTF8.self), at: u)
                say("motion \(s.name): " + v.map { "\($0.width)x\($0.height) \($0.bandwidth / 1000)k \($0.codecs)" }.joined(separator: "; "))
                let c = try await m.clip(u); say("  clip \(c?.count ?? 0) bytes")
                XCTAssertNotNil(c)
            } catch { say("motion \(s.name) failed: \(error)") }
        }
        for id in [159260351, 479756766, 1065981054, 271256, 883131348, 979458609, 412778295, 1126808565, 1031397873, 1419227, 320569549, 368183298, 5468295, 657515, 358714030] {
            guard let (d, code) = try? await Web().get(URL(string: "https://music.apple.com/us/artist/\(id)")!, headers: ["Accept": "text/html"]) else { continue }
            let h = String(decoding: d, as: UTF8.self), re = try NSRegularExpression(pattern: "\"(motion\\w+|\\w*[vV]ideoArtwork)\":.{0,60}")
            let hits = Set(re.matches(in: h, range: NSRange(h.startIndex..., in: h)).map { String(h[Range($0.range, in: h)!]) })
            say("artist \(id) \(code) m3u8 \(h.components(separatedBy: ".m3u8").count - 1): \(MotionArtwork.parse(h, .artist(id))?.absoluteString ?? "-") \(hits.sorted().prefix(4))")
        }
    }
}
