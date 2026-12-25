import Foundation
import UIKit
import SeemlessCore

/// Favourites, ratings, playlists, smart playlists, lyrics, tag editing, loop export/import and
/// achievements on top of the library store. Main thread only.
extension LibraryModel {
    func update(_ id: UUID, _ change: (inout Track) -> Void) { store.update(id, change); refresh(); scheduleSave() }

    func toggleFavorite(_ id: UUID) { update(id) { $0.favorite.toggle(); if $0.favorite { $0.disliked = false } } }
    func setRating(_ id: UUID, _ stars: Int) { update(id) { $0.rating = min(max(stars, 0), 5) } }
    func setUnloopable(_ id: UUID, _ on: Bool) { update(id) { $0.unloopable = on } }

    // MARK: playlists

    @discardableResult func createPlaylist(_ name: String, trackIds: [UUID] = []) -> Playlist { let p = store.createPlaylist(name, trackIds: trackIds); refresh(); scheduleSave(); return p }
    func renamePlaylist(_ id: UUID, _ name: String) { store.updatePlaylist(id) { $0.name = name }; refresh(); scheduleSave() }
    func deletePlaylist(_ id: UUID) { store.deletePlaylist(id); refresh(); scheduleSave() }
    func addToPlaylist(_ id: UUID, _ tracks: [UUID]) { store.addToPlaylist(id, tracks); refresh(); scheduleSave() }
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
    var allSmartPlaylists: [SmartPlaylist] { SmartPlaylists.builtIn + smartPlaylists }

    func facts(_ t: Track) -> TrackFacts {
        let state: LoopState
        if t.unloopable { state = .unloopable }
        else if !loops(for: t.id).isEmpty { state = .loopable }
        else if let a = analysis(for: t.id) { state = a.result.outcome == .found ? .loopable : .noLoop }
        else { state = .awaiting }
        return TrackFacts(id: t.id, title: t.title, artist: t.artist, album: t.album, albumArtist: t.albumArtist, genre: t.genre, format: t.format,
                          sampleRate: t.sampleRate, bitDepth: t.bitDepth, rating: t.rating, favorite: t.favorite, disliked: t.disliked,
                          playCount: t.playCount, skipCount: t.skipCount, dateAdded: Int64(t.addedAt.timeIntervalSince1970 * 1000),
                          lastPlayedAt: t.lastPlayedAt.map { Int64($0.timeIntervalSince1970 * 1000) }, loopStatus: state,
                          hasLyrics: t.effectiveLyrics != nil, hasArtwork: t.hasArtwork)
    }

    func evaluate(_ p: SmartPlaylist) -> [Track] {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return SmartPlaylists.evaluate(p, tracks.map(facts), now: now).compactMap { f in track(f.id) }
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

    // MARK: tag editing

    enum TagEditOutcome { case writtenToFile, savedInLibraryOnly(reason: String) }

    /// Saves edited tags. FLAC and MP3 files are rewritten (via a complete copy, the original kept as a
    /// backup until the new file is in place); for other formats the edit is kept in the library and
    /// the file is left untouched. Nothing the user typed is dropped.
    func editTags(_ id: UUID, to new: TagSnapshot) throws -> TagEditOutcome {
        guard let t = track(id) else { throw NetworkError("The song is no longer in the library.") }
        let old = t.tagSnapshot
        let edits = new.edits(from: old)
        if edits.isEmpty { return .savedInLibraryOnly(reason: "Nothing changed") }
        let url = fileURL(t)
        var outcome: TagEditOutcome = .savedInLibraryOnly(reason: "\(t.format) files cannot be rewritten on iOS yet; the change is kept in Seemless's library.")
        if TagWriter.canWrite(url) {
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tagging")
            let backup = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).backup")
            try TagWriter.write(url, to: tmp, edits: edits)
            let fm = FileManager.default
            try? fm.removeItem(at: backup)
            try fm.moveItem(at: url, to: backup)
            do { try fm.moveItem(at: tmp, to: url) } catch { try? fm.moveItem(at: backup, to: url); throw error }
            try? fm.removeItem(at: backup)
            outcome = .writtenToFile
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        update(id) { tr in
            if tr.originalTags == nil { tr.originalTags = old }
            tr.apply(new)
            if case .writtenToFile = outcome { tr.tagsWrittenToFile = true; if let size { tr.fileSize = size } }
        }
        // the analysis is bound to the file size; a rewritten file keeps its audio, so keep the result valid
        if case .writtenToFile = outcome, let size, var a = analysis(for: id) { a.fileSize = size; setAnalysis(a) }
        return outcome
    }

    func revertTags(_ id: UUID) throws -> TagEditOutcome? {
        guard let orig = track(id)?.originalTags else { return nil }
        let r = try editTags(id, to: orig)
        update(id) { $0.originalTags = nil }
        return r
    }

    // MARK: achievements

    func achievementStates() -> [AchievementState] {
        let seamless = Dictionary(grouping: loops, by: \.trackId).values.compactMap { $0.map(\.createdAt).min() }
            .map { LocalDate.today(now: $0) }
        return history.achievements(seamlessSavedDates: seamless, librarySize: tracks.count, today: LocalDate.today(), stored: store.achievements)
    }

    /// Stores and returns achievements unlocked since the last check.
    func checkAchievements() -> [AchievementState] {
        let new = store.storeUnlocks(achievementStates())
        if !new.isEmpty { scheduleSave() }
        return new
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
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.1"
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
