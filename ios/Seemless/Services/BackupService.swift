import Foundation
import SeemlessCore

/// Seemless's folder in the Files app ("On My iPhone › Seemless"), and full backups/restores.
enum FilesLocations {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static let folderNames = ["Backups", "Exports", "Playlists", "SavedLoops", "Artwork", "Lyrics", "Metadata"]
    static func folder(_ name: String) -> URL { documents.appendingPathComponent(name, isDirectory: true) }

    static func ensureFolders() {
        for n in folderNames { try? FileManager.default.createDirectory(at: folder(n), withIntermediateDirectories: true) }
    }

    static func stamp(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: d)
    }
}

final class BackupService: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working(String, Double?)
        case done(String)
        case failed(String)
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastBackup: URL?
    /// A backup opened from outside the app, checked and waiting for the user's choice.
    @Published var pendingInspection: Inspection?
    /// A protected profile was opened and waits for its password (Seemless's own copy of it).
    @Published var lockedFile: URL?
    @Published private(set) var wrongPassword = false
    private unowned let library: LibraryModel
    private var cancelFlag = false
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "Seemless backup", qos: .userInitiated)

    init(library: LibraryModel) { self.library = library }

    var isWorking: Bool { if case .working = phase { return true }; return false }
    func cancel() { lock.lock(); cancelFlag = true; lock.unlock() }
    private var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelFlag }
    func reset() { if !isWorking { phase = .idle } }

    func estimate() -> LibraryBackup.Estimate {
        let historyBytes = UInt64((try? FileManager.default.attributesOfItem(atPath: library.store.directory.appendingPathComponent("history.json").path)[.size] as? NSNumber)?.int64Value ?? 0)
        return LibraryBackup.estimate(library.store.snapshot, musicDirectory: library.store.musicDirectory, artworkDirectory: library.store.artworkDirectory, historyBytes: historyBytes)
    }

    // MARK: backup

    /// Everything Seemless knows, as one file. `profile` only changes its name (Account › Export My Seemless
    /// Profile); a password turns it into an encrypted file.
    func backUp(includeAudio: Bool, profile: Bool = false, password: String? = nil, done: @escaping (URL?) -> Void = { _ in }) {
        guard !isWorking else { return }
        library.saveNow()
        FilesLocations.ensureFolders()
        let snap = library.store.snapshot, records = library.history.records
        let music = library.store.musicDirectory, art = library.store.artworkDirectory
        let info = ArtistProfileStore.load(library.store.directory.appendingPathComponent("artist-info.json"))
        let photo = ProfileStore.shared.image == nil ? nil : ProfileStore.shared.url
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let url = FilesLocations.folder("Backups").appendingPathComponent("Seemless \(profile ? "Profile" : "Backup") \(FilesLocations.stamp())\(includeAudio ? " with audio" : "").\(password == nil ? "zip" : ProtectedFile.fileExtension)")
        let plain = password == nil ? url : library.store.directory.appendingPathComponent(".profile-export.zip")
        lock.lock(); cancelFlag = false; lock.unlock()
        phase = .working("Backing up…", 0)
        queue.async { [weak self] in
            guard let self else { return }
            var lastReport = Date.distantPast
            do {
                let m = try LibraryBackup.export(snapshot: snap, history: records, musicDirectory: music, artworkDirectory: art, includeAudio: includeAudio,
                                                 appVersion: version, to: plain, artistInfo: info, profilePhoto: photo,
                                                 summary: ProfileSummary(history: records, milestones: Milestones.evaluate(PersonalCollections.inputs(snap.tracks, records, snap.loops), stored: snap.milestones), today: LocalDate.today()), isCancelled: { self.cancelled }) { p in
                    let now = Date()
                    guard now.timeIntervalSince(lastReport) > 0.15 else { return }
                    lastReport = now
                    let f = p.total > 0 ? Double(p.done) / Double(p.total) : nil
                    DispatchQueue.main.async { self.phase = .working("Backing up \(p.step)…", f) }
                }
                if let password {
                    DispatchQueue.main.async { self.phase = .working("Protecting with your password…", nil) }
                    defer { try? FileManager.default.removeItem(at: plain) }
                    try ProtectedFile.protect(plain, to: url, password: password, isCancelled: { self.cancelled })
                }
                DispatchQueue.main.async {
                    self.lastBackup = url
                    let size = ByteCountFormatter.string(fromByteCount: Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0), countStyle: .file)
                    self.phase = .done("\(profile ? "Exported" : "Backed up") \(m.media.tracks) songs, \(m.media.loops) loops, \(m.media.playlists) playlists and \(m.media.historyRecords) listens\(m.media.audioIncluded ? " with \(m.media.audioFiles) audio files" : "") (\(size)). Saved in Files › Seemless › Backups.")
                    done(url)
                }
            } catch {
                DispatchQueue.main.async {
                    self.phase = (error as? CocoaError)?.code == .userCancelled ? .done("Backup stopped. Nothing was saved.") : .failed("The backup failed: \(error.localizedDescription)")
                    done(nil)
                }
            }
        }
    }

    // MARK: restore

    struct Inspection: Identifiable {
        let id = UUID()
        let url: URL
        let summary: LibraryBackup.Summary
    }

    /// Validates a backup (format, version, every checksum) off the main thread.
    func inspect(_ picked: URL, password: String? = nil, done: @escaping (Result<Inspection, Error>) -> Void) {
        guard !isWorking else { return }
        phase = .working("Checking the backup…", nil)
        lock.lock(); cancelFlag = false; lock.unlock()
        let local = library.store.directory.appendingPathComponent(".restore-source.zip"), locked = library.store.directory.appendingPathComponent(".restore-source.\(ProtectedFile.fileExtension)")
        queue.async { [weak self] in
            guard let self else { return }
            let r: Result<Inspection, Error> = Result {
                if picked == locked, let password {
                    try ProtectedFile.open(locked, to: local, password: password, isCancelled: { self.cancelled })
                    try? FileManager.default.removeItem(at: locked)
                    return Inspection(url: local, summary: try LibraryBackup.inspect(local, isCancelled: { self.cancelled }))
                }
                // work on a local copy: the picked file may be in iCloud or another provider
                let scoped = picked.startAccessingSecurityScopedResource()
                defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
                try? FileManager.default.removeItem(at: local)
                var coordError: NSError?, copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: picked, options: .withoutChanges, error: &coordError) { u in
                    do { try FileManager.default.copyItem(at: u, to: local) } catch { copyError = error }
                }
                if let e = coordError ?? copyError { throw e }
                if ProtectedFile.isProtected(local) {
                    try? FileManager.default.removeItem(at: locked)
                    try FileManager.default.moveItem(at: local, to: locked)
                    throw ProtectedFile.PasswordNeeded()
                }
                return Inspection(url: local, summary: try LibraryBackup.inspect(local, isCancelled: { self.cancelled }))
            }
            DispatchQueue.main.async {
                if case .failure(let e) = r, e is ProtectedFile.PasswordNeeded { self.phase = .idle; self.wrongPassword = false; self.lockedFile = locked; return }
                if case .failure(let e) = r { self.phase = .failed(e.localizedDescription); try? FileManager.default.removeItem(at: local) } else { self.phase = .idle }
                done(r)
            }
        }
    }

    /// Opens the waiting protected file. A wrong password asks again.
    func unlock(_ password: String) {
        guard let u = lockedFile else { return }
        lockedFile = nil
        inspect(u, password: password) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let i): self.pendingInspection = i
            case .failure(let e):
                guard FileManager.default.fileExists(atPath: u.path), (e as? CocoaError)?.code != .userCancelled else { return }
                self.phase = .idle; self.wrongPassword = true; self.lockedFile = u
            }
        }
    }
    func cancelUnlock() { if let u = lockedFile { try? FileManager.default.removeItem(at: u) }; lockedFile = nil }

    func plan(_ i: Inspection, mode: LibraryBackup.Mode, restoreSettings: Bool) -> LibraryBackup.Plan {
        let music = library.store.musicDirectory
        return LibraryBackup.plan(current: library.store.snapshot, currentHistory: library.history.records, backup: i.summary, mode: mode,
                                  restoreSettings: restoreSettings, hasPhoto: ProfileStore.shared.image != nil, musicFileExists: { FileManager.default.fileExists(atPath: music.appendingPathComponent($0).path) })
    }

    /// Restores: files are extracted and checked into a staging folder first; then the library is
    /// switched over in one step. The previous library document stays on disk until the new one has
    /// been written and read back; if anything fails, the previous library is put back.
    func restore(_ i: Inspection, plan: LibraryBackup.Plan, done: @escaping (Bool) -> Void) {
        guard !isWorking else { return }
        let staging = library.store.directory.appendingPathComponent(".restore-staging", isDirectory: true)
        lock.lock(); cancelFlag = false; lock.unlock()
        phase = .working("Restoring…", 0)
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try LibraryBackup.stage(i.url, plan: plan, manifest: i.summary.manifest, staging: staging, isCancelled: { self.cancelled }) { p in
                    let f = p.total > 0 ? Double(p.done) / Double(p.total) : nil
                    DispatchQueue.main.async { self.phase = .working("Restoring \(p.step)…", f) }
                }
                DispatchQueue.main.async {
                    let ok = self.commit(plan, staging: staging)
                    if ok, let info = i.summary.artistInfo {
                        // cached artist information from the backup, where none is cached here
                        let file = self.library.store.directory.appendingPathComponent("artist-info.json")
                        var here = ArtistProfileStore.load(file)
                        for (k, v) in info.profiles where here.profiles[k] == nil { here.profiles[k] = v }
                        try? here.save(file)
                        NotificationCenter.default.post(name: .seemlessArtistInfoChanged, object: nil)
                    }
                    try? FileManager.default.removeItem(at: staging)
                    try? FileManager.default.removeItem(at: i.url)
                    done(ok)
                }
            } catch {
                DispatchQueue.main.async {
                    try? FileManager.default.removeItem(at: staging)
                    self.phase = (error as? CocoaError)?.code == .userCancelled ? .done("Restore stopped. Your library was not changed.")
                                                                               : .failed("Nothing was restored: \(error.localizedDescription)")
                    done(false)
                }
            }
        }
    }

    private func commit(_ plan: LibraryBackup.Plan, staging: URL) -> Bool {
        let fm = FileManager.default, dir = library.store.directory
        let lib = dir.appendingPathComponent("library.json"), hist = dir.appendingPathComponent("history.json")
        let libBefore = dir.appendingPathComponent("library-before-restore.json"), histBefore = dir.appendingPathComponent("history-before-restore.json")
        library.saveNow()
        try? fm.removeItem(at: libBefore); try? fm.removeItem(at: histBefore)
        try? fm.copyItem(at: lib, to: libBefore); try? fm.copyItem(at: hist, to: histBefore)
        let previous = library.store.snapshot, previousHistory = library.history.records
        var movedIn: [URL] = []
        do {
            for sub in ["Music", "Artwork"] {
                let from = staging.appendingPathComponent(sub), to = dir.appendingPathComponent(sub)
                for name in (try? fm.contentsOfDirectory(atPath: from.path)) ?? [] {
                    let dest = to.appendingPathComponent(name)
                    if sub == "Music", fm.fileExists(atPath: dest.path) { continue }
                    try? fm.removeItem(at: dest)
                    try fm.moveItem(at: from.appendingPathComponent(name), to: dest)
                    if sub == "Music" { movedIn.append(dest) }
                }
            }
            library.store.replaceSnapshot(plan.snapshot)
            library.history.replaceAll(plan.history)
            try library.store.save(); try library.history.save()
            // read back what was written before letting go of the previous library
            let check = try LibraryStore(directory: dir)
            guard check.snapshot.tracks.count == plan.snapshot.tracks.count else { throw LibraryBackup.BackupError("the restored library did not read back correctly") }
        } catch {
            library.store.replaceSnapshot(previous)
            library.history.replaceAll(previousHistory)
            try? fm.removeItem(at: lib); try? fm.copyItem(at: libBefore, to: lib)
            try? fm.removeItem(at: hist); try? fm.copyItem(at: histBefore, to: hist)
            for u in movedIn { try? fm.removeItem(at: u) }
            library.reloadAfterRestore()
            phase = .failed("The restore could not be completed (\(error.localizedDescription)). Your previous library was put back.")
            return false
        }
        if plan.photo, let d = try? Data(contentsOf: staging.appendingPathComponent("photo.jpg")) { ProfileStore.shared.replace(d) }
        // replace: Seemless's own copies of songs that are not in the backup (the user confirmed this)
        let removedFiles = previous.tracks.filter { plan.removedTrackIds.contains($0.id) && !$0.isFromFolder }
        for t in removedFiles where !plan.snapshot.tracks.contains(where: { $0.fileName == t.fileName }) {
            try? fm.removeItem(at: library.store.musicDirectory.appendingPathComponent(t.fileName))
            try? fm.removeItem(at: library.store.artworkURL(for: t.id))
        }
        try? fm.removeItem(at: libBefore); try? fm.removeItem(at: histBefore)
        library.reloadAfterRestore()
        var parts = ["Restored \(plan.snapshot.tracks.count) songs (\(plan.added) added, \(plan.updated) updated)"]
        if plan.duplicatesSkipped > 0 { parts.append("\(plan.duplicatesSkipped) duplicates merged") }
        if plan.withoutAudio > 0 { parts.append("\(plan.withoutAudio) without audio in the backup (shown as missing until you import them)") }
        phase = .done(parts.joined(separator: "; ") + ". Sign in to Last.fm or ListenBrainz again if you used them, and choose your music folders again.")
        return true
    }
}

