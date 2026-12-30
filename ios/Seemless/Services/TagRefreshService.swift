import Foundation
import Combine
import SeemlessCore

/// Reads the files of songs that an older version imported once more, for the information it did not read
/// (track and disc number of MP3 and M4A files, album artist, every genre, the original date). Runs in the
/// background, a few songs at a time, only fills what is missing, and never writes to a file.
final class TagRefreshService {
    private unowned let library: LibraryModel
    private var bag: Set<AnyCancellable> = []
    private var running = false
    /// Songs whose file could not be reached now (a music folder that is not available); asked again after the next start.
    private var skipped: Set<UUID> = []

    init(library: LibraryModel) {
        self.library = library
        library.contentChanged.debounce(for: .seconds(4), scheduler: DispatchQueue.main).sink { [weak self] in self?.run() }.store(in: &bag)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.run() }
    }

    private func run() {
        guard !running, ResourceGovernor.shared.allowsUnseenWork else { return }
        let jobs = TagRefresh.pending(library.tracks).filter { !skipped.contains($0) }.prefix(library.tracks.count < 1500 ? 40 : 400).compactMap { id in library.track(id).map { (id, library.fileURL($0)) } }
        guard !jobs.isEmpty else { return }
        running = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var read: [(UUID, TrackTags)] = [], missing: [UUID] = []
            for (id, url) in jobs {
                if FileManager.default.isReadableFile(atPath: url.path) { read.append((id, LibraryImporter.tags(of: url) ?? TrackTags())) } else { missing.append(id) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.skipped.formUnion(missing)
                self.library.updateAll { store in for (id, tags) in read { store.update(id) { $0.fill(from: tags) } } }
                self.running = false
                // every change of the library is sorted and shown again: a large one gets time in between
                if self.library.tracks.count < 1500 { self.run() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.run() } }
            }
        }
    }
}

extension LibraryModel {
    /// Several changes, shown and saved once.
    func updateAll(_ change: (LibraryStore) -> Void) { change(store); refresh(); scheduleSave() }

    /// The catalogue's entries of songs that are in the library fill in a missing genre, number or release date.
    func fillFromCatalogue(_ items: [CatalogueItem]) {
        guard !items.isEmpty else { return }
        let owned = OwnedSongs(tracks)
        let found = items.compactMap { i -> (UUID, CatalogueItem)? in
            guard let id = owned.find(i), var t = track(id), t.fill(from: i) else { return nil }
            return (id, i)
        }
        if !found.isEmpty { updateAll { store in for (id, i) in found { store.update(id) { $0.fill(from: i) } } } }
    }
}
