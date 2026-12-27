import Foundation
import SeemlessCore

/// What importing a playlist package would do, worked out before anything changes.
struct PlaylistImportPlan: Identifiable {
    let id = UUID()
    let file: URL
    let manifest: PlaylistPackage.Manifest
    var matches: [PlaylistPackage.Match]
    var missing: [PlaylistPackage.Match] { matches.filter { !$0.found } }
    /// Missing songs whose audio is in the package.
    var missingWithAudio: [PlaylistPackage.Match] { missing.filter { $0.entry.audio != nil } }
}

extension LibraryModel {
    /// Folder for packages being shared (temporary; cleared at each export).
    private var shareDirectory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("SeemlessShare", isDirectory: true) }

    func shareSources(_ p: Playlist) -> [PlaylistPackage.Source] {
        tracks(of: p).map { t in
            PlaylistPackage.Source(track: t, audio: fileURL(t), artwork: t.hasArtwork ? artworkStore.url(t.id) : nil)
        }
    }

    /// Writes the package off the main thread. `progress` and `done` are called on the main thread.
    func exportPlaylist(_ p: Playlist, includeAudio: Bool, flag: CancellationFlag, progress: @escaping (Double) -> Void, done: @escaping (Result<URL, Error>) -> Void) {
        let sources = shareSources(p)
        let dir = shareDirectory
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let safe = p.name.components(separatedBy: CharacterSet(charactersIn: "/\\\\:?%*|\"<>")).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            // only this folder's own earlier packages are removed
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent((safe.isEmpty ? "Playlist" : safe) + (includeAudio ? " (with audio)" : "") + "." + PlaylistPackage.fileExtension)
            var lastSent = 0.0
            let r = Result {
                try PlaylistPackage.write(to: url, name: p.name, sources: sources, includeAudio: includeAudio, appVersion: version,
                                          hash: { s in s.track.contentHash ?? (try? FileIdentity.quickHash(s.audio)) },
                                          isCancelled: { flag.isCancelled },
                                          progress: { v in if v - lastSent >= 0.01 || v >= 1 { lastSent = v; DispatchQueue.main.async { progress(v) } } })
                return url
            }
            if case .failure(let e) = r, !(e is PlaylistPackage.Cancelled) { Diagnostics.shared.log.record(.app, "playlist export failed", error: e) }
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Reads a package (copied first, so a file from Files or AirDrop stays readable) and matches its songs.
    func inspectPlaylistPackage(_ url: URL, done: @escaping (Result<PlaylistImportPlan, Error>) -> Void) {
        let library = tracks
        let dir = shareDirectory.appendingPathComponent("Import-\(UUID().uuidString)", isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { () -> PlaylistImportPlan in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let copy = dir.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                let (m, _) = try PlaylistPackage.read(copy)
                return PlaylistImportPlan(file: copy, manifest: m, matches: PlaylistPackage.match(m.tracks, library: library))
            }
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Makes the playlist. With `addIncluded`, songs missing here whose audio is in the package are first
    /// added to the library as new files (never over an existing file; nothing is deleted).
    func importPlaylist(_ plan: PlaylistImportPlan, addIncluded: Bool, done: @escaping (_ playlist: Playlist, _ stillMissing: [PlaylistPackage.Match]) -> Void) {
        let finish: (PlaylistImportPlan) -> Void = { plan in
            let taken = Set(self.playlists.map(\.name))
            var name = plan.manifest.playlist.name, n = 2
            while taken.contains(name) { name = "\(plan.manifest.playlist.name) \(n)"; n += 1 }
            let p = self.createPlaylist(name, trackIds: plan.matches.compactMap(\.trackId))
            done(p, plan.missing)
        }
        guard addIncluded, !plan.missingWithAudio.isEmpty else { finish(plan); return }
        let wanted = plan.missingWithAudio
        let dir = plan.file.deletingLastPathComponent().appendingPathComponent("audio", isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            var urls: [URL] = []
            if let zip = try? StreamingZip.Reader(url: plan.file) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for m in wanted {
                    guard let name = m.entry.audio else { continue }
                    let ext = (name as NSString).pathExtension
                    let title = m.entry.title.components(separatedBy: CharacterSet(charactersIn: "/\\\\:")).joined(separator: "-")
                    let out = dir.appendingPathComponent(String(format: "%03d ", m.entry.position) + title + (ext.isEmpty ? "" : "." + ext))
                    if (try? zip.extract(name, to: out)) != nil { urls.append(out) }
                }
            }
            DispatchQueue.main.async {
                self.importFiles(urls) { added in
                    var plan = plan
                    let again = PlaylistPackage.match(wanted.map(\.entry), library: added)
                    let found = Dictionary(again.compactMap { m -> (Int, PlaylistPackage.Match)? in m.trackId == nil ? nil : (m.entry.position, m) }, uniquingKeysWith: { a, _ in a })
                    plan.matches = plan.matches.map { found[$0.entry.position] ?? $0 }
                    try? FileManager.default.removeItem(at: dir)
                    finish(plan)
                }
            }
        }
    }

    /// After the user imported music for missing songs: finds them now and puts them in the playlist in
    /// the package's order.
    func rematch(_ plan: PlaylistImportPlan, into playlistId: UUID) -> [PlaylistPackage.Match] {
        let matches = PlaylistPackage.match(plan.manifest.tracks, library: tracks)
        store.updatePlaylist(playlistId) { $0.trackIds = matches.compactMap(\.trackId) }
        refresh(); scheduleSave()
        return matches.filter { !$0.found }
    }
}
