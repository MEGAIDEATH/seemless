import Foundation
import Combine
import UIKit
import SeemlessCore

/// Keeps this library and the user's other iPhones the same, through a folder in iCloud Drive the user chose
/// (ios/SYNC.md says why not CloudKit). The merging itself is `SyncEngine`; this class finds out what is
/// here, reads and writes the folder, and puts the result into the library. iCloud Drive decides when files
/// travel, so nothing here promises a moment.
final class SyncService: ObservableObject {
    enum Status: Equatable { case off, idle, working(String), failed(String), question(Int) }
    struct Folder: Equatable { var inICloud: Bool, waitingForUpload: Int }

    @Published private(set) var status: Status = .off
    @Published private(set) var memory: SyncMemory
    /// Changes made here that no other iPhone can see yet; nil until counted.
    @Published private(set) var pending: Int?
    @Published private(set) var folder: Folder?
    /// Problems with single devices of the last sync (the rest was synchronized).
    @Published private(set) var problems: [String] = []
    /// A chosen folder that other people can open, waiting for the user's yes.
    @Published var sharedFolder: URL?

    /// Called after settings arrived from another iPhone.
    var settingsArrived: () -> Void = {}
    private unowned let library: LibraryModel
    private let file: URL
    private let queue = DispatchQueue(label: "Seemless sync", qos: .utility)
    private var bag: Set<AnyCancellable> = []
    private var running = false, again = false, applying = false
    private var finished: [() -> Void] = []

    /// Gets the pictures of songs that have none here from the internet.
    let artwork: ArtworkFinder
    var findsPictures: Bool {
        get { memory.findsPictures ?? true }
        set { memory.findsPictures = newValue; remember(); if newValue { artwork.look() } else { artwork.stop() } }
    }
    private let automatic: Bool

    var isOn: Bool { memory.enabled }
    var isWorking: Bool { if case .working = status { return true }; return false }

    init(library: LibraryModel, automatic: Bool = true) {
        self.library = library; self.automatic = automatic
        artwork = ArtworkFinder(library: library)
        file = library.store.directory.appendingPathComponent("sync.json")
        memory = SyncMemory.load(file)
        let owner = UIDevice.current.identifierForVendor?.uuidString
        if let o = memory.owner, let owner, o != owner { memory.ledger = SyncLedger(); memory.written = [:]; memory.songList = nil }
        memory.owner = owner ?? memory.owner
        status = memory.enabled ? .idle : .off
        artwork.isBusy = { [weak self] in self?.isWorking == true }
        guard automatic else { return }
        let changes = library.contentChanged.merge(with: library.$historyVersion.dropFirst().map { _ in () }, library.$settings.dropFirst().removeDuplicates().map { _ in () },
                                                   ProfileStore.shared.$image.dropFirst().map { _ in () })
        changes.filter { [weak self] in self?.applying == false && self?.isOn == true }
            .debounce(for: .seconds(20), scheduler: DispatchQueue.main).sink { [weak self] in self?.syncByItself() }.store(in: &bag)
        // the other iPhone's changes arrive in the folder without a notice Seemless could rely on
        Timer.publish(every: 300, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in if UIApplication.shared.applicationState == .active { self?.syncByItself() } }.store(in: &bag)
    }

    // MARK: choosing the folder

    /// The user picked a folder. One that is shared with other people needs a second yes: whoever can open it
    /// can read this library's statistics.
    func choose(_ url: URL, evenIfShared: Bool = false) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let shared = (try? url.resourceValues(forKeys: [.ubiquitousItemIsSharedKey]))?.ubiquitousItemIsShared == true
        if shared && !evenIfShared { sharedFolder = url; return }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            // another folder: what was written to the old one does not count
            memory.written = [:]; memory.songList = nil
            memory.bookmark = bookmark; memory.folderName = SyncFolder.root(for: url).lastPathComponent == url.lastPathComponent ? url.lastPathComponent : "\(url.lastPathComponent) › \(SyncFolder.name)"
            memory.enabled = true
            remember()
            // a copy of the library as it was before anything was merged into it
            library.saveNow()
            let fm = FileManager.default, dir = library.store.directory
            for n in ["library", "history"] {
                let copy = dir.appendingPathComponent("\(n)-before-sync.json")
                if !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: dir.appendingPathComponent("\(n).json"), to: copy) }
            }
            status = .idle
            sync()
        } catch { status = .failed("Seemless could not keep access to this folder: \(error.localizedDescription)") }
    }

    func turnOff() { memory.enabled = false; remember(); if !running { status = .off }; pending = nil; folder = nil }
    func turnOn() { guard memory.bookmark != nil else { return }; memory.enabled = true; remember(); status = .idle; sync() }
    func forgetConflicts() { memory.ledger.conflicts = []; remember() }

    /// Answers `question`: were the missing songs, playlists… meant to be deleted everywhere?
    func answer(removeEverywhere: Bool) {
        guard case .question = status else { return }
        status = .idle
        if !removeEverywhere { memory.ledger = SyncEngine.forgetting(memory.ledger); remember() }
        sync(allowDeletions: removeEverywhere)
    }

    private func remember() {
        do { try memory.save(file) } catch { Diagnostics.shared.log.record(.background, "sync state could not be saved", error: error) }
    }

    // MARK: one sync

    /// A sync nobody asked for: not with Battery Saver.
    func syncByItself() { if !library.settings.batterySaver { sync() } }

    func sync(allowDeletions: Bool = false, done: (() -> Void)? = nil) {
        if let done { finished.append(done) }
        guard isOn else { finish(); return }
        if case .question = status { finish(); return }
        guard !running else { again = true; return }
        running = true
        status = .working("Looking for changes…")
        attempt(1, allowDeletions)
    }

    private struct Prepared { var outcome: SyncOutcome; var others: SyncFolder.Others; var fetched: [String: URL]; var pictures: [String: SyncMemory.Picture]; var files: [String: URL] }

    /// Reads on the queue, then puts the result into the library on the main thread — unless the library was
    /// changed meanwhile: then once more with the new state (the last time without leaving the main thread).
    private func attempt(_ n: Int, _ allowDeletions: Bool) {
        let state = library.store.snapshot, history = library.history.records, info = artistInfo()
        let mem = memory, photo = ProfileStore.shared.url
        let missingHashes = state.tracks.filter { $0.contentHash == nil && !$0.isPlaceholder }.map { ($0.id, library.fileURL($0)) }
        let artwork = library.store.artworkDirectory, name = UIDevice.current.name, version = Self.version
        queue.async { [weak self] in
            guard let self else { return }
            var snapshot = state
            // the same recording is recognized by its audio's fingerprint, so every song gets one
            var hashes: [UUID: String] = [:]
            for (id, u) in missingHashes { if let h = try? FileIdentity.quickHash(u) { hashes[id] = h } }
            if !hashes.isEmpty { for i in snapshot.tracks.indices { if let h = hashes[snapshot.tracks[i].id] { snapshot.tracks[i].contentHash = h } } }
            let r: Result<Prepared, Error> = Result {
                try self.withFolder(mem) { folder in
                    let (digests, known, files) = Self.pictures(snapshot, artwork: artwork, photo: photo, cache: mem.pictures)
                    let others = folder.others(than: mem.ledger.device)
                    let start = SyncState(snapshot: snapshot, history: history, artistInfo: info, photo: digests["photo"],
                                          pictures: Dictionary(uniqueKeysWithValues: digests.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }))
                    let outcome = SyncEngine.sync(start, ledger: mem.ledger, remote: others.documents, deviceName: name, appVersion: version, allowDeletions: allowDeletions)
                    var fetched: [String: URL] = [:]
                    if case .merged(_, let ledger, _, _) = outcome { fetched = Self.fetch(ledger.pending, from: folder) }
                    return Prepared(outcome: outcome, others: others, fetched: fetched, pictures: known, files: files)
                }
            }
            DispatchQueue.main.async {
                switch r {
                case .failure(let e): self.fail(e)
                case .success(let p):
                    guard self.isOn else { self.end(.off); return }
                    if self.changed(since: state, history) {
                        if n < 4 { self.attempt(n + 1, allowDeletions); return }
                        self.fail(SyncProblem("Your library was changing all the time. Seemless tries again shortly.")); return
                    }
                    self.take(p, history: history, info: info)
                }
            }
        }
    }

    /// Whether the user changed something since; what playback alone changes (position) does not count.
    private func changed(since s: LibrarySnapshot, _ h: [ListenRecord]) -> Bool {
        var a = library.store.snapshot; a.playback = s.playback
        return a != s || library.history.records.count != h.count
    }

    private func take(_ p: Prepared, history: [ListenRecord], info: ArtistProfileStore) {
        problems = p.others.problems
        guard case .merged(let state, var ledger, let documents, let report) = p.outcome else {
            if case .unexpectedDeletions(let n) = p.outcome { end(.question(n)) }
            return
        }
        applying = true
        var snap = state.snapshot
        snap.playback = library.store.snapshot.playback
        let settingsChanged = snap.settings != library.store.snapshot.settings
        if snap != library.store.snapshot {
            library.store.replaceSnapshot(snap)
            if settingsChanged { library.settings = library.store.settings; settingsArrived() }
            library.refresh(); library.scheduleSave()
        }
        if state.history != history { library.history.replaceAll(state.history); library.historyChanged() }
        if state.artistInfo != info {
            try? state.artistInfo.save(artistInfoFile)
            NotificationCenter.default.post(name: .seemlessArtistInfoChanged, object: nil)
        }
        if report.photoRemoved { ProfileStore.shared.removePhoto() }
        let fm = FileManager.default
        try? fm.createDirectory(at: library.store.artworkDirectory, withIntermediateDirectories: true)
        for (key, url) in p.fetched {
            if key == "photo" { if let d = try? Data(contentsOf: url) { ProfileStore.shared.replace(d) } }
            else if let id = UUID(uuidString: key) {
                let to = library.store.artworkURL(for: id)
                try? fm.removeItem(at: to)
                guard (try? fm.moveItem(at: url, to: to)) != nil else { continue }
                library.artworkChanged(id)
            }
            ledger.pending[key] = nil
            try? fm.removeItem(at: url)
        }
        memory.ledger = ledger; memory.pictures = p.pictures; memory.otherDevices = p.others.names
        remember()
        DispatchQueue.main.async { self.applying = false }

        status = .working("Saving to the folder…")
        let mem = memory, files = p.files, name = UIDevice.current.name
        queue.async { [weak self] in
            guard let self else { return }
            let r: Result<([String: String], String, Folder), Error> = Result {
                try self.withFolder(mem) { folder in
                    let used = SyncFolder.pictures(in: Array(documents.values))
                    let there = folder.pictureNames()
                    for (digest, url) in files where used.contains(digest) && !folder.hasPicture(digest, in: there) { if let d = try? Data(contentsOf: url), SyncFolder.pictureDigest(d) == digest { try folder.addPicture(digest, d) } }
                    let written = try folder.publish(documents, device: mem.ledger.device, written: mem.written)
                    // songs' pictures of earlier versions go, once no iPhone asks for them any more
                    if p.others.problems.isEmpty { folder.removePictures(except: used.union(p.others.pictures)) }
                    let list = try folder.writeSongList(try SyncSongList(device: name, tracks: state.snapshot.tracks).encoded(), deviceName: name, last: mem.songList)
                    return (written, list, Self.look(folder.root, device: mem.ledger.device))
                }
            }
            DispatchQueue.main.async {
                switch r {
                case .failure(let e): self.fail(e)
                case .success(let (written, list, folder)):
                    self.memory.written = written; self.memory.songList = list; self.memory.lastSuccess = Date(); self.remember()
                    self.folder = folder; self.pending = 0
                    self.end(self.isOn ? .idle : .off)
                    if self.automatic, self.findsPictures { self.artwork.lookByItself() }
                }
            }
        }
    }

    private func fail(_ e: Error) {
        Diagnostics.shared.log.record(.background, "sync failed", error: e)
        end(.failed(e.localizedDescription))
        countPending()
    }
    private func end(_ s: Status) {
        running = false; status = s
        if again, s == .idle { again = false; DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.sync() } }
        again = false
        finish()
    }
    private func finish() { let f = finished; finished = []; f.forEach { $0() } }

    // MARK: status

    /// Counts what the other iPhones cannot know yet, by a merge with nothing whose result is thrown away.
    func countPending() {
        guard isOn, !running else { return }
        let state = library.store.snapshot, history = library.history.records, info = artistInfo(), mem = memory
        let artwork = library.store.artworkDirectory, photo = ProfileStore.shared.url
        queue.async { [weak self] in
            let (digests, _, _) = Self.pictures(state, artwork: artwork, photo: photo, cache: mem.pictures)
            let s = SyncState(snapshot: state, history: history, artistInfo: info, photo: digests["photo"], pictures: Dictionary(uniqueKeysWithValues: digests.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }))
            let sent = mem.lastSuccess.map { Int64($0.timeIntervalSince1970 * 1000) } ?? .min
            var n = 0
            if case .merged(_, _, _, let r) = SyncEngine.sync(s, ledger: mem.ledger, remote: [], deviceName: "", appVersion: "", allowDeletions: true) { n = r.sent }
            n += history.filter { $0.device == nil && $0.startedAt > sent }.count
            var look: Folder?
            if let self { look = try? self.withFolder(mem) { Self.look($0.root, device: mem.ledger.device) } }
            DispatchQueue.main.async { guard let self, !self.running else { return }; self.pending = n; self.folder = look }
        }
    }

    private static func look(_ root: URL, device: String) -> Folder {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey]
        let inICloud = (try? root.resourceValues(forKeys: keys))?.isUbiquitousItem == true
        let mine = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("devices/\(device)"), includingPropertiesForKeys: Array(keys))) ?? []
        let waiting = inICloud ? mine.filter { (try? $0.resourceValues(forKeys: keys))?.ubiquitousItemIsUploaded == false }.count : 0
        return Folder(inICloud: inICloud, waitingForUpload: waiting)
    }

    // MARK: files

    private var artistInfoFile: URL { library.store.directory.appendingPathComponent("artist-info.json") }
    private func artistInfo() -> ArtistProfileStore { ArtistProfileStore.load(artistInfoFile) }
    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    struct SyncProblem: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

    private func withFolder<T>(_ m: SyncMemory, _ work: (SyncFolder) throws -> T) throws -> T {
        guard let b = m.bookmark else { throw SyncProblem("Choose the folder again.") }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: b, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            throw SyncProblem("The sync folder cannot be found. Choose it again, and check that iCloud Drive is on.")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else { throw SyncProblem("The sync folder cannot be opened. Check that iCloud Drive is on, or choose the folder again.") }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            DispatchQueue.main.async { self.memory.bookmark = fresh; self.remember() }
        }
        return try work(SyncFolder(root: SyncFolder.root(for: url), read: Self.read, write: Self.write))
    }

    /// Reading waits for iCloud to download the file, but not forever.
    private static func read(_ u: URL) throws -> Data {
        let c = NSFileCoordinator()
        var failure: NSError?
        var r: Result<Data, Error> = .failure(SyncProblem("A file from another iPhone has not been downloaded by iCloud Drive yet."))
        let stop = DispatchWorkItem { c.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: stop)
        c.coordinate(readingItemAt: u, options: [], error: &failure) { at in r = Result { try Data(contentsOf: at) } }
        stop.cancel()
        if let failure, (failure as? CocoaError)?.code != .userCancelled { throw failure }
        return try r.get()
    }
    private static func write(_ d: Data, _ u: URL) throws {
        var failure: NSError?
        var r: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: u, options: .forReplacing, error: &failure) { at in r = Result { try d.write(to: at, options: .atomic) } }
        if let failure { throw failure }
        try r.get()
    }

    /// The digests of the profile's picture and those chosen for playlists, reading only files that changed since the last time.
    private static func pictures(_ s: LibrarySnapshot, artwork: URL, photo: URL?, cache: [String: SyncMemory.Picture]) -> (digests: [String: String], cache: [String: SyncMemory.Picture], files: [String: URL]) {
        // songs' pictures stay here: the other iPhone gets them from the internet
        var list = s.playlists.compactMap(\.artworkId).map { ($0.uuidString, artwork.appendingPathComponent("\($0.uuidString).img")) }
        if let photo { list.append(("photo", photo)) }
        var digests: [String: String] = [:], known: [String: SyncMemory.Picture] = [:], files: [String: URL] = [:]
        for (key, u) in list {
            guard let a = try? FileManager.default.attributesOfItem(atPath: u.path), let size = a[.size] as? Int, let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 else { continue }
            var digest = cache[key].flatMap { $0.size == size && $0.modified == date ? $0.digest : nil }
            if digest == nil { digest = (try? Data(contentsOf: u)).map(SyncFolder.pictureDigest) }
            guard let digest else { continue }
            digests[key] = digest; files[digest] = u
            known[key] = .init(size: size, modified: date, digest: digest)
        }
        return (digests, known, files)
    }

    /// Copies pictures that arrived in the folder to temporary files; those still on their way are taken next time.
    private static func fetch(_ wanted: [String: String], from folder: SyncFolder) -> [String: URL] {
        guard !wanted.isEmpty else { return [:] }
        let there = folder.pictureNames(), tmp = FileManager.default.temporaryDirectory
        var out: [String: URL] = [:]
        for (key, digest) in wanted where folder.hasPicture(digest, in: there) {
            guard let d = try? folder.picture(digest), SyncFolder.pictureDigest(d) == digest else { continue }
            let u = tmp.appendingPathComponent("sync-\(UUID().uuidString)")
            if (try? d.write(to: u)) != nil { out[key] = u }
        }
        return out
    }
}
