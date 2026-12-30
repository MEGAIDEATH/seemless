import Foundation
import Combine
import SeemlessCore

/// Auto Fix Tags: looks every song up in Apple's catalogue once, corrects and completes its tags (in the file too, where
/// Seemless can write it) and marks it as fixed. Whole albums are asked for together. It can be stopped at any time and
/// goes on where it was. What counts as the same song and what may be changed is decided by `TagRepair` in the core.
final class TagFixService: ObservableObject {
    struct Progress: Equatable { var done = 0; var total: Int; var fixed = 0; var unknown = 0 }
    @Published private(set) var progress: Progress?
    /// What the last run brought, in words.
    @Published private(set) var result: String?
    /// New songs are fixed as well once the user has started a run.
    @Published var byItself: Bool { didSet { UserDefaults.standard.set(byItself, forKey: Self.key); if byItself { lookByItself() } } }

    private static let key = "tagFix.byItself"
    private unowned let library: LibraryModel
    private let catalogue: AppleMusicCatalogService
    /// Not with a catalogue of a test's own.
    private let pictures: ArtworkFinder?
    /// While this says yes, changes wait: a sync must not see the library change under it.
    var isBusy: () -> Bool = { false }
    private var work: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []
    /// The last automatic run could not reach the catalogue: not before.
    private var notBefore = Date.distantPast

    init(library: LibraryModel, catalogue: AppleMusicCatalogService? = nil) {
        self.library = library; self.catalogue = catalogue ?? Catalogue.shared
        pictures = catalogue == nil ? ArtworkFinder(library: library) : nil
        byItself = UserDefaults.standard.bool(forKey: Self.key)
        library.contentChanged.debounce(for: .seconds(20), scheduler: DispatchQueue.main).sink { [weak self] in self?.lookByItself() }.store(in: &bag)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in self?.lookByItself() }
    }

    private func lookByItself() {
        guard byItself, work == nil, Date() >= notBefore, library.settings.onlineDiscovery, ResourceGovernor.shared.policy.allowsDeferrable, !TagRepair.open(library.tracks).isEmpty else { return }
        run(library.tracks, again: false, quiet: true)
    }

    /// The user started it: from then on new songs are fixed too.
    func fixAll(again: Bool = false) {
        guard work == nil else { return }
        run(library.tracks, again: again, quiet: false)
        if UserDefaults.standard.object(forKey: Self.key) == nil { byItself = true }
    }
    func fix(_ id: UUID) { if work == nil, let t = library.track(id) { library.updateAll { $0.update(id) { $0.tagsFixedAt = nil; $0.tagsUnknownAt = nil } }; run([library.track(id) ?? t], again: true, quiet: false) } }
    func stop() { work?.cancel(); work = nil; progress = nil; pictures?.stop() }

    /// The song keeps its old tags from now on.
    func putBack(_ id: UUID) {
        do { _ = try library.revertTags(id) } catch { library.notice = "The old tags could not be put back. \(error.localizedDescription)"; return }
        library.update(id) { $0.tagsFixedAt = nil; $0.tagsUnknownAt = Date() }
    }

    private func run(_ songs: [Track], again: Bool, quiet: Bool) {
        let open = TagRepair.open(songs.filter { !$0.isPlaceholder }, again: again)
        guard !open.isEmpty else { if !quiet { result = "Every song has been looked at already." }; return }
        guard !BatterySaver.isOn else { if !quiet { result = "Battery Saver is on, so nothing is looked up." }; return }
        result = nil; progress = Progress(total: open.count)
        work = Task { @MainActor [weak self] in
            await self?.go(open, quiet: quiet)
            if !Task.isCancelled { self?.work = nil; self?.progress = nil }
        }
    }

    @MainActor private func go(_ open: [Track], quiet: Bool) async {
        let plan = await Task.detached(priority: .utility) { TagRepair.plan(open) }.value
        let by = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var single = plan.single, failures = 0, problem = ""
        /// Asks once more after a pause: the catalogue wants one now and then.
        func ask(_ what: () async throws -> [CatalogueItem]) async -> [CatalogueItem]? {
            for wait in [0, 20] where !Task.isCancelled && failures < 3 {
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000) }
                do { let l = try await what(); failures = 0; return l } catch { problem = error.localizedDescription }
            }
            failures += 1
            return nil
        }
        for n in stride(from: 0, to: plan.known.count, by: 100) {
            let part = plan.known[n..<min(n + 100, plan.known.count)]
            guard let l = await ask({ try await catalogue.tracks.tracks(ids: part.map(\.catalogue)) }) else { break }
            let found = Dictionary(l.compactMap { i in i.trackId.map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
            var ready: [(UUID, CatalogueItem)] = []
            for (id, number) in part {
                // the number was chosen by the user or by an earlier exact match
                if let i = found[number] { ready.append((id, i)) } else { single.append(id) }
            }
            await keep(ready, unknown: [])
            if Task.isCancelled { return }
        }
        for a in plan.albums where failures < 3 {
            if Task.isCancelled { return }
            var songs: [CatalogueItem] = []
            guard let l = await ask({
                guard let album = try await catalogue.albums.find(title: a.title, artist: a.artist), let id = album.albumId else { return [] }
                return try await catalogue.albums.songs(id)
            }) else { continue }
            songs = l
            var ready: [(UUID, CatalogueItem)] = []
            for id in a.trackIds { if let t = by[id], let i = TagRepair.match(t, among: songs) { ready.append((id, i)) } else { single.append(id) } }
            await keep(ready, unknown: [])
        }
        for id in single where failures < 3 {
            if Task.isCancelled { return }
            guard let t = by[id] else { continue }
            let q = TagRepair.question(t)
            guard let artist = q.artist else { await keep([], unknown: [id]); continue }
            guard let l = await ask({ try await catalogue.tracks.search(title: q.title, artist: artist) }) else { continue }
            if let i = TagRepair.match(t, among: l) { await keep([(id, i)], unknown: []) } else { await keep([], unknown: [id]) }
        }
        if Task.isCancelled { return }
        let p = progress ?? Progress(total: 0)
        let done = "\(p.fixed) song\(p.fixed == 1 ? "" : "s") fixed" + (p.unknown > 0 ? ", \(p.unknown) not found for certain and left as \(p.unknown == 1 ? "it is" : "they are")." : ".")
        if failures >= 3 { notBefore = Date().addingTimeInterval(1_800) }
        result = failures >= 3 ? done + " Then the catalogue could not be reached: \(problem) The rest follows next time." : done
        // covers that are missing come from the same catalogue
        if p.fixed > 0, !quiet, let pictures { pictures.isBusy = isBusy; pictures.look(again: false) }
    }

    /// Writes the new tags into the files off the main thread, then changes the library once for all of them.
    @MainActor private func keep(_ ready: [(UUID, CatalogueItem)], unknown: [UUID]) async {
        await ResourceGovernor.shared.untilCool()
        while isBusy(), !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
        for n in stride(from: 0, to: max(ready.count, 1), by: 10) {
            let jobs = ready.dropFirst(n).prefix(10).compactMap { id, i -> (Track, Track, URL, Bool)? in
                guard let t = library.track(id) else { return nil }
                return (t, TagRepair.fixed(t, with: i), library.fileURL(t), library.fileWriteBlocker(t) == nil)
            }
            if Task.isCancelled { return }
            let written = await Task.detached(priority: .utility) { jobs.map { old, new, url, may -> (hash: String?, size: Int64?) in
                // the song stays the same one for Sync and saved loops: its mark is taken before the file changes
                let hash = old.contentHash ?? (try? FileIdentity.quickHash(url))
                let edits = new.tagSnapshot.edits(from: old.tagSnapshot)
                guard may, !edits.isEmpty, (try? LibraryModel.rewrite(url, edits: edits, artwork: nil)) != nil else { return (hash, nil) }
                return (hash, (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value)
            } }.value
            let now = Date()
            library.updateAll { store in
                for ((old, new, _, _), w) in zip(jobs, written) {
                    let edits = new.tagSnapshot.edits(from: old.tagSnapshot)
                    store.update(old.id) { t in
                        // changed by hand while the file was written: the hand wins, the file is told next time it is edited
                        guard t.tagSnapshot == old.tagSnapshot else { return }
                        if !edits.isEmpty, t.originalTags == nil { t.originalTags = old.tagSnapshot }
                        t.apply(new.tagSnapshot)
                        t.provenance = new.provenance; t.catalogue = new.catalogue; t.dates = new.dates; t.trackTotal = new.trackTotal; t.discTotal = new.discTotal
                        t.contentHash = t.contentHash ?? w.hash
                        let fields = Set(edits.keys.map(\.rawValue))
                        if let size = w.size { t.fileSize = size; t.tagsWrittenToFile = true; t.libraryOnlyFields.removeAll { fields.contains($0) } }
                        else if !edits.isEmpty { t.libraryOnlyFields = Array(Set(t.libraryOnlyFields).union(fields)).sorted() }
                        t.tagsFixedAt = now; t.tagsUnknownAt = nil
                    }
                }
                if n == 0 { for id in unknown { store.update(id) { $0.tagsUnknownAt = now } } }
            }
            for ((old, _, _, _), w) in zip(jobs, written) { if let size = w.size, var a = library.analysis(for: old.id) { a.fileSize = size; library.setAnalysis(a) } }
            progress?.fixed += jobs.count; progress?.done += jobs.count + (n == 0 ? unknown.count : 0)
            if n == 0 { progress?.unknown += unknown.count }
        }
    }
}
