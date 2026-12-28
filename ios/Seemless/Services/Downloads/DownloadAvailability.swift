import Foundation
import SeemlessCore

/// Finds out, before anybody taps, whether a song of the catalogue is offered as a download. Songs that are on
/// the screen are looked up quietly, one artist after the other; the sources' answers are cached.
@MainActor final class DownloadAvailability: ObservableObject {
    static let shared = DownloadAvailability()
    enum State: Equatable { case available, unavailable }
    /// By catalogue entry; nothing is said about a song until every source has answered.
    @Published private(set) var states: [String: State] = [:]
    private let resolver: () -> AudioSourceResolver
    private var waiting: [CatalogueItem] = []
    private var asked = Set<String>()
    private var task: Task<Void, Never>?

    init(resolver: @escaping () -> AudioSourceResolver = { DownloadServices.shared.resolver }) { self.resolver = resolver }

    subscript(_ i: CatalogueItem) -> State? { states[i.id] }

    func check(_ items: [CatalogueItem]) {
        for i in items where i.kind == .track && i.artist != nil && asked.insert(i.id).inserted { waiting.append(i) }
        guard task == nil, !waiting.isEmpty else { return }
        task = Task { [weak self] in await self?.run() }
    }

    func run() async {
        // rows that appear together are asked about together
        try? await Task.sleep(nanoseconds: 300_000_000)
        while let first = waiting.first {
            let key = PrimaryArtist.key(PrimaryArtist.withoutFeaturing(first.artist ?? ""))
            let batch = waiting.filter { PrimaryArtist.key(PrimaryArtist.withoutFeaturing($0.artist ?? "")) == key }
            waiting.removeAll { i in batch.contains { $0.id == i.id } }
            guard let a = try? await resolver().candidates(for: batch) else { batch.forEach { asked.remove($0.id) }; continue }
            var new = states
            for i in batch {
                let entry = DownloadPlan.make(scope: .song, title: i.name, songs: [i], candidates: a.candidates, unreachable: a.unreachable, owned: OwnedSongs(), queue: DownloadQueue()).entries.first
                if entry?.candidate != nil { new[i.id] = .available }
                else if a.unreachable.isEmpty { new[i.id] = .unavailable }
                else { asked.remove(i.id) }   // a source did not answer: say nothing, ask again another time
            }
            if new != states { states = new }
        }
        task = nil
    }
}
