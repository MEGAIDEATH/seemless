import UIKit
import SeemlessCore

/// Imports ZIP files with songs: from the file picker, from other apps (Files, Mail, Safari, AirDrop…) and from a
/// computer (`ComputerReceiver`). One file after the other, song by song, so a large ZIP needs little memory and
/// songs that were added stay when it is stopped. Use on the main thread.
final class ArchiveImportService: ObservableObject {
    struct Outcome {
        var added = 0
        /// Files that are in the library already, byte for byte.
        var known = 0
        /// Songs that could not be added, with the reason.
        var problems: [String] = []
        var stopped = false

        var text: String {
            var s: [String] = []
            if added > 0 || known == 0 { s.append(added == 0 ? "No songs were added" : "\(added) song\(added == 1 ? "" : "s") added") }
            if known > 0 { s.append("\(known) already in your library") }
            if !problems.isEmpty { s.append("\(problems.count) could not be added") }
            return s.joined(separator: ", ") + "."
        }
    }
    struct Progress: Equatable { var file: String; var done = 0; var total = 0; var song: String? }
    struct Finished: Identifiable { let id = UUID(); let file: String; let outcome: Result<Outcome, Error> }
    struct Problem: LocalizedError { let text: String; var errorDescription: String? { text } }

    /// The import going on now.
    @Published private(set) var progress: Progress?
    /// What was imported since the page was opened.
    @Published private(set) var finished: [Finished] = []
    /// The import page (RootView shows it).
    @Published var showing = false { didSet { if !showing { finished = [] } } }

    private unowned let library: LibraryModel
    private let queue = DispatchQueue(label: "Seemless ZIP import", qos: .userInitiated)
    private let lock = NSLock()
    private var stopping = false
    private var waiting = 0
    private var background = UIBackgroundTaskIdentifier.invalid

    /// Receive from Computer goes on when its page is closed or Seemless is left.
    lazy var receiver = ComputerReceiver(importer: self)

    init(library: LibraryModel) { self.library = library }

    // MARK: opening

    /// ZIP files from the picker or another app. Seemless's own ZIPs (backups) go where they belong.
    func open(_ urls: [URL]) {
        for url in urls {
            queue.async {
                let kind = Self.reading(url) { u in try SongArchive(StreamingZip.Reader(url: u, foreign: true)).kind }
                DispatchQueue.main.async {
                    switch kind {
                    case .success(.backup): self.library.openBackup(url)
                    case .success(.loops): self.library.importMessages.append("“\(url.lastPathComponent)” holds saved loops. Import it in Settings › Import Loops.")
                    case .success(.shared): self.library.pendingShareImport = url
                    default:
                        self.showing = true
                        let name = url.lastPathComponent
                        self.add(url, named: name, removeAfter: Self.isCopy(url)) { r in
                            if self.showing { self.finished.append(Finished(file: name, outcome: r)); return }
                            // its page was closed meanwhile
                            switch r {
                            case .success(let o): self.library.notice = "“\(name)”: \(o.text)" + (o.problems.first.map { "\n\($0)" } ?? "")
                            case .failure(let e): self.library.notice = "“\(name)”: \(e.localizedDescription)"
                            }
                        }
                    }
                }
            }
        }
    }

    /// Imports a ZIP or a single song. `removeAfter`: a copy made for Seemless, removed when all of it was added.
    func add(_ url: URL, named name: String, removeAfter: Bool, progress report: @escaping (Progress) -> Void = { _ in }, done: @escaping (Result<Outcome, Error>) -> Void) {
        if waiting == 0 {
            set(stopping: false)
            background = UIApplication.shared.beginBackgroundTask(withName: "ZIP import") { [weak self] in self?.endBackground() }
        }
        waiting += 1
        queue.async {
            let tell: (Progress) -> Void = { p in DispatchQueue.main.async { self.progress = p; report(p) } }
            tell(Progress(file: name))
            let r = Self.reading(url) { u in
                url.pathExtension.lowercased() == "zip" ? try self.unpack(u, name, tell) : try self.single(u, name)
            }
            if removeAfter, case .success(let o) = r, o.problems.isEmpty, !o.stopped { try? FileManager.default.removeItem(at: url) }
            if case .failure(let e) = r { Diagnostics.shared.log.record(.app, "ZIP import failed", error: e) }
            DispatchQueue.main.async {
                self.waiting -= 1
                if self.waiting == 0 { self.progress = nil; self.library.saveNow(); self.endBackground() }
                done(r)
            }
        }
    }

    /// Stops after the current song, and leaves out the files still waiting.
    func stop() { set(stopping: true) }
    private func set(stopping s: Bool) { lock.lock(); stopping = s; lock.unlock() }
    private var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background); background = .invalid
    }

    /// iOS puts files another app hands over into Documents/Inbox, as a copy of Seemless's own.
    private static func isCopy(_ u: URL) -> Bool {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        return u.resolvingSymlinksInPath().path.hasPrefix(docs.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path + "/")
    }

    /// Reads a file where it is; one in iCloud Drive is fetched first.
    private static func reading<T>(_ url: URL, _ body: (URL) throws -> T) -> Result<T, Error> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var problem: NSError?, result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { u in result = Result { try body(u) } }
        return result ?? .failure(problem ?? CocoaError(.fileReadUnknown))
    }

    // MARK: importing (on the queue)

    /// Songs with the same size, to compare the contents of.
    private struct Known {
        var bySize: [Int64: [(hash: String?, url: URL)]] = [:]
        mutating func contains(_ hash: String, size: Int64) -> Bool {
            guard var l = bySize[size] else { return false }
            defer { bySize[size] = l }
            for i in l.indices {
                if l[i].hash == nil { l[i].hash = try? FileIdentity.quickHash(l[i].url) }
                if l[i].hash == hash { return true }
            }
            return false
        }
    }
    private func known() -> Known {
        // the main thread never waits for this queue
        let songs = DispatchQueue.main.sync { self.library.tracks.filter { !$0.isPlaceholder }.map { ($0.fileSize, $0.contentHash, self.library.fileURL($0)) } }
        var k = Known()
        // a song whose file is gone is not "already there"
        for (size, hash, url) in songs where FileManager.default.isReadableFile(atPath: url.path) { k.bySize[size, default: []].append((hash, url)) }
        return k
    }

    private func unpack(_ url: URL, _ name: String, _ tell: (Progress) -> Void) throws -> Outcome {
        let zip: StreamingZip.Reader
        do { zip = try StreamingZip.Reader(url: url, foreign: true) }
        catch { throw Problem(text: "This ZIP file is damaged or incomplete. Download or make it again.") }
        let archive = SongArchive(zip)
        guard !archive.songs.isEmpty else { throw Problem(text: archive.nothingReason) }
        guard !archive.isLocked else { throw Problem(text: "This ZIP file has a password. Unpack it on a computer first, then make a ZIP without one.") }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("SeemlessZip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var known = self.known(), outcome = Outcome(), ready: [Track] = [], state = Progress(file: name, total: archive.songs.count)
        for (i, song) in archive.songs.enumerated() {
            if isStopping { outcome.stopped = true; break }
            state.done = i; state.song = song.fileName
            tell(state)
            autoreleasepool {
                let file = work.appendingPathComponent("song.\(song.fileExtension)")
                defer { try? fm.removeItem(at: file) }
                do {
                    guard song.entry.size < UInt64(max(0, Self.freeSpace() - (100 << 20))) else { throw Problem(text: "There is not enough free space on this iPhone.") }
                    try zip.unpack(song.entry, to: file)
                    guard let t = try take(file, named: song.fileName, &known, { t in self.complete(&t, song, zip) }) else { outcome.known += 1; return }
                    ready.append(t); outcome.added += 1
                } catch { outcome.problems.append("\(song.fileName): \(error.localizedDescription)") }
            }
            if ready.count >= 10 { deliver(&ready) }
        }
        outcome.problems += archive.unplayable.map { "\($0): Seemless cannot play this format." }
        deliver(&ready)
        return outcome
    }

    private func single(_ url: URL, _ name: String) throws -> Outcome {
        if isStopping { return Outcome(stopped: true) }
        var known = self.known()
        guard let t = try take(url, named: name, &known, { _ in }) else { return Outcome(known: 1) }
        var l = [t]
        deliver(&l)
        return Outcome(added: 1)
    }

    /// Moves a song into Seemless's storage and reads its tags. Nil: exactly this file is in the library.
    private func take(_ file: URL, named name: String, _ known: inout Known, _ complete: (inout Track) -> Void) throws -> Track? {
        let hash = try FileIdentity.quickHash(file)
        let size = ((try FileManager.default.attributesOfItem(atPath: file.path))[.size] as? NSNumber)?.int64Value ?? 0
        if known.contains(hash, size: size) { return nil }
        var t = try LibraryImporter.adopt(file, named: name, musicDirectory: library.store.musicDirectory, artworkDirectory: library.store.artworkDirectory).get()
        t.contentHash = hash
        complete(&t)
        known.bySize[size, default: []].append((hash, library.store.musicDirectory.appendingPathComponent(t.fileName)))
        return t
    }

    /// What lies beside the song in the ZIP, where the song itself has nothing.
    private func complete(_ t: inout Track, _ song: SongArchive.Song, _ zip: StreamingZip.Reader) {
        if !t.hasArtwork, let c = song.cover, let d = try? zip.unpackedData(c, limit: 30 << 20), UIImage(data: d) != nil {
            t.hasArtwork = (try? d.write(to: library.store.artworkDirectory.appendingPathComponent("\(t.id.uuidString).img"))) != nil
        }
        if t.lyrics == nil, let l = song.lyrics, let d = try? zip.unpackedData(l, limit: 1 << 20) {
            t.lyrics = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
    }

    private func deliver(_ songs: inout [Track]) {
        guard !songs.isEmpty else { return }
        let l = songs
        songs = []
        DispatchQueue.main.async {
            for t in l { _ = self.library.receive(t) }
            self.library.refresh(); self.library.scheduleSave()
        }
    }

    static func freeSpace() -> Int64 {
        let u = FileManager.default.temporaryDirectory
        if let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return ((try? FileManager.default.attributesOfFileSystem(forPath: u.path))?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }
}

extension LibraryModel {
    /// Whatever was chosen with Import Songs, or opened from another app: songs and ZIP files.
    func importChosen(_ urls: [URL]) {
        let zips = urls.filter { $0.pathExtension.lowercased() == "zip" }, songs = urls.filter { $0.pathExtension.lowercased() != "zip" }
        if !songs.isEmpty { importFiles(songs) }
        if !zips.isEmpty { archives.open(zips) }
    }

    func openBackup(_ url: URL) {
        backup.inspect(url) { r in
            switch r {
            case .success(let i): self.backup.pendingInspection = i
            case .failure(let e): self.importMessages.append(e.localizedDescription)
            }
        }
    }
}
