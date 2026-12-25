import Foundation
import Combine
import UIKit
import SeemlessCore

/// The music library as SwiftUI sees it: tracks, saved loops, analysis results and settings, backed by
/// `LibraryStore` (JSON in Application Support). Main thread only.
final class LibraryModel: ObservableObject {
    let store: LibraryStore
    let history: HistoryStore
    @Published private(set) var tracks: [Track] = []
    /// Albums and artists with stable identifiers, sorting and search (rebuilt off the main thread for large libraries).
    @Published private(set) var index = LibraryIndex.empty
    private var trackById: [UUID: Track] = [:]
    private var indexGeneration = 0
    private let indexQueue = DispatchQueue(label: "Seemless library index", qos: .userInitiated)
    let artworkStore: ArtworkStore
    private(set) var folders: MusicFolderService!
    lazy var backup = BackupService(library: self)
    @Published private(set) var loops: [SavedLoop] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var smartPlaylists: [SmartPlaylist] = []
    /// Bumped whenever listening history changes (statistics views observe it).
    @Published private(set) var historyVersion = 0
    /// Bumped when an artwork file changes (edited tags), so artwork views reload.
    @Published private(set) var artworkRevision = 0
    @Published var settings: PlayerSettings { didSet { if settings != store.settings { store.settings = settings; scheduleSave() } } }
    @Published var importMessages: [String] = []
    /// Seed for "Random" sorting; changes only when the user asks to shuffle again.
    @Published var shuffleSeed: UInt64 = UInt64.random(in: 1...UInt64.max / 2)
    /// An album whose editor a context menu asked to open (menus cannot present sheets themselves).
    @Published var pendingAlbumEdit: AlbumID?
    @Published private(set) var importing = false

    private var saveWork: DispatchWorkItem?
    /// Fires after favourites change (the lock screen's like command follows it).
    let favoritesChanged = PassthroughSubject<Void, Never>()

    init(directory: URL) throws {
        store = try LibraryStore(directory: directory)
        history = try HistoryStore(directory: directory)
        artworkStore = ArtworkStore(directory: store.artworkDirectory)
        settings = store.settings
        refresh()
        folders = MusicFolderService(library: self)
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Seemless", isDirectory: true)
    }

    func refresh() {
        let list = store.tracks
        if list != tracks {
            tracks = list
            trackById = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            rebuildIndex(list)
        }
        loops = store.allLoops
        playlists = store.playlists
        smartPlaylists = store.smartPlaylists
    }

    func historyChanged() { historyVersion += 1; scheduleSave() }

    /// Small libraries are indexed at once (so the UI never shows a stale album); large ones in the background.
    private func rebuildIndex(_ list: [Track]) {
        indexGeneration += 1
        let gen = indexGeneration
        if list.count < 1500 { index = LibraryIndex(tracks: list, generation: gen); return }
        indexQueue.async { [weak self] in
            let built = LibraryIndex(tracks: list, generation: gen)
            DispatchQueue.main.async { if let self, self.indexGeneration == gen { self.index = built } }
        }
    }

    /// Saves shortly after the last change (several edits in a row are written once).
    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func saveNow() {
        saveWork?.cancel()
        do { try store.save(); try history.save() } catch { importMessages.append("Could not save the library: \(error.localizedDescription)") }
    }

    // MARK: queries

    func track(_ id: UUID) -> Track? { trackById[id] }
    /// Where a song's audio is: Seemless's own copy, or the file in one of the user's music folders.
    func fileURL(_ t: Track) -> URL {
        if t.isFromFolder, let u = folders?.fileURL(t) { return u }
        return store.fileURL(for: t)
    }
    func isAvailable(_ t: Track) -> Bool { FileManager.default.isReadableFile(atPath: fileURL(t).path) }
    func loops(for id: UUID) -> [SavedLoop] { store.loops(for: id) }
    func analysis(for id: UUID) -> AnalysisRecord? { store.analysis(for: id) }
    var recentlyPlayed: [Track] { store.recentlyPlayed(limit: 12) }

    /// Artwork for Now Playing and the lock screen (decoded at up to 1024 px, cached). Lists and grids
    /// use `ArtworkImage`, which loads small thumbnails asynchronously instead.
    func artwork(for t: Track) -> UIImage? {
        guard t.hasArtwork else { return nil }
        return artworkStore.imageNow(t.id, maxPixel: 1024)
    }

    // MARK: changes

    func artworkChanged(_ id: UUID) { artworkStore.invalidate(id); artworkRevision += 1 }

    /// After a restore: everything is read again from the store.
    func reloadAfterRestore() {
        settings = store.settings
        tracks = []          // forces the index and lookups to rebuild
        refresh()
        artworkStore.invalidateAll()
        artworkRevision += 1
        historyChanged()
        for f in store.folders { folders.resolve(f) }
    }

    func markPlayed(_ id: UUID) { store.markPlayed(id); refresh(); scheduleSave() }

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
    func importFiles(_ urls: [URL], completion: @escaping ([Track]) -> Void = { _ in }) {
        importing = true
        let musicDir = store.musicDirectory
        let artDir = store.artworkDirectory
        DispatchQueue.global(qos: .userInitiated).async {
            var added: [Track] = []
            var messages: [String] = []
            for url in urls {
                switch LibraryImporter.importFile(url, musicDirectory: musicDir, artworkDirectory: artDir) {
                case .success(let t): added.append(t)
                case .failure(let e): messages.append("\(url.lastPathComponent): \(e.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                for t in added { self.store.add(t) }
                self.refresh()
                self.importMessages.append(contentsOf: messages)
                if !added.isEmpty { self.importMessages.append("Imported \(added.count) song\(added.count == 1 ? "" : "s").") }
                self.importing = false
                self.saveNow()
                completion(added)
            }
        }
    }
}
