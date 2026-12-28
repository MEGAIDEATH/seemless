import Foundation
import SeemlessCore

/// "You Might Also Like" while adding to a playlist. The user's own songs come first and are worked out on this
/// iPhone. Songs of the catalogue are looked up only with Online Discovery on, for a few artists of the playlist,
/// and stay marked as not in the library. What the user takes and ignores is remembered here and sent nowhere.
final class PlaylistSuggestionService: ObservableObject {
    struct Result: Equatable {
        var local: [PlaylistSuggestions.Local] = []
        var catalogue: [PlaylistSuggestions.Catalogue] = []
    }
    @Published private(set) var results: [UUID: Result] = [:]
    @Published private(set) var feedback: SuggestionFeedback
    private let library: LibraryModel
    private weak var pages: ArtistPageService?
    private weak var info: ArtistInfoService?
    private let file: URL
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(library: LibraryModel, pages: ArtistPageService?, info: ArtistInfoService?) {
        self.library = library; self.pages = pages; self.info = info
        file = library.store.directory.appendingPathComponent("playlist-suggestions.json")
        feedback = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.seemless.decode(SuggestionFeedback.self, from: $0) } ?? SuggestionFeedback()
    }

    /// Works out the suggestions for a playlist, again after each change of it.
    @MainActor func update(_ playlistId: UUID) {
        tasks[playlistId]?.cancel()
        guard let p = library.playlists.first(where: { $0.id == playlistId }) else { return }
        let input = input(for: p)
        tasks[playlistId] = Task { @MainActor [weak self] in
            // several songs added one after the other are one change
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let local = await Task.detached(priority: .userInitiated) { PlaylistSuggestions.local(input, limit: 8) }.value
            guard let self, !Task.isCancelled else { return }
            self.results[playlistId, default: Result()].local = local
            await self.catalogue(playlistId, input)
        }
    }

    @MainActor private func input(for p: Playlist) -> PlaylistSuggestions.Input {
        let seeds = library.tracks(of: p)
        var similar: [String: Set<String>] = [:]
        for (k, page) in pages?.pages ?? [:] where !page.similar.isEmpty { similar[k] = Set(page.similar.filter { $0.basis != .genre }.map(\.id)) }
        for (k, i) in info?.store.profiles ?? [:] where !i.similar.isEmpty { similar[k, default: []].formUnion(i.similar.map { PrimaryArtist.key($0) }) }
        return .init(seeds: seeds, taken: Set(p.trackIds), library: library.tracks, available: Set(library.tracks.filter { library.isAvailable($0) }.map(\.id)),
                     history: library.history.records, similar: similar, artistGenres: info?.artistGenres ?? [:], feedback: feedback, preferences: library.store.mixPreferences)
    }

    /// Popular songs of the playlist's three main artists.
    @MainActor private func catalogue(_ id: UUID, _ input: PlaylistSuggestions.Input) async {
        guard library.settings.onlineDiscovery, let pages else { results[id]?.catalogue = []; return }
        var count: [String: (name: String, n: Int, id: Int?)] = [:]
        for t in input.seeds {
            let n = PrimaryArtist.withoutFeaturing(t.albumArtist ?? t.artist ?? ""), k = PrimaryArtist.key(n)
            guard !k.isEmpty, !PrimaryArtist.isCompilation(n) else { continue }
            count[k] = (n, (count[k]?.n ?? 0) + 1, count[k]?.id ?? t.catalogue?.artistId)
        }
        let main = count.sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.key < $1.key }.prefix(3)
        var lists: [[CatalogueItem]] = []
        for (k, a) in main {
            lists.append(await pages.popularSongs(name: a.name, key: k, catalogueId: a.id))
            if Task.isCancelled { return }
        }
        // in turn, so that no artist comes before all others
        var items: [CatalogueItem] = []
        for i in 0..<(lists.map(\.count).max() ?? 0) { for l in lists where i < l.count { items.append(l[i]) } }
        let list = items
        let found = await Task.detached(priority: .utility) { PlaylistSuggestions.catalogue(list, input, limit: 4) }.value
        if !Task.isCancelled { results[id, default: Result()].catalogue = found }
    }

    // MARK: learning

    @MainActor func added(_ tracks: [Track]) { for t in tracks { feedback.added(artist: t.albumArtist ?? t.artist, title: t.title, genre: t.genre) }; save() }
    @MainActor func ignore(_ t: Track, for playlist: UUID) {
        feedback.ignore(artist: t.artist, title: t.title, genre: t.genre); save()
        results[playlist]?.local.removeAll { $0.trackId == t.id }
        update(playlist)
    }
    @MainActor func ignore(_ i: CatalogueItem, for playlist: UUID) {
        feedback.ignore(artist: i.artist, title: i.name, genre: i.genre); save()
        results[playlist]?.catalogue.removeAll { $0.id == i.id }
        update(playlist)
    }
    private func save() { if let d = try? JSONEncoder.seemless.encode(feedback) { try? d.write(to: file, options: .atomic) } }
}
