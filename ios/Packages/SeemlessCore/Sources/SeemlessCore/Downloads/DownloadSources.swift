import Foundation

/// A service whose rights holders allow full-length downloads. An adapter only lists files that may be
/// downloaded by anyone, without an account and without working around any restriction.
///
/// Sources get the artist's name and nothing else; matching against the catalogue happens on the device.
public protocol DownloadSource: Sendable {
    var id: String { get }
    var name: String { get }
    /// Every downloadable file by this artist, most relevant to `wanted` first where the number is limited.
    func recordings(artist: String, wanted: [CatalogueItem]) async throws -> [SourceCandidate]
}

// MARK: - Audius

/// Audius: artists publish there themselves and decide per song whether it may be downloaded. Used are
/// only public songs with downloads turned on and no condition attached (`is_downloadable`, not gated),
/// from accounts Audius has verified, because anybody can open an account under an artist's name.
public struct AudiusSource: DownloadSource {
    public let id = "audius"
    public let name = "Audius"
    static let base = "https://api.audius.co/v1"
    static let app = "app_name=Seemless"
    let get: PoliteGetter
    var pageSize = 100
    var maxPages = 10

    public init(http: HTTPFetching, cache: ResponseCache?) {
        var g = PoliteGetter(name: "Audius", http: http, cache: cache, limiter: RateLimiter(interval: 0.3), headers: ["Accept": "application/json"])
        g.maxAge = 86_400
        get = g
    }
    init(getter: PoliteGetter) { get = getter }

    public func recordings(artist: String, wanted: [CatalogueItem]) async throws -> [SourceCandidate] {
        let users = try await rows("\(Self.base)/users/search?query=\(enc(artist))&limit=20&\(Self.app)")
        var out: [SourceCandidate] = []
        for u in users where Self.isArtist(u, artist) {
            guard let uid = u["id"] as? String else { continue }
            for page in 0..<maxPages {
                let list = try await rows("\(Self.base)/users/\(enc(uid))/tracks?limit=\(pageSize)&offset=\(page * pageSize)&\(Self.app)")
                out += list.compactMap(Self.candidate)
                if list.count < pageSize { break }
            }
        }
        return out
    }

    private func rows(_ s: String) async throws -> [[String: Any]] {
        guard let u = URL(string: s), let o = try await get.json(u) as? [String: Any], let d = o["data"] as? [[String: Any]] else { throw OnlineError.badResponse(name) }
        return d
    }

    static func isArtist(_ u: [String: Any], _ artist: String) -> Bool {
        (u["is_verified"] as? Bool) == true && (u["is_deactivated"] as? Bool) != true && PrimaryArtist.key(u["name"] as? String ?? "") == PrimaryArtist.key(artist)
    }

    static func candidate(_ t: [String: Any]) -> SourceCandidate? {
        func flag(_ k: String) -> Bool { (t[k] as? Bool) == true }
        guard let id = t["id"] as? String, let title = t["title"] as? String, let user = t["user"] as? [String: Any], let artist = user["name"] as? String,
              (user["is_verified"] as? Bool) == true,
              flag("is_downloadable"), !flag("is_download_gated"), !flag("is_stream_gated"), !flag("is_unlisted"), !flag("is_delete"),
              (t["is_available"] as? Bool) != false, ((t["access"] as? [String: Any])?["download"] as? Bool) != false,
              // parts of a song (stems) are not songs
              !(t["stem_of"] is [String: Any]) else { return nil }
        // Audius gives out the file the artist uploaded where it still has it, else its MP3 of it
        var kind: AudioKind? = .mp3
        if flag("is_original_available") || (t["orig_file_cid"] as? String)?.isEmpty == false {
            kind = (t["orig_filename"] as? String).flatMap(AudioKind.init(fileName:))
        }
        let seconds = (t["duration"] as? Int) ?? (t["duration"] as? Double).map { Int($0) } ?? 0
        let art = t["artwork"] as? [String: Any]
        let link = (t["permalink"] as? String).map { "https://audius.co" + ($0.hasPrefix("/") ? $0 : "/" + $0) }
        var c = SourceCandidate(source: "audius", sourceName: "Audius", itemId: id, title: title, artist: artist,
                               album: (t["album_backlink"] as? [String: Any])?["playlist_name"] as? String,
                               durationMs: seconds > 0 ? Int64(seconds) * 1000 : nil, isrc: t["isrc"] as? String, kind: kind,
                               url: "\(base)/tracks/\(enc(id))/download?\(app)",
                               license: (t["license"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Download allowed by the artist",
                               pageURL: link, artworkURL: (art?["1000x1000"] ?? art?["480x480"]) as? String)
        switch (t["parental_warning_type"] as? String)?.lowercased().filter(\.isLetter) {
        case "explicit": c.explicit = true
        case "explicitcontentedited", "notexplicit": c.explicit = false
        default: break
        }
        return c
    }
}

// MARK: - Internet Archive

/// The Internet Archive's curated music collections: releases of net labels and the Free Music Archive,
/// published under Creative Commons licences or in the public domain. General uploads are left out,
/// since anyone can attach a free licence to music that is not theirs. Concert recordings (Live Music
/// Archive) are left out too: they are never the recording a catalogue entry describes.
public struct InternetArchiveSource: DownloadSource {
    public let id = "internet-archive"
    public let name = "Internet Archive"
    static let collections = ["netlabels", "freemusicarchive"]
    let get: PoliteGetter
    /// Releases looked into for one artist (each costs a request).
    var maxItems = 40

    public init(http: HTTPFetching, cache: ResponseCache?, version: String) {
        var g = PoliteGetter(name: "Internet Archive", http: http, cache: cache, limiter: RateLimiter(interval: 0.5),
                             headers: ["User-Agent": SeemlessClient.userAgent(version: version), "Accept": "application/json"])
        g.maxAge = 7 * 86_400
        get = g
    }
    init(getter: PoliteGetter) { get = getter }

    static func searchURL(_ artist: String) -> URL {
        let q = "mediatype:audio AND collection:(\(collections.joined(separator: " OR "))) AND creator:\(luceneQuoted(artist))"
        let fields = ["identifier", "title", "creator", "licenseurl", "collection"].map { "fl%5B%5D=\($0)" }.joined(separator: "&")
        return URL(string: "https://archive.org/advancedsearch.php?q=\(enc(q))&\(fields)&rows=200&page=1&output=json")!
    }

    public func recordings(artist: String, wanted: [CatalogueItem]) async throws -> [SourceCandidate] {
        guard let o = try await get.json(Self.searchURL(artist)) as? [String: Any], let r = o["response"] as? [String: Any], let docs = r["docs"] as? [[String: Any]] else {
            throw OnlineError.badResponse(name)
        }
        let albums = Set(wanted.compactMap { $0.album.map(TrackMatchingService.albumKey) } + wanted.map { TrackMatchingService.albumKey($0.name) })
        var items = docs.filter { Self.allowed($0) && Self.values($0["creator"]).contains { PrimaryArtist.sameLead($0, artist) } }
        items.sort { a, b in
            func hit(_ d: [String: Any]) -> Bool { let t = TrackMatchingService.albumKey(Self.text(d["title"]) ?? ""); return albums.contains { !$0.isEmpty && t.contains($0) } }
            let x = hit(a), y = hit(b)
            return x != y ? x : (a["identifier"] as? String ?? "") < (b["identifier"] as? String ?? "")
        }
        var out: [SourceCandidate] = [], open = wanted
        for d in items.prefix(maxItems) {
            guard let ident = d["identifier"] as? String else { continue }
            try Task.checkCancellation()
            guard let m = try await get.json(URL(string: "https://archive.org/metadata/\(enc(ident))")!) as? [String: Any] else { continue }
            let found = Self.candidates(m, identifier: ident)
            out += found
            // everything asked for was found: no need to look further
            open.removeAll { TrackMatchingService.best($0, among: found) != nil }
            if open.isEmpty { break }
        }
        return out
    }

    static func values(_ v: Any?) -> [String] { (v as? [String]) ?? (v as? String).map { [$0] } ?? [] }
    static func text(_ v: Any?) -> String? { values(v).first.flatMap { $0.isEmpty ? nil : $0 } }

    /// Free licence, public item, downloads not restricted.
    static func allowed(_ m: [String: Any]) -> Bool {
        guard let l = text(m["licenseurl"]).flatMap(URL.init(string:)), let host = l.host?.lowercased(), host == "creativecommons.org" || host.hasSuffix(".creativecommons.org") else { return false }
        let c = values(m["collection"]).map { $0.lowercased() }
        return !c.contains("stream_only") && !c.contains("test_collection") && c.contains { collections.contains($0) || $0.hasPrefix("netlabel") }
            && text(m["access-restricted-item"])?.lowercased() != "true"
    }

    static func candidates(_ o: [String: Any], identifier: String) -> [SourceCandidate] {
        guard (o["is_dark"] as? Bool) != true, let m = o["metadata"] as? [String: Any], let files = o["files"] as? [[String: Any]], allowed(m) else { return [] }
        let byName = Dictionary(files.compactMap { f in (f["name"] as? String).map { ($0, f) } }, uniquingKeysWith: { a, _ in a })
        let cover = coverImage(files)
        var out: [SourceCandidate] = []
        for f in files {
            guard let name = f["name"] as? String, let kind = AudioKind(fileName: name), text(f["private"])?.lowercased() != "true" else { continue }
            let format = (f["format"] as? String ?? "").lowercased()
            if format.hasPrefix("64kbps") || format.contains("sample") { continue }
            let original = (f["source"] as? String) == "original"
            let parent = original ? nil : text(f["original"]).flatMap { byName[$0] }
            if !original, kind.lossless == true {
                // a lossless copy made from a lossy original would only pretend to be better
                guard let p = parent?["name"] as? String, AudioKind(fileName: p)?.lossless == true else { continue }
            }
            func field(_ k: String) -> String? { text(f[k]) ?? text(parent?[k]) }
            guard let artist = field("artist") ?? field("creator") ?? text(m["creator"]) else { continue }
            let path = name.split(separator: "/", omittingEmptySubsequences: true).map { enc(String($0)) }.joined(separator: "/")
            var c = SourceCandidate(source: "internet-archive", sourceName: "Internet Archive", itemId: identifier + "/" + name,
                                       title: field("title") ?? titleFromFileName(name), artist: artist, album: field("album") ?? text(m["title"]),
                                       durationMs: field("length").flatMap(milliseconds), kind: kind,
                                       url: "https://archive.org/download/\(enc(identifier))/\(path)",
                                       fileSize: text(f["size"]).flatMap { Int64($0) }, crc32: text(f["crc32"]).flatMap { UInt32($0, radix: 16) },
                                       license: licenseName(text(m["licenseurl"])), licenseURL: text(m["licenseurl"]),
                                       pageURL: "https://archive.org/details/\(enc(identifier))",
                                       artworkURL: cover.map { "https://archive.org/download/\(enc(identifier))/" + $0.split(separator: "/").map { enc(String($0)) }.joined(separator: "/") })
            if !original { c.converted = true }
            out.append(c)
        }
        return out
    }

    /// The front cover among a release's own pictures: one named so, else any that is not named as another side.
    static func coverImage(_ files: [[String: Any]]) -> String? {
        let names = files.filter { ($0["source"] as? String) == "original" }.compactMap { $0["name"] as? String }.filter {
            let n = $0.lowercased()
            return (n.hasSuffix(".jpg") || n.hasSuffix(".jpeg") || n.hasSuffix(".png")) && !n.contains("_thumb") && !n.contains("spectrogram")
        }
        func any(_ n: String, _ words: [String]) -> Bool { let l = n.lowercased(); return words.contains { l.contains($0) } }
        let other = ["back", "inlay", "inside", "tray", "disc", "label", "booklet"]
        return names.first { any($0, ["front"]) } ?? names.first { any($0, ["cover", "folder"]) && !any($0, other) } ?? names.first { !any($0, other) }
    }

    /// "245.3", "04:05" and "1:02:03".
    static func milliseconds(_ s: String) -> Int64? {
        let p = s.split(separator: ":").map { Double($0) }
        guard !p.isEmpty, !p.contains(where: { $0 == nil }) else { return nil }
        let v = p.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return v > 0 && v < 1e6 ? Int64(v * 1000) : nil
    }

    static func titleFromFileName(_ n: String) -> String {
        let s = ((n as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
        return s.replacingOccurrences(of: #"^\s*\d{1,3}\s*[-.)]*\s+"#, with: "", options: .regularExpression)
    }

    /// "CC BY-NC-SA 3.0" for https://creativecommons.org/licenses/by-nc-sa/3.0/.
    static func licenseName(_ u: String?) -> String? {
        guard let p = u.flatMap(URL.init(string:))?.pathComponents.filter({ $0 != "/" }), p.count >= 2 else { return nil }
        if p[0] == "publicdomain" { return p[1] == "zero" ? "CC0" : "Public Domain" }
        guard p[0] == "licenses" else { return nil }
        return (["CC", p[1].uppercased()] + p.dropFirst(2).prefix(1)).joined(separator: " ")
    }
}

// MARK: - All sources

/// Asks every source and keeps going when one of them fails.
public struct AudioSourceResolver: Sendable {
    public let sources: [any DownloadSource]
    public init(_ sources: [any DownloadSource]) { self.sources = sources }

    public struct Answer: Sendable {
        public var candidates: [SourceCandidate] = []
        /// Names of the sources that could not be asked.
        public var unreachable: [String] = []
        public init() {}
    }

    /// The downloadable files of the artists of `songs` (one question per artist and source).
    public func candidates(for songs: [CatalogueItem], progress: @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Answer {
        var groups: [(name: String, songs: [CatalogueItem])] = [], index: [String: Int] = [:]
        for s in songs {
            guard let a = s.artist else { continue }
            // the credited lead artist: guests change from song to song
            let lead = PrimaryArtist.ordered(PrimaryArtist.withoutFeaturing(a))[0]
            for name in Self.names(lead) {
                let k = PrimaryArtist.key(name)
                if let i = index[k] { groups[i].songs.append(s) } else { index[k] = groups.count; groups.append((name, [s])) }
            }
        }
        var out = Answer(), done = 0
        progress(0, groups.count)
        for g in groups {
            try Task.checkCancellation()
            let results = await withTaskGroup(of: (Int, Result<[SourceCandidate], Error>).self) { tasks in
                for (i, s) in sources.enumerated() {
                    tasks.addTask {
                        do { return (i, .success(try await s.recordings(artist: g.name, wanted: g.songs))) } catch { return (i, .failure(error)) }
                    }
                }
                var r: [(Int, Result<[SourceCandidate], Error>)] = []
                for await x in tasks { r.append(x) }
                return r.sorted { $0.0 < $1.0 }
            }
            try Task.checkCancellation()
            for (i, r) in results {
                switch r {
                case .success(let c): out.candidates += c
                case .failure(let e):
                    if (e as? OnlineError) == .notFound { continue }
                    if !out.unreachable.contains(sources[i].name) { out.unreachable.append(sources[i].name) }
                }
            }
            done += 1
            progress(done, groups.count)
        }
        return out
    }

    /// "A & B" is asked for as a whole (it may be one act) and as its first name.
    static func names(_ credit: String) -> [String] {
        var cut: String.Index?
        for sep in PrimaryArtist.collaboration { if let r = credit.range(of: sep, options: .caseInsensitive), cut == nil || r.lowerBound < cut! { cut = r.lowerBound } }
        guard let c = cut else { return [credit] }
        let first = credit[..<c].trimmingCharacters(in: .whitespaces)
        return first.isEmpty ? [credit] : [credit, first]
    }
}
