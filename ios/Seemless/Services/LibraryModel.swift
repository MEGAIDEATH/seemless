import Foundation
import Combine
import UIKit
import SeemlessCore

/// The music library as SwiftUI sees it: tracks, saved loops, analysis results and settings, backed by
/// `LibraryStore` (JSON in Application Support). Main thread only.
final class LibraryModel: ObservableObject {
    let store: LibraryStore
    let history: HistoryStore
    @Published private(set) var tracks: [Track] = [] { didSet { tracksVersion &+= 1 } }
    /// Another number whenever a song changed (for `Kept`).
    private(set) var tracksVersion = 0
    /// Albums and artists with stable identifiers, sorting and search (rebuilt off the main thread for large libraries).
    @Published private(set) var index = LibraryIndex.empty
    private var trackById: [UUID: Track] = [:]
    private var indexGeneration = 0
    private let indexQueue = DispatchQueue(label: "Seemless library index", qos: .userInitiated)
    /// Songs, albums and artists in the order their pages show them, ready before a page opens.
    let lists = SortedLists()
    let artworkStore: ArtworkStore
    private(set) var folders: MusicFolderService!
    lazy var backup = BackupService(library: self)
    lazy var archives = ArchiveImportService(library: self)
    @Published private(set) var loops: [SavedLoop] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var smartPlaylists: [SmartPlaylist] = []
    /// Favourite albums, newest first. They are apart from favourite songs.
    @Published private(set) var favoriteAlbums: [FavoriteAlbum] = []
    @Published private(set) var favoriteArtists: [FavoriteArtist] = []
    /// Bumped whenever listening history changes (statistics views observe it).
    @Published private(set) var historyVersion = 0
    /// Bumped when an artwork file changes (edited tags), so artwork views reload.
    @Published private(set) var artworkRevision = 0
    @Published var settings: PlayerSettings { didSet { if settings != store.settings { store.settings = settings; scheduleSave(); prepareLists() } } }
    @Published var importMessages: [String] = []
    /// Something to tell the user on whatever page they are.
    @Published var notice: String?
    /// Seed for "Random" sorting; changes only when the user asks to shuffle again.
    @Published var shuffleSeed: UInt64 = UInt64.random(in: 1...UInt64.max / 2) { didSet { prepareLists() } }
    /// An album whose editor a context menu asked to open (menus cannot present sheets themselves).
    @Published var pendingAlbumEdit: AlbumID?
    /// Asks the root view to open the Metadata Fetcher (menus cannot own a sheet).
    @Published var pendingFetch: FetchTarget?
    /// A song whose information is to be edited, or shown.
    @Published var pendingTags: Track?
    @Published var pendingInfo: Track?
    /// Asks the root view for the Apple Music links of an artist or an album (menus cannot own a sheet).
    @Published var pendingLinks: LinkRequest?
    /// Asks the root view to open a page on the selected tab (Now Playing closes itself first).
    @Published var pendingPage: PageRoute?
    /// Something to share, a playlist to edit, and a shared file to import (asked for by menus or by opening a file).
    @Published var pendingShare: ShareSubject?
    @Published var pendingPlaylistEdit: UUID?
    /// Where the playlist editor opens. Set together with `pendingPlaylistEdit`.
    enum PlaylistEditFocus { case all, artwork, name, details }
    private(set) var playlistEditFocus = PlaylistEditFocus.all
    func openPlaylistEditor(_ id: UUID, _ focus: PlaylistEditFocus = .all) { playlistEditFocus = focus; pendingPlaylistEdit = id }
    @Published var pendingShareImport: URL?
    /// A finished file for the system's share sheet.
    @Published var pendingFile: URL?
    @Published private(set) var importing = false

    private var saveWork: DispatchWorkItem?
    /// Every write goes through this queue, so an older library can never replace a newer one.
    private let saveQueue = DispatchQueue(label: "Seemless library saving", qos: .utility)
    /// Fires after favourites change (the lock screen's like command follows it).
    let favoritesChanged = PassthroughSubject<Void, Never>()
    /// Fires with a song's id after "Never Loop This Song" changed.
    let loopExclusionChanged = PassthroughSubject<UUID, Never>()
    /// Fires when songs, playlists or loops were changed by the user (not by playback alone).
    let contentChanged = PassthroughSubject<Void, Never>()

    /// `files`: the folder in Files for the songs. Nil (tests): they stay in `directory`.
    init(directory: URL, files: URL? = nil) throws {
        store = try LibraryStore(directory: directory, filesDirectory: files)
        // before anything plays: songs from earlier versions move into Files, and changed information moves its file
        let found = store.findMoved()
        if store.shelve(problem: LibraryModel.notShelved) + found > 0 { try? store.save() }
        history = try HistoryStore(directory: directory)
        artworkStore = ArtworkStore(directory: store.artworkDirectory)
        settings = store.settings
        refresh()
        if tracks.isEmpty { prepareLists() }
        folders = MusicFolderService(library: self)
        visible = ResourceGovernor.shared.$inBackground.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] hidden in
            guard let self, !hidden, self.indexStale else { return }
            self.rebuildIndex(self.tracks, inBackground: true)
        }
    }

    /// On My iPhone › Seemless › Music
    static func filesDirectory() -> URL { FilesLocations.folder("Music") }
    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Seemless", isDirectory: true)
    }

    private static func notShelved(_ e: Error) { Diagnostics.shared.log.record(.background, "song could not be put into Files", error: e) }
    /// Puts a song that just joined the library into its folder in Files.
    private func shelve(_ id: UUID) { store.shelve(only: [id], problem: Self.notShelved) }

    func refresh() {
        let list = store.tracks
        if list != tracks {
            let fewer = list.count < tracks.count
            tracks = list
            trackById = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // a large library is indexed once for several changes in a row
            if list.count < 1500 || index.tracks.isEmpty { rebuildIndex(list) } else { scheduleIndexRebuild(after: 0.4) }
            if index.tracks.isEmpty, list.count >= 1500 { lists.prepareSongs(list, settings, seed: shuffleSeed) }
            if fewer { lists.songs.keep { trackById[$0] != nil } }
        }
        refreshRest()
    }

    /// What is not a song.
    private func refreshRest() {
        // each assignment redraws every screen that shows the library, so only real changes are published
        let newLoops = store.allLoops
        if newLoops != loops { loops = newLoops }
        if store.playlists != playlists { playlists = store.playlists }
        if store.smartPlaylists != smartPlaylists { smartPlaylists = store.smartPlaylists }
        refreshFavoriteAlbums()
        contentChanged.send()
    }

    /// One song was changed: only this one is compared and replaced.
    func refresh(only id: UUID) {
        guard let new = store.track(id), store.tracks.count == tracks.count, let i = tracks.firstIndex(where: { $0.id == id }) else { refresh(); return }
        if new != tracks[i] {
            trackById[id] = new
            tracks[i] = new
            if tracks.count < 1500 { rebuildIndex(tracks) } else { scheduleIndexRebuild(after: 0.4) }
        }
        refreshRest()
    }

    /// Also remembered with its time, so the other iPhone's older listens do not come back with the next sync.
    func clearHistory() {
        store.noteHistoryCleared()
        history.clear(); historyChanged(); scheduleSave()
    }

    func historyChanged() { historyVersion += 1; schedulePlaybackSave() }

    /// A change that playback makes by itself (last played, counts, loudness): only this song is replaced,
    /// and albums and artists are rebuilt a little later in the background, so that starting a song
    /// costs the same in a library of any size.
    func updateFromPlayback(_ id: UUID, _ change: (inout Track) -> Void) {
        store.update(id, change)
        guard let new = store.track(id), new != trackById[id], let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        trackById[id] = new
        tracks[i] = new
        scheduleIndexRebuild()
        schedulePlaybackSave()
    }

    func updateLoopFromPlayback(_ id: UUID, _ change: (inout SavedLoop) -> Void) {
        store.updateLoop(id, change)
        let newLoops = store.allLoops
        if newLoops != loops { loops = newLoops }
        schedulePlaybackSave()
    }

    private var indexWork: DispatchWorkItem?
    private var visible: AnyCancellable?
    private var indexDue = Date.distantFuture
    private func scheduleIndexRebuild(after wait: TimeInterval = 3) {
        let due = Date().addingTimeInterval(wait)
        if indexWork != nil { if indexDue <= due { return }; indexWork?.cancel() }
        indexDue = due
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.indexWork = nil
            self.rebuildIndex(self.tracks, inBackground: true)
        }
        indexWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    /// Small libraries are indexed at once (so the UI never shows a stale album); large ones in the background.
    /// While nobody can see the app it waits until it is opened again, and never more than one is being built.
    private func rebuildIndex(_ list: [Track], inBackground: Bool = false) {
        if ResourceGovernor.shared.inBackground, !index.tracks.isEmpty { indexStale = true; return }
        indexStale = false
        indexGeneration += 1
        let gen = indexGeneration
        if list.count < 1500 && !inBackground { take(LibraryIndex(tracks: list, generation: gen)); return }
        if indexBuilding { indexAgain = true; return }
        indexBuilding = true
        indexQueue.async { [weak self] in
            let built = LibraryIndex(tracks: list, generation: gen)
            DispatchQueue.main.async {
                guard let self else { return }
                self.indexBuilding = false
                if built.generation > self.index.generation { self.take(built) }
                if self.indexAgain { self.indexAgain = false; self.rebuildIndex(self.tracks, inBackground: true) }
            }
        }
    }
    private var indexStale = false, indexBuilding = false, indexAgain = false
    private func take(_ new: LibraryIndex) {
        let old = index
        index = new
        // albums and artists whose songs were renamed stay favourites
        if store.followRenames(from: old, to: new) { refreshFavoriteAlbums(); scheduleSave() }
        prepareLists()
    }
    private func prepareLists() {
        // at launch the albums and artists are still being found: that is not an empty library
        guard !index.tracks.isEmpty || tracks.isEmpty else { return }
        lists.prepare(index, settings, seed: shuffleSeed, favoriteAlbums: favoriteAlbums, favoriteArtists: favoriteArtists)
    }
    private func refreshFavoriteAlbums() {
        let l = store.favoriteAlbums.sorted { $0.favoritedAt != $1.favoritedAt ? $0.favoritedAt > $1.favoritedAt : $0.key < $1.key }
        let artists = store.favoriteArtists
        guard l != favoriteAlbums || artists != favoriteArtists else { return }
        if l != favoriteAlbums { favoriteAlbums = l }
        if artists != favoriteArtists { favoriteArtists = artists }
        prepareLists()
    }

    /// Saves shortly after the last change (several edits in a row are written once), off the main thread. The library
    /// is one file that is written as a whole, so while changes keep coming (tags being fixed) it is written less often.
    /// Leaving the app saves at once.
    func scheduleSave() {
        saveWork?.cancel()
        let hidden = ResourceGovernor.shared.inBackground, now = Date()
        recentSaves.removeAll { abs(now.timeIntervalSince($0)) > 60 }
        let gap: TimeInterval = hidden ? 60 : recentSaves.count < 6 ? 0 : 8, since = now.timeIntervalSince(lastLibrarySave)
        let wait = since >= 0 && since < gap ? max(0.4, gap - since) : 0.4
        let w = DispatchWorkItem { [weak self] in self?.saveInBackground() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    private var lastLibrarySave = Date.distantPast { didSet { recentSaves.append(lastLibrarySave) } }
    private var recentSaves: [Date] = []
    /// Writes now what is still waiting to be written.
    func savePending() { if saveWork != nil || librarySavePending { saveInBackground() } }
    private var playbackSavePending = false
    /// Counts and positions change all the time while music plays: new listens are written at once (they
    /// are small), the whole library every two minutes, in the background every five. The
    /// listens are what counts: the library only repeats how often and when a song was played.
    private func schedulePlaybackSave() {
        guard !playbackSavePending else { return }
        playbackSavePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.playbackSavePending = false
            let write = self.history.saveJob(full: false)
            self.saveQueue.async { [weak self] in self?.perform(write) }
            let since = Date().timeIntervalSince(self.lastLibrarySave)
            let wait = (ResourceGovernor.shared.inBackground ? 300 : 120) - max(0, since)
            if wait <= 0 { self.saveInBackground() }
            else if !self.librarySavePending {
                self.librarySavePending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.librarySavePending else { return }
                    self.saveInBackground()
                }
            }
        }
    }
    private var librarySavePending = false

    private func saveInBackground() {
        librarySavePending = false
        saveWork?.cancel(); saveWork = nil
        lastLibrarySave = Date()
        let jobs = [store.saveJob(), history.saveJob(full: false)]
        saveQueue.async { [weak self] in for j in jobs { self?.perform(j) } }
    }

    private func perform(_ job: () throws -> Void) {
        do { try job() } catch {
            Diagnostics.shared.log.record(.background, "library could not be saved", error: error)
            let text = "Could not save the library: \(error.localizedDescription)"
            DispatchQueue.main.async { if self.importMessages.last != text { self.importMessages.append(text) } }
        }
    }

    /// Leaving the app: everything is written, but nobody waits for it. `done` when it is on disk.
    func saveOnLeaving(_ done: @escaping () -> Void) {
        saveWork?.cancel(); saveWork = nil
        librarySavePending = false
        lastLibrarySave = Date()
        let jobs = [store.saveJob(), history.saveJob(full: true)]
        saveQueue.async { [weak self] in
            for j in jobs { self?.perform(j) }
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Writes everything and returns when it is on disk (before a backup, after an import).
    func saveNow() {
        saveWork?.cancel(); saveWork = nil
        librarySavePending = false
        lastLibrarySave = Date()
        let library = store.saveJob(), listens = history.saveJob(full: true)
        do { try saveQueue.sync { try library(); try listens() } } catch { importMessages.append("Could not save the library: \(error.localizedDescription)") }
    }

    // MARK: queries

    func track(_ id: UUID) -> Track? { trackById[id] }
    /// The same as `fileURL`, for use on another thread.
    func locator() -> @Sendable (Track) -> URL {
        let places = store.places
        var roots: [UUID: URL] = [:]
        for f in store.folders { if let u = folders?.resolve(f) { roots[f.id] = u } }
        let bases = roots
        return { t in
            if t.isFromFolder, let id = t.folderId, let rel = t.relativePath, let base = bases[id] { return base.appendingPathComponent(rel) }
            return places.url(t.fileName)
        }
    }
    /// Where a song's audio is: Seemless's own copy, or the file in one of the user's music folders.
    func fileURL(_ t: Track) -> URL {
        if t.isFromFolder, let u = folders?.fileURL(t) { return u }
        return store.fileURL(for: t)
    }
    func isAvailable(_ t: Track) -> Bool { FileManager.default.isReadableFile(atPath: fileURL(t).path) }
    func loops(for id: UUID) -> [SavedLoop] { store.loops(for: id) }
    func analysis(for id: UUID) -> AnalysisRecord? { store.analysis(for: id) }
    var recentlyPlayed: [Track] { store.recentlyPlayed(limit: 12) }

    // MARK: changes

    func artworkChanged(_ id: UUID) { artworkStore.invalidate(id); artworkRevision += 1 }

    /// After a restore: everything is read again from the store.
    func reloadAfterRestore() {
        // only what the restore brought: other songs may be playing
        let arrived = Set(store.tracks.filter { !$0.fileName.contains("/") }.map(\.id))
        if store.shelve(only: arrived, problem: Self.notShelved) > 0 { scheduleSave() }
        settings = store.settings
        tracks = []          // forces the index and lookups to rebuild
        refresh()
        artworkStore.invalidateAll()
        artworkRevision += 1
        historyChanged()
        for f in store.folders { folders.resolve(f) }
    }

    /// A song started playing. The play itself is counted by `ListeningService` once enough was heard.
    func markStarted(_ id: UUID) { updateFromPlayback(id) { $0.lastPlayedAt = Date() } }

    func remove(_ ids: [UUID]) {
        for id in ids { store.remove(id, deleteLoops: false); artworkStore.invalidate(id) }
        refresh(); scheduleSave()
    }

    @discardableResult
    func saveLoop(_ loop: SavedLoop, select: Bool = true) -> SavedLoop {
        store.saveLoop(loop, select: select); refresh(); scheduleSave(); return loop
    }

    func updateLoop(_ id: UUID, _ change: (inout SavedLoop) -> Void) { store.updateLoop(id, change); refresh(); scheduleSave() }
    func deleteLoop(_ id: UUID) { store.deleteLoop(id); refresh(); scheduleSave() }
    func selectLoop(_ id: UUID?, for track: UUID) { store.selectLoop(id, for: track); refresh(); scheduleSave() }

    func setAnalysis(_ record: AnalysisRecord) { store.setAnalysis(record); refresh(); scheduleSave() }

    // MARK: import

    /// Imports files chosen in the document picker (or opened from Files).
    /// Adds an imported song. When the library knows the song but had no music for it (synced from the other
    /// iPhone, or restored from a backup without audio), that song gets the file and is returned.
    func receive(_ new: Track) -> Track? {
        guard let t = store.attachAudio(new, isMissing: { !self.isAvailable($0) }) else { store.add(new); shelve(new.id); return nil }
        shelve(t.id)
        if !t.hasArtwork, new.hasArtwork, (try? FileManager.default.moveItem(at: store.artworkURL(for: new.id), to: store.artworkURL(for: t.id))) != nil {
            store.update(t.id) { $0.hasArtwork = true }
        } else { try? FileManager.default.removeItem(at: store.artworkURL(for: new.id)) }
        artworkChanged(t.id)
        return store.track(t.id)
    }

    func importFiles(_ urls: [URL], completion: @escaping ([Track]) -> Void = { _ in }) { importFiles(urls, describedBy: { _, _ in }, completion: completion) }

    /// `describe` may complete what a file says about itself before the song joins the library.
    func importFiles(_ urls: [URL], describedBy describe: @escaping (URL, inout Track) -> Void, completion: @escaping ([Track]) -> Void) {
        importing = true
        let musicDir = store.musicDirectory
        let artDir = store.artworkDirectory
        DispatchQueue.global(qos: .userInitiated).async {
            var added: [Track] = []
            var messages: [String] = []
            for url in urls {
                switch LibraryImporter.importFile(url, musicDirectory: musicDir, artworkDirectory: artDir) {
                case .success(var t): describe(url, &t); added.append(t)
                case .failure(let e): messages.append("\(url.lastPathComponent): \(e.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                // music for songs that are here without it goes to those songs
                var arrived = 0
                for i in added.indices { if let t = self.receive(added[i]) { added[i] = t; arrived += 1 } else if let t = self.store.track(added[i].id) { added[i] = t } }
                self.refresh()
                self.importMessages.append(contentsOf: messages)
                if !added.isEmpty { self.importMessages.append("Imported \(added.count) song\(added.count == 1 ? "" : "s")." + (arrived > 0 ? " \(arrived) of them \(arrived == 1 ? "was" : "were") waiting for \(arrived == 1 ? "its" : "their") music." : "")) }
                self.importing = false
                self.saveNow()
                completion(added)
            }
        }
    }
}
