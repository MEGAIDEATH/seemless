import Foundation
import SeemlessCore

/// Music folders: folders the user picked in Files (on the iPhone, iCloud Drive or another provider).
/// Seemless keeps a security-scoped bookmark to each, scans it (with subfolders) in the background,
/// and either plays the songs where they are or copies them in, as chosen per folder. Removing a
/// folder only removes its songs from Seemless; nothing in the folder is ever deleted.
final class MusicFolderService: ObservableObject {
    enum Status: Equatable {
        case ready, scanning(done: Int, total: Int), needsAccess(String), unavailable(String)
        var label: String {
            switch self {
            case .ready: return "Up to date"
            case .scanning(let d, let t): return t > 0 ? "Scanning \(d) of \(t)…" : "Scanning…"
            case .needsAccess(let r): return r
            case .unavailable(let r): return r
            }
        }
    }

    @Published private(set) var status: [UUID: Status] = [:]
    @Published private(set) var lastMessage: String?
    private unowned let library: LibraryModel
    /// Resolved folder URLs whose security scope is open for this session.
    private var open: [UUID: URL] = [:]
    private var cancelled: Set<UUID> = []
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "Seemless folder scan", qos: .utility)

    init(library: LibraryModel) {
        self.library = library
        for f in library.store.folders { _ = resolve(f) }
    }

    var folders: [MusicFolder] { library.store.folders }

    /// The folder's URL with access started (refreshing a stale bookmark), or nil with the reason in `status`.
    @discardableResult
    func resolve(_ f: MusicFolder) -> URL? {
        if let u = open[f.id] { return u }
        guard !f.bookmark.isEmpty else {
            status[f.id] = .needsAccess("Choose the folder again to give Seemless access (access does not carry over from a backup or another device).")
            return nil
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: f.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            status[f.id] = .needsAccess("Seemless lost access to this folder. Choose it again.")
            return nil
        }
        guard url.startAccessingSecurityScopedResource() else {
            status[f.id] = .needsAccess("iOS no longer allows access to this folder. Choose it again.")
            return nil
        }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            library.store.updateFolders { list in if let i = list.firstIndex(where: { $0.id == f.id }) { list[i].bookmark = fresh } }
            library.scheduleSave()
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            status[f.id] = .unavailable("The folder is not available (deleted, renamed, or its storage is offline).")
            url.stopAccessingSecurityScopedResource()
            return nil
        }
        open[f.id] = url
        if status[f.id] == nil || status[f.id] != .ready { status[f.id] = .ready }
        return url
    }

    func fileURL(_ t: Track) -> URL? {
        guard let fid = t.folderId, let rel = t.relativePath, let f = folders.first(where: { $0.id == fid }), let base = resolve(f) else { return nil }
        return base.appendingPathComponent(rel)
    }

    // MARK: add / remove

    /// Adds a folder chosen with the folder picker and scans it.
    func add(_ url: URL, copyFiles: Bool) {
        let ok = url.startAccessingSecurityScopedResource()
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            if ok { url.stopAccessingSecurityScopedResource() }
            lastMessage = "Seemless could not keep access to “\(url.lastPathComponent)”."
            return
        }
        if let existing = folders.first(where: { $0.displayPath == url.path }) {
            if ok { url.stopAccessingSecurityScopedResource() }
            lastMessage = "“\(existing.name)” is already a music folder."
            return
        }
        let f = MusicFolder(name: url.lastPathComponent, bookmark: data, displayPath: url.path, copyFiles: copyFiles)
        library.store.updateFolders { $0.append(f) }
        library.saveNow()
        if ok { open[f.id] = url }
        status[f.id] = .ready
        objectWillChange.send()
        rescan(f.id)
    }

    /// Removes the folder and its songs from Seemless (saved loops are kept); files are untouched.
    func remove(_ id: UUID) {
        cancel(id)
        let ids = library.tracks.filter { $0.folderId == id }.map(\.id)
        library.remove(ids)
        library.store.updateFolders { $0.removeAll { $0.id == id } }
        open[id]?.stopAccessingSecurityScopedResource()
        open[id] = nil; status[id] = nil
        library.saveNow()
        objectWillChange.send()
    }

    func cancel(_ id: UUID) { lock.lock(); cancelled.insert(id); lock.unlock() }
    private func isCancelled(_ id: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return cancelled.contains(id) }

    func rescanAll() { for f in folders { rescan(f.id) } }

    // MARK: scanning

    /// Finds the folder's audio files (with subfolders) in the background. New files are added; files
    /// already in the library (same place, or the same audio) are skipped; songs whose files went away
    /// stay in the library, marked missing.
    func rescan(_ id: UUID) {
        guard let f = folders.first(where: { $0.id == id }) else { return }
        if case .scanning = status[id] { return }
        guard let base = resolve(f) else { return }
        lock.lock(); cancelled.remove(id); lock.unlock()
        status[id] = .scanning(done: 0, total: 0)
        let known = Set(library.tracks.compactMap { $0.folderId == id ? $0.relativePath : nil })
        var hashes = Set(library.tracks.compactMap { $0.isPlaceholder ? nil : $0.contentHash })
        let musicDir = library.store.musicDirectory, artDir = library.store.artworkDirectory
        queue.async { [weak self] in
            guard let self else { return }
            let files = Self.audioFiles(in: base)
            var added: [Track] = [], skipped = 0, failed = 0
            for (i, rel) in files.enumerated() {
                if self.isCancelled(id) { break }
                if i % 10 == 0 { DispatchQueue.main.async { self.status[id] = .scanning(done: i, total: files.count) } }
                if known.contains(rel) { continue }
                let url = base.appendingPathComponent(rel)
                let hash = try? FileIdentity.quickHash(url)
                if let hash, hashes.contains(hash) { skipped += 1; continue }
                let result = f.copyFiles ? LibraryImporter.importFile(url, musicDirectory: musicDir, artworkDirectory: artDir)
                                         : LibraryImporter.describeInPlace(url, folderId: id, relativePath: rel, artworkDirectory: artDir)
                switch result {
                case .success(var t):
                    t.contentHash = hash
                    if f.copyFiles { t.folderId = nil; t.relativePath = nil }
                    added.append(t); if let hash { hashes.insert(hash) }
                case .failure: failed += 1
                }
            }
            let wasCancelled = self.isCancelled(id)
            DispatchQueue.main.async {
                for t in added { _ = self.library.receive(t) }
                let count = self.library.store.tracks.filter { $0.folderId == id }.count
                self.library.store.updateFolders { list in
                    if let i = list.firstIndex(where: { $0.id == id }) { list[i].lastScanAt = Date(); list[i].trackCount = f.copyFiles ? (list[i].trackCount + added.count) : count }
                }
                self.library.refresh()
                self.library.saveNow()
                self.status[id] = .ready
                var parts = ["“\(f.name)”: \(added.count) new song\(added.count == 1 ? "" : "s")"]
                if skipped > 0 { parts.append("\(skipped) already in the library") }
                if failed > 0 { parts.append("\(failed) could not be read") }
                if wasCancelled { parts.append("scan stopped") }
                self.lastMessage = parts.joined(separator: ", ") + "."
            }
        }
    }

    /// Paths (relative to `base`) of supported audio files, sorted, skipping hidden files and packages.
    static func audioFiles(in base: URL) -> [String] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let basePath = base.standardizedFileURL.path
        var out: [String] = []
        for case let u as URL in e {
            guard Decoders.supportedExtensions.contains(u.pathExtension.lowercased()),
                  (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            var p = u.standardizedFileURL.path
            if p.hasPrefix(basePath) { p.removeFirst(basePath.count) }
            while p.hasPrefix("/") { p.removeFirst() }
            out.append(p)
        }
        return out.sorted()
    }
}
