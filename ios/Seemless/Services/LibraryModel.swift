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
    @Published private(set) var loops: [SavedLoop] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var smartPlaylists: [SmartPlaylist] = []
    /// Bumped whenever listening history changes (statistics views observe it).
    @Published private(set) var historyVersion = 0
    @Published var settings: PlayerSettings { didSet { if settings != store.settings { store.settings = settings; scheduleSave() } } }
    @Published var importMessages: [String] = []
    @Published private(set) var importing = false

    private var saveWork: DispatchWorkItem?
    private let artworkCache = NSCache<NSUUID, UIImage>()

    init(directory: URL) throws {
        store = try LibraryStore(directory: directory)
        history = try HistoryStore(directory: directory)
        settings = store.settings
        refresh()
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Seemless", isDirectory: true)
    }

    func refresh() {
        tracks = store.tracks
        loops = store.allLoops
        playlists = store.playlists
        smartPlaylists = store.smartPlaylists
    }

    func historyChanged() { historyVersion += 1; scheduleSave() }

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

    func track(_ id: UUID) -> Track? { tracks.first { $0.id == id } }
    func fileURL(_ t: Track) -> URL { store.fileURL(for: t) }
    func isAvailable(_ t: Track) -> Bool { store.isAvailable(t) }
    func loops(for id: UUID) -> [SavedLoop] { store.loops(for: id) }
    func analysis(for id: UUID) -> AnalysisRecord? { store.analysis(for: id) }
    var recentlyPlayed: [Track] { store.recentlyPlayed(limit: 12) }

    func artwork(for t: Track) -> UIImage? {
        guard t.hasArtwork else { return nil }
        if let img = artworkCache.object(forKey: t.id as NSUUID) { return img }
        guard let data = try? Data(contentsOf: store.artworkURL(for: t.id)), let img = UIImage(data: data) else { return nil }
        artworkCache.setObject(img, forKey: t.id as NSUUID)
        return img
    }

    // MARK: changes

    func markPlayed(_ id: UUID) { store.markPlayed(id); refresh(); scheduleSave() }

    func remove(_ ids: [UUID]) {
        for id in ids { store.remove(id, deleteLoops: false); artworkCache.removeObject(forKey: id as NSUUID) }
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
