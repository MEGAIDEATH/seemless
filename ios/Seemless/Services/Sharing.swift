import Foundation
import UIKit
import SeemlessCore

/// Something the user can share from any screen.
enum ShareSubject: Identifiable, Hashable {
    case track(UUID), album(AlbumID), artist(OnlineArtist), artistMusic(ArtistID), playlist(UUID), replay(String), recap(RecapPeriod, LocalDate), statistics
    var id: Self { self }
}

/// What is shared, worked out once when the share page opens: the package's contents and what its picture shows.
struct ShareContent {
    var manifest: SharePackage.Manifest
    var sources: [SharePackage.Source] = []
    /// A picture of its own: a playlist's chosen artwork.
    var cover: URL?
    /// Which song's artwork stands for it on the picture.
    var coverTrackId: UUID?
    /// The figures' pictures: entry name in the package → file.
    var pictures: [String: URL] = [:]
    var kind: SharePackage.Kind { manifest.kind }
    var hasMusic: Bool { sources.contains { $0.audio != nil } }
}

extension LibraryModel {
    private func source(_ t: Track) -> SharePackage.Source {
        .init(track: t, audio: isAvailable(t) ? fileURL(t) : nil, artwork: t.hasArtwork ? artworkStore.url(t.id) : nil)
    }

    /// Nil when the subject is gone.
    func shareContent(_ s: ShareSubject, collections: PersonalCollections, profile: (String) -> ArtistProfile?) -> ShareContent? {
        switch s {
        case .track(let id):
            guard let t = track(id) else { return nil }
            var m = SharePackage.Manifest(kind: .song, title: t.title)
            m.subtitle = [t.displayArtist, t.album].compactMap { $0 }.joined(separator: " · "); m.releaseDate = t.dates.original ?? t.dates.release
            return ShareContent(manifest: m, sources: [source(t)], coverTrackId: t.id)
        case .album(let id):
            guard let a = index.albums[id] else { return nil }
            let ts = index.tracks(a.trackIds)
            var m = SharePackage.Manifest(kind: .album, title: a.title)
            m.subtitle = a.artist; m.releaseDate = ts.compactMap { $0.dates.original ?? $0.dates.release }.min() ?? a.year.map(String.init)
            return ShareContent(manifest: m, sources: ts.map(source), coverTrackId: a.artworkTrackId)
        case .playlist(let id):
            guard let p = playlists.first(where: { $0.id == id }) else { return nil }
            let ts = tracks(of: p)
            var m = SharePackage.Manifest(kind: .playlist, title: p.name)
            m.details = p.details; m.createdAt = p.createdAt; m.customCover = p.artworkId != nil ? true : nil
            return ShareContent(manifest: m, sources: ts.map(source), cover: p.artworkId.map { artworkStore.url($0) }, coverTrackId: p.artworkId ?? ts.first(where: \.hasArtwork)?.id)
        case .artistMusic(let id):
            // travels as a playlist, which every version of Seemless can import; the songs are in album order
            guard let a = index.artists[id] else { return nil }
            let albums = LibrarySorter.albums(a.albumIds.compactMap { index.albums[$0] }, SortPreference(key: .year, ascending: false))
            let ts = albums.flatMap { index.tracks($0.trackIds) }
            var m = SharePackage.Manifest(kind: .playlist, title: a.name)
            m.details = "All music by \(a.name)"
            return ShareContent(manifest: m, sources: ts.map(source), coverTrackId: a.artworkTrackId)
        case .artist(let a):
            let known = profile(a.key), local = index.artists[ArtistID(a.key)]
            var p = known ?? ArtistProfile(key: a.key, name: a.name)
            p.catalogueId = p.catalogueId ?? a.catalogueId
            if p.discography.isEmpty, let local {
                p.discography = local.albumIds.compactMap { index.albums[$0] }.map { .init(title: $0.title, year: $0.year, type: "Album") }
                if !p.discography.isEmpty { p.sources.append("Library") }
            }
            var m = SharePackage.Manifest(kind: .artist, title: a.name)
            m.subtitle = p.genres.prefix(2).joined(separator: ", "); m.artist = .init(p)
            return ShareContent(manifest: m, coverTrackId: local?.artworkTrackId)
        case .replay(let id):
            guard let r = collections.replay(id) else { return nil }
            var m = SharePackage.Manifest(kind: .replay, title: r.title)
            m.subtitle = r.finished ? nil : "So far"; m.figures = .init(r)
            var c = ShareContent(manifest: m, sources: collections.songs(r).compactMap(\.track).map(source))
            addPictures(&c, songs: r.songs.map(\.trackId), albums: r.topAlbums.map(\.artTrackId), artists: r.topArtists.map(\.artTrackId))
            return c
        case .recap(let period, let day):
            let r = history.recap(period, anyDay: day, today: .today())
            let start = r.start.components
            let name = period == .year ? String(start.year) : String(format: "%04d-%02d", start.year, start.month) + (period == .month ? "" : String(format: "-%02d", start.day))
            var m = SharePackage.Manifest(kind: .recap, title: RecapView.title(r))
            m.subtitle = r.complete ? "Listening Recap" : "Listening Recap, so far"
            m.figures = .init(r, period: name, states: collections.milestones)
            return figures(m, r)
        case .statistics:
            let r = history.range(from: nil, to: .today(), today: .today())
            var m = SharePackage.Manifest(kind: .statistics, title: "All-time Statistics")
            m.subtitle = history.records.map(\.localDate).min().map { "Since \($0.long)" }
            m.figures = .init(r, period: "all", states: collections.milestones)
            return figures(m, r)
        }
    }

    private func figures(_ m: SharePackage.Manifest, _ r: PeriodRecap) -> ShareContent {
        var c = ShareContent(manifest: m)
        addPictures(&c, songs: r.topTracks.map(\.artTrackId), albums: r.topAlbums.map(\.artTrackId), artists: r.topArtists.map(\.artTrackId))
        return c
    }

    private func addPictures(_ c: inout ShareContent, songs: [UUID?], albums: [UUID?], artists: [UUID?]) {
        guard var f = c.manifest.figures else { return }
        var names: [UUID: String] = [:]
        func name(_ id: UUID?) -> String? {
            guard let id, track(id)?.hasArtwork == true else { return nil }
            if let n = names[id] { return n }
            let n = "artwork/f\(names.count + 1).img"
            names[id] = n; c.pictures[n] = artworkStore.url(id)
            return n
        }
        for i in f.topSongs.indices where i < 5 && i < songs.count { f.topSongs[i].artwork = name(songs[i]) }
        for i in f.topAlbums.indices where i < 5 && i < albums.count { f.topAlbums[i].artwork = name(albums[i]) }
        for i in f.topArtists.indices where i < 5 && i < artists.count { f.topArtists[i].artwork = name(artists[i]) }
        c.manifest.figures = f
        c.coverTrackId = c.coverTrackId ?? songs.compactMap { $0 }.first { track($0)?.hasArtwork == true }
    }

    // MARK: writing

    /// Folder for files being shared (temporary; cleared at each export).
    private var shareDirectory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("SeemlessShare", isDirectory: true) }

    /// A place for a file to share. Only this folder's own earlier files are removed.
    private static func freshFile(_ dir: URL, _ title: String, _ suffix: String) throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return dir.appendingPathComponent((safe.isEmpty ? "Seemless" : String(safe.prefix(80))) + suffix)
    }

    func sharePicture(_ image: UIImage, title: String) throws -> URL {
        guard let d = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        let u = try Self.freshFile(shareDirectory.appendingPathComponent("Picture", isDirectory: true), title, ".png")
        try d.write(to: u, options: .atomic)
        return u
    }

    /// Writes the package off the main thread. `progress` and `done` are called on the main thread.
    func exportShare(_ c: ShareContent, includeAudio: Bool, flag: CancellationFlag, progress: @escaping (Double) -> Void, done: @escaping (Result<URL, Error>) -> Void) {
        let dir = shareDirectory.appendingPathComponent("Export", isDirectory: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        DispatchQueue.global(qos: .userInitiated).async {
            var lastSent = 0.0
            let r = Result { () -> URL in
                let url = try Self.freshFile(dir, c.manifest.title, (includeAudio ? " (with music)" : "") + "." + SharePackage.fileExtension)
                try SharePackage.write(to: url, c.manifest, sources: c.sources, cover: c.cover, pictures: c.pictures, includeAudio: includeAudio, appVersion: version,
                                       hash: { s in s.track.contentHash ?? s.audio.flatMap { try? FileIdentity.quickHash($0) } },
                                       isCancelled: { flag.isCancelled },
                                       progress: { v in if v - lastSent >= 0.01 || v >= 1 { lastSent = v; DispatchQueue.main.async { progress(v) } } })
                return url
            }
            if case .failure(let e) = r, !(e is SharePackage.Cancelled) { Diagnostics.shared.log.record(.app, "sharing failed", error: e) }
            DispatchQueue.main.async { done(r) }
        }
    }
}

// MARK: - importing

/// What importing a package would do, worked out before anything changes.
struct ShareImportPlan: Identifiable {
    let id = UUID()
    let file: URL
    let manifest: SharePackage.Manifest
    var matches: [SharePackage.Match]
    /// The package's cover and the figures' pictures, taken out for the preview.
    var pictures: [String: URL] = [:]
    var missing: [SharePackage.Match] { matches.filter { !$0.found } }
    /// Missing songs whose audio is in the package.
    var missingWithAudio: [SharePackage.Match] { missing.filter { $0.entry.audio != nil } }
    var cover: URL? { manifest.cover.flatMap { pictures[$0] } }
}

struct ShareImportResult {
    var playlist: Playlist?
    var added = 0
    /// Songs whose missing information was filled in.
    var completed = 0
    var stillMissing: [SharePackage.Match] = []
}

extension LibraryModel {
    /// Reads a package (copied first, so a file from Files or AirDrop stays readable) and matches its songs.
    func inspectShare(_ url: URL, done: @escaping (Result<ShareImportPlan, Error>) -> Void) {
        let library = tracks
        let parent = shareDirectory.appendingPathComponent("Import", isDirectory: true), dir = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { () -> ShareImportPlan in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try? FileManager.default.removeItem(at: parent)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let copy = dir.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                let (m, zip) = try SharePackage.read(copy)
                var plan = ShareImportPlan(file: copy, manifest: m, matches: SharePackage.match(m.tracks, library: library))
                var names = Set<String>()
                if let c = m.cover { names.insert(c) }
                if let f = m.figures { for list in [f.topSongs, f.topArtists, f.topAlbums] { for r in list.prefix(5) { if let a = r.artwork { names.insert(a) } } } }
                for (i, n) in names.enumerated() {
                    let out = dir.appendingPathComponent("picture-\(i)")
                    if (zip.entries[n]?.size ?? .max) < 30_000_000, (try? zip.extract(n, to: out)) != nil { plan.pictures[n] = out }
                }
                return plan
            }
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Imports what the user chose. Songs from the package are added as new files, never over an existing one;
    /// information is only filled in where nothing is known; nothing is deleted.
    func importShare(_ plan: ShareImportPlan, addMusic: Bool, fillInformation: Bool, makePlaylist: Bool, done: @escaping (ShareImportResult) -> Void) {
        let finish: (ShareImportPlan, Int) -> Void = { plan, added in
            var result = ShareImportResult(added: added, stillMissing: plan.missing)
            if fillInformation {
                for m in plan.matches {
                    guard let id = m.trackId, m.kind != .title, var t = self.track(id), t.fill(from: m.entry) else { continue }
                    self.store.update(id) { $0 = t }
                    result.completed += 1
                }
            }
            if makePlaylist {
                let taken = Set(self.playlists.map(\.name))
                var name = plan.manifest.title, n = 2
                while taken.contains(name) { name = "\(plan.manifest.title) \(n)"; n += 1 }
                let p = self.createPlaylist(name, trackIds: plan.matches.compactMap(\.trackId))
                self.store.updatePlaylist(p.id) { $0.details = plan.manifest.details }
                if plan.manifest.customCover == true, let u = plan.cover {
                    let art = UUID()
                    if (try? FileManager.default.copyItem(at: u, to: self.store.artworkURL(for: art))) != nil { self.store.updatePlaylist(p.id) { $0.artworkId = art } }
                }
                result.playlist = p
            }
            self.refresh(); self.scheduleSave()
            done(result)
        }
        guard addMusic, !plan.missingWithAudio.isEmpty else { finish(plan, 0); return }
        let wanted = plan.missingWithAudio
        let dir = plan.file.deletingLastPathComponent().appendingPathComponent("audio", isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            var urls: [URL] = [], entries: [URL: SharePackage.Entry] = [:]
            if let zip = try? StreamingZip.Reader(url: plan.file) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for m in wanted {
                    guard let name = m.entry.audio else { continue }
                    let ext = (name as NSString).pathExtension
                    let title = m.entry.title.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
                    // a folder of its own: two songs may have the same title
                    let own = dir.appendingPathComponent(String(m.entry.position), isDirectory: true)
                    try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                    let out = own.appendingPathComponent(String(title.prefix(80)) + (ext.isEmpty ? "" : "." + ext))
                    if (try? zip.extract(name, to: out)) != nil { urls.append(out); entries[out] = m.entry }
                }
            }
            DispatchQueue.main.async {
                self.importFiles(urls, describedBy: { url, t in if let e = entries[url] { t.describe(as: e) } }) { added in
                    var plan = plan
                    let again = SharePackage.match(wanted.map(\.entry), library: added)
                    let found = Dictionary(again.compactMap { m -> (Int, SharePackage.Match)? in m.trackId == nil ? nil : (m.entry.position, m) }, uniquingKeysWith: { a, _ in a })
                    plan.matches = plan.matches.map { found[$0.entry.position] ?? $0 }
                    try? FileManager.default.removeItem(at: dir)
                    finish(plan, added.count)
                }
            }
        }
    }

    /// After the user imported music for missing songs: finds them now and puts them in the playlist in
    /// the package's order.
    func rematch(_ plan: ShareImportPlan, into playlistId: UUID?) -> [SharePackage.Match] {
        let matches = SharePackage.match(plan.manifest.tracks, library: tracks)
        if let playlistId { store.updatePlaylist(playlistId) { $0.trackIds = matches.compactMap(\.trackId) } }
        refresh(); scheduleSave()
        return matches.filter { !$0.found }
    }

    /// Keeps a shared artist's information, unless there is some for this artist already.
    func keepArtist(_ p: ArtistProfile) -> Bool {
        let file = store.directory.appendingPathComponent("artist-info.json")
        var s = ArtistProfileStore.load(file)
        guard s.profiles[p.key] == nil, !p.key.isEmpty else { return false }
        s.profiles[p.key] = p
        guard (try? s.save(file)) != nil else { return false }
        NotificationCenter.default.post(name: .seemlessArtistInfoChanged, object: nil)
        return true
    }
}
