import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SeemlessCore

/// Asks the real services (Apple's catalogue, Audius, the Internet Archive) and downloads real files.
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

    /// "Ready to Download": the songs offered there can really be fetched.
    func testFreeMusicCanBeDownloaded() async throws {
        let s = FreeMusicService(http: Web(), cache: nil, version: "test")
        let popular = (try? await s.popularSongs(limit: 10)) ?? [], releases = (try? await s.releases(limit: 10)) ?? []
        say("free music: \(popular.count) songs, \(releases.count) releases")
        for p in popular.prefix(2) {
            let (d, r) = try await fetch(p.candidate.url, range: "bytes=0-4095")
            say("  \(p.item.name) by \(p.item.artist ?? "?"): \(r.statusCode) \(r.mimeType ?? "?") \(d.count) bytes")
        }
        for x in releases.prefix(2) {
            let l = try await s.songs(of: x)
            say("  \(x.title) by \(x.artist): \(l.count) songs")
            if let f = l.first { let (d, r) = try await fetch(f.candidate.url, range: "bytes=0-4095"); say("    \(f.item.name): \(r.statusCode) \(r.mimeType ?? "?") \(d.count) bytes") }
        }
        XCTAssertTrue(!popular.isEmpty || !releases.isEmpty, "at least one source offers free music")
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

    /// Per artist: the discography in the catalogue, what the sources offer, and what matches.
    func testDiscographiesAndRealDownloads() async throws {
        let apple = ITunesDiscoveryClient(http: Web(), cache: nil, country: "US")
        let resolver = AudioSourceResolver([AudiusSource(http: Web(), cache: nil), InternetArchiveSource(http: Web(), cache: nil, version: "test")])
        var matched: [DownloadPlan.Entry] = []
        let names = (ProcessInfo.processInfo.environment["SEEMLESS_LIVE_ARTISTS"] ?? "Broke For Free,Chris Zabriskie,Jahzzar,RAC,deadmau5,Skrillex,Taylor Swift,The Weeknd").split(separator: ",").map(String.init)
        for name in names {
            do {
                let raw = try await Web().get(URL(string: "https://itunes.apple.com/search?media=music&entity=musicArtist&limit=5&term=" + enc(name))!, headers: [:])
                let rows = ((try JSONSerialization.jsonObject(with: raw.0) as? [String: Any])?["results"] as? [[String: Any]]) ?? []
                guard let id = rows.first(where: { PrimaryArtist.key($0["artistName"] as? String ?? "") == PrimaryArtist.key(name) })?["artistId"] as? Int else { say("\(name): not in the catalogue"); continue }
                let albums = Array(try await apple.discography(id).prefix(30))
                var songs: [CatalogueItem] = []
                for b in ITunesDiscoveryClient.batches(albums) { songs += try await apple.albumSongs(b) }
                let listed = albums.reduce(0) { $0 + ($1.trackCount ?? 0) }
                say("\(name): the catalogue lists \(listed) tracks on them and returned \(songs.count)")
                let a = try await resolver.candidates(for: songs)
                let p = DownloadPlan.make(scope: .artist, title: name, songs: songs, candidates: a.candidates, unreachable: a.unreachable, owned: OwnedSongs(), queue: DownloadQueue())
                let by = Dictionary(grouping: a.candidates, by: \.sourceName).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
                say("\(name): \(albums.count) releases, \(p.songCount) songs; offered files: \(by.isEmpty ? "none" : by); matched \(p.available.count)" + (a.unreachable.isEmpty ? "" : "; not reachable: \(a.unreachable)"))
                for e in p.available.prefix(4) { let c = e.candidate!; say("  + \(e.item.name) [\(e.item.album ?? "")] <- \(c.sourceName) \(c.kind?.label ?? "?") \(c.title) [\(c.album ?? "")] \(c.durationMs ?? 0)/\(e.item.durationMs ?? 0) \(c.license ?? "")") }
                // offered files that did not match, to judge the rules
                let used = Set(p.available.compactMap { $0.candidate?.id })
                for c in a.candidates.filter({ !used.contains($0.id) }).prefix(4) {
                    let near = songs.first { SongTitle($0.name, artist: $0.artist).base == SongTitle(c.title, artist: c.artist).base }
                    var why = "title not in these releases"
                    if let near, case .rejected(let r) = TrackMatchingService.compare(near, with: c) { why = "\(r) (\(c.durationMs ?? 0) vs \(near.durationMs ?? 0))" } else if near != nil { why = "another file was better" }
                    say("  - \(c.sourceName) \(c.title) [\(c.album ?? "")]: \(why)")
                }
                matched += p.available.prefix(1)
            } catch { say("\(name): FAILED \(error)") }
        }
        say("downloading \(min(4, matched.count)) matched files")
        for e in matched.prefix(4) {
            let c = e.candidate!
            let (part, pr) = try await fetch(c.url, range: "bytes=100-199")
            say("  range request: HTTP \(pr.statusCode), \(part.count) bytes, from \(pr.url?.host ?? "")")
            let (d, r) = try await fetch(c.url)
            let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try d.write(to: u); defer { try? FileManager.default.removeItem(at: u) }
            let check = DownloadCheck.file(u, expected: c)
            say("  \(e.item.name): HTTP \(r.statusCode), \(d.count) bytes, expected \(c.fileSize ?? -1), CRC \(c.crc32 == nil ? "not given" : "given"), check: \(check)")
            if case .failure(let f) = check { XCTFail("\(e.item.name): \(f)") }
        }
        XCTAssertFalse(matched.isEmpty, "no source had a single song")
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

    /// Popular songs on Audius that their artists offer for download: is the file really given out, and
    /// does the catalogue know the same recording?
    func testAudiusDownloads() async throws {
        let raw = try await Web().get(URL(string: "https://api.audius.co/v1/tracks/trending?time=allTime&limit=100&app_name=Seemless")!, headers: [:])
        let rows = ((try JSONSerialization.jsonObject(with: raw.0) as? [String: Any])?["data"] as? [[String: Any]]) ?? []
        let open = rows.compactMap(AudiusSource.candidate)
        say("Audius: \(rows.count) popular songs, \(rows.filter { ($0["is_downloadable"] as? Bool) == true }.count) marked downloadable, \(open.count) usable")
        let apple = ITunesDiscoveryClient(http: Web(), cache: nil, country: "US")
        for c in open.prefix(8) {
            let hit = try? await apple.findSong(title: c.title, artist: c.artist, durationMs: c.durationMs)
            say("  \(c.artist) - \(c.title) \(c.durationMs ?? 0) \(c.kind?.label ?? "?"): " + (hit.map { "catalogue \($0.durationMs ?? 0), \(TrackMatchingService.compare($0, with: c))" } ?? "not in the catalogue"))
        }
        guard let c = open.first(where: { $0.kind == .mp3 }) ?? open.first else { throw XCTSkip("nothing offered") }
        let (part, pr) = try await fetch(c.url, range: "bytes=100-199")
        say("  range request: HTTP \(pr.statusCode), \(part.count) bytes, from \(pr.url?.host ?? "")")
        let (d, r) = try await fetch(c.url)
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try d.write(to: u); defer { try? FileManager.default.removeItem(at: u) }
        say("  \(c.title): HTTP \(r.statusCode), \(d.count) bytes, type \(AudioSniffer.examine(u))")
        XCTAssertEqual(r.statusCode, 200)
    }
}
