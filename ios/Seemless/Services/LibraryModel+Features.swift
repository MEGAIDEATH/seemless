import Foundation
import UIKit
import SeemlessCore

/// Favourites, playlists, smart playlists, lyrics, tag editing and loop export/import on top of the library store. Main thread only.
extension LibraryModel {
    /// The user heard that a song's file is broken: listed in Account › Broken Songs, left out of mixes.
    func setBroken(_ id: UUID, _ on: Bool) { update(id) { $0.brokenAt = on ? Date() : nil } }
    func update(_ id: UUID, _ change: (inout Track) -> Void) { store.update(id, change); refresh(only: id); scheduleSave() }

    func toggleFavorite(_ id: UUID) { if let t = track(id) { setFavorite([id], !t.favorite) } }

    /// Favourites carry the date they were made (for "Date Favourited" sorting and the lock screen).
    func setFavorite(_ ids: [UUID], _ on: Bool) {
        let now = Date()
        for id in ids {
            store.update(id) { t in
                guard t.favorite != on else { return }
                t.favorite = on
                t.favoritedAt = on ? now : nil
                if on { t.disliked = false }
            }
        }
        if ids.count == 1 { refresh(only: ids[0]) } else { refresh() }
        scheduleSave()
        favoritesChanged.send()
    }
    // MARK: favourite albums and artists
    func isFavorite(_ a: ArtistSummary) -> Bool { favoriteArtists.contains { $0.key == a.id.raw } }
    func toggleFavorite(_ a: ArtistSummary) { store.setFavorite(a, !isFavorite(a)); refresh(); scheduleSave() }
    func setFavorite(_ albums: [AlbumSummary], _ on: Bool) { for a in albums { store.setFavorite(a, on) }; refresh(); scheduleSave() }
    func isFavorite(_ a: AlbumSummary) -> Bool { favoriteAlbums.contains { $0.key == a.id.raw } }
    func toggleFavorite(_ a: AlbumSummary) { store.setFavorite(a, !isFavorite(a)); refresh(); scheduleSave() }

    func setUnloopable(_ id: UUID, _ on: Bool) { update(id) { $0.unloopable = on }; loopExclusionChanged.send(id) }
    func loopAvailability(_ t: Track) -> LoopAvailability {
        LoopAvailability.of(featuresEnabled: settings.loopFeaturesEnabled, excluded: t.unloopable, savedLoops: loops(for: t.id).count, analysis: analysis(for: t.id))
    }

    // MARK: followed artists

    func isFollowing(_ name: String) -> Bool { store.isFollowing(name) }
    func setFollowing(_ name: String, _ on: Bool, catalogueId: Int? = nil) {
        if on { store.follow(name, catalogueId: catalogueId) } else { store.unfollow(name) }
        objectWillChange.send(); scheduleSave()
    }

    // MARK: playlists

    @discardableResult func createPlaylist(_ name: String, trackIds: [UUID] = []) -> Playlist { let p = store.createPlaylist(name, trackIds: trackIds); refresh(); scheduleSave(); return p }
    /// The playlist takes over the songs of a mix from now on; nil: it stays as it is.
    func followMix(_ id: UUID, _ link: MixLink?) { store.updatePlaylist(id) { $0.mix = link }; refresh(); scheduleSave() }
    /// New songs from the mix a playlist follows.
    func setSongs(_ p: Playlist) { store.updatePlaylist(p.id) { $0.trackIds = p.trackIds; $0.mix = p.mix }; refresh(); scheduleSave() }
    func renamePlaylist(_ id: UUID, _ name: String) { store.updatePlaylist(id) { $0.name = name }; refresh(); scheduleSave() }
    /// Name and description together.
    func editPlaylist(_ id: UUID, name: String, details: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), d = details.trimmingCharacters(in: .whitespacesAndNewlines)
        store.updatePlaylist(id) { if !n.isEmpty { $0.name = n }; $0.details = d.isEmpty ? nil : d }
        refresh(); scheduleSave()
    }
    /// The songs as arranged on the Edit page. What the playlist holds beyond what that page showed (`instead`) stays, at the end.
    func setPlaylistSongs(_ id: UUID, _ songs: [UUID], instead shown: [UUID]) {
        let known = Set(shown).union(songs)
        store.updatePlaylist(id) { $0.trackIds = songs + $0.trackIds.filter { !known.contains($0) } }
        refresh(); scheduleSave()
    }
    /// The user's own picture for a playlist (already a small copy), or nil for the automatic one.
    func setPlaylistArtwork(_ id: UUID, _ jpeg: Data?) throws {
        guard let p = playlists.first(where: { $0.id == id }) else { return }
        // a new file for every picture: nothing that still shows the old one can mix them up
        let new = jpeg.map { _ in UUID() }
        if let jpeg, let new { try jpeg.write(to: store.artworkURL(for: new), options: .atomic) }
        store.updatePlaylist(id) { $0.artworkId = new }
        if let old = p.artworkId { try? FileManager.default.removeItem(at: store.artworkURL(for: old)) }
        refresh(); scheduleSave()
    }
    /// Whether there is an artwork file under this id: a song's, or a picture chosen for a playlist.
    func hasPicture(_ id: UUID) -> Bool { track(id)?.hasArtwork ?? playlists.contains { $0.artworkId == id } }

    func deletePlaylist(_ id: UUID) {
        if let a = playlists.first(where: { $0.id == id })?.artworkId { try? FileManager.default.removeItem(at: store.artworkURL(for: a)) }
        OwnArtwork.shared.remove(.playlist(id))
        store.deletePlaylist(id); refresh(); scheduleSave()
    }
    func setPlaylistFavorite(_ id: UUID, _ on: Bool) { store.setPlaylistFavorite(id, on); refresh(); scheduleSave(); favoritesChanged.send() }
    func togglePlaylistFavorite(_ id: UUID) { if let p = playlists.first(where: { $0.id == id }) { setPlaylistFavorite(id, !p.favorite) } }
    /// Favourite playlists first (most recently favourited first), then the rest by name — for "Add to Playlist" menus.
    var playlistsForPicking: [Playlist] {
        playlists.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            if let x = a.favoritedAt, let y = b.favoritedAt, x != y { return x > y }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
    /// Adds the songs the playlist does not have yet (a song, an album or an artist, each song once).
    func addToPlaylist(_ id: UUID, _ tracks: [UUID]) { addNewToPlaylist(id, tracks) }
    @discardableResult func addNewToPlaylist(_ id: UUID, _ tracks: [UUID]) -> [UUID] {
        let added = store.addNewToPlaylist(id, tracks)
        if !added.isEmpty { refresh(); scheduleSave() }
        return added
    }
    /// Takes back songs added a moment ago (their last occurrence only).
    func removeRecentlyAdded(_ id: UUID, _ tracks: [UUID]) { store.removeRecentlyAdded(id, tracks); refresh(); scheduleSave() }
    func recentlyPlayed(limit: Int) -> [Track] { store.recentlyPlayed(limit: limit) }
    /// The picture chosen for a playlist, or up to four different album covers in playlist order.
    func playlistArtwork(_ p: Playlist) -> [UUID] {
        if let own = p.artworkId { return [own] }
        var out: [UUID] = [], seen = Set<String>()
        for id in p.trackIds {
            let album = index.album(of: id)
            guard let art = album?.artworkTrackId ?? (track(id)?.hasArtwork == true ? id : nil) else { continue }
            if seen.insert(album?.id.raw ?? id.uuidString).inserted { out.append(art) }
            if out.count == 4 { break }
        }
        return out
    }
    func removeFromPlaylist(_ id: UUID, at offsets: IndexSet) { store.updatePlaylist(id) { p in for i in offsets.sorted(by: >) where p.trackIds.indices.contains(i) { p.trackIds.remove(at: i) } }; refresh(); scheduleSave() }
    func movePlaylistItems(_ id: UUID, from: IndexSet, to: Int) {
        store.updatePlaylist(id) { p in
            let moving = from.sorted().map { p.trackIds[$0] }
            for i in from.sorted(by: >) { p.trackIds.remove(at: i) }
            let dest = to - from.filter { $0 < to }.count
            p.trackIds.insert(contentsOf: moving, at: min(max(dest, 0), p.trackIds.count))
        }
        refresh(); scheduleSave()
    }
    func tracks(of p: Playlist) -> [Track] { p.trackIds.compactMap { track($0) } }

    func saveSmartPlaylist(_ p: SmartPlaylist) { store.saveSmartPlaylist(p); refresh(); scheduleSave() }
    func deleteSmartPlaylist(_ id: String) { store.deleteSmartPlaylist(id); refresh(); scheduleSave() }

    func facts(_ t: Track) -> TrackFacts { facts(t, looped: Set(loops.lazy.filter { $0.trackId == t.id }.map(\.trackId))) }
    /// `looped`: the songs with saved loops.
    private func facts(_ t: Track, looped: Set<UUID>) -> TrackFacts {
        let state: LoopState
        if t.unloopable { state = .unloopable }
        else if looped.contains(t.id) { state = .loopable }
        else if let a = analysis(for: t.id) { state = a.result.outcome == .found ? .loopable : .noLoop }
        else { state = .awaiting }
        return TrackFacts(id: t.id, title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre, format: t.format,
                          sampleRate: t.sampleRate, bitDepth: t.bitDepth, favorite: t.favorite, disliked: t.disliked,
                          playCount: t.playCount, skipCount: t.skipCount, dateAdded: Int64(t.addedAt.timeIntervalSince1970 * 1000),
                          lastPlayedAt: t.lastPlayedAt.map { Int64($0.timeIntervalSince1970 * 1000) }, loopStatus: state,
                          hasLyrics: t.effectiveLyrics != nil, hasArtwork: t.hasArtwork)
    }

    func evaluate(_ p: SmartPlaylist) -> [Track] {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let looped = Set(loops.map(\.trackId))
        return SmartPlaylists.evaluate(p, tracks.map { facts($0, looped: looped) }, now: now).compactMap { f in track(f.id) }
    }

    // MARK: lyrics

    func setUserLyrics(_ id: UUID, _ text: String?, source: LyricsSourceType?) { update(id) { $0.userLyrics = text; $0.userLyricsSource = text == nil ? nil : source } }

    func lyricsDocument(_ t: Track) -> LyricsDocument? {
        if let u = t.userLyrics {
            let src = t.userLyricsSource ?? .externalLrc
            return LrcParser.document(u, synced: src == .online ? .online : .externalLrc, plain: src == .online ? .online : .externalTxt)
        }
        if let e = t.lyrics { return LrcParser.document(e, synced: .embeddedSynced, plain: .embeddedPlain) }
        return nil
    }

    // MARK: loop export / import

    func exportLoops(trackIds: [UUID]? = nil, scope: LoopArchive.Scope = .init(kind: "all", name: nil)) throws -> URL {
        let chosen = trackIds.map { ids in tracks.filter { ids.contains($0.id) } } ?? tracks
        var entries: [LoopArchive.Entry] = []
        for t in chosen {
            let loop = t.selectedLoopId.flatMap { id in loops.first { $0.id == id } } ?? loops(for: t.id).first
            guard loop != nil || t.unloopable else { continue }
            var hash = t.contentHash
            if hash == nil { hash = try? FileIdentity.quickHash(fileURL(t)); if let h = hash { update(t.id) { $0.contentHash = h } } }
            let ext = (t.fileName as NSString).pathExtension.lowercased()
            entries.append(LoopArchive.Entry(
                identity: .init(contentHash: hash, fileSize: t.fileSize, container: ext.isEmpty ? nil : ext, codec: t.format, sampleRate: t.sampleRate,
                                channels: t.channels, bitDepth: t.bitDepth, totalFrames: t.durationMs * Int64(t.sampleRate) / 1000, durationMs: t.durationMs),
                metadata: .init(title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, trackNumber: t.trackNumber, discNumber: t.discNumber, year: t.year, fileName: nil),
                unloopable: t.unloopable,
                loop: loop.map { l in .init(selection: l.origin == .manual ? .manual : .autoSelected, sampleRate: l.sampleRate, startFrame: l.startFrame, endFrame: l.endFrame,
                                            crossfadeMs: l.crossfadeMs, correlation: l.correlation, score: nil, algorithmVersion: loopAlgorithmVersion) },
                normalization: t.loudness.map { .init(integratedLufs: $0.integratedLufs, truePeakDb: $0.truePeakDb, version: LoudnessNormalization.version) }))
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.00"
        let data = LoopArchive.writeZip(.init(exportedAt: Date(), appVersion: version, scope: scope, entries: entries))
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Seemless loops \(f.string(from: Date())).zip")
        try data.write(to: url, options: .atomic)
        return url
    }

    func importPlan(_ url: URL, replaceManual: Bool) throws -> ImportPlan {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let archive = try LoopArchive.readZip(Data(contentsOf: url))
        let local: [LocalTrackInfo] = tracks.map { t in
            let sel = t.selectedLoopId.flatMap { id in loops.first { $0.id == id } }
            return LocalTrackInfo(id: t.id, contentHash: t.contentHash ?? (try? FileIdentity.quickHash(fileURL(t))), fileSize: t.fileSize, sampleRate: t.sampleRate,
                                  totalFrames: nil, durationMs: t.durationMs, title: t.title, artist: t.artist, album: t.album, unloopable: t.unloopable,
                                  selection: sel.map { $0.origin == .manual ? .manual : .autoSelected },
                                  loop: sel.map { .init(selection: $0.origin == .manual ? .manual : .autoSelected, sampleRate: $0.sampleRate, startFrame: $0.startFrame,
                                                        endFrame: $0.endFrame, crossfadeMs: $0.crossfadeMs, correlation: $0.correlation, score: nil, algorithmVersion: loopAlgorithmVersion) })
        }
        return ImportPlanner.plan(archive, library: local, replaceManual: replaceManual)
    }

    /// Applies the plan's APPLY items; returns how many loops/flags were saved.
    @discardableResult
    func applyImport(_ plan: ImportPlan) -> Int {
        var n = 0
        for item in plan.items where item.action == .apply {
            guard let local = item.local, let t = track(local.id) else { continue }
            if item.entry.unloopable != t.unloopable { setUnloopable(t.id, item.entry.unloopable) }
            if let l = item.loop {
                saveLoop(SavedLoop(trackId: t.id, name: "Imported loop", startFrame: l.startFrame, endFrame: l.endFrame, sampleRate: l.sampleRate,
                                   crossfadeMs: l.crossfadeMs, correlation: l.correlation, origin: l.selection == .manual ? .manual : .detected,
                                   trackTitle: t.title, trackArtist: t.artist))
            }
            n += 1
        }
        return n
    }
}
