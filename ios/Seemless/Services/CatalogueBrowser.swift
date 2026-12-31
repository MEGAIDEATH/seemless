import Foundation
import SeemlessCore

/// Apple Music's charts for New. Asked only with Online Discovery on, at most every few hours.
@MainActor final class CatalogueCharts: ObservableObject {
    @Published private(set) var songs: [CatalogueItem] = []
    @Published private(set) var albums: [CatalogueItem] = []
    /// Playlists of Apple's editors, the same for everybody.
    @Published private(set) var playlists: [EditorialPlaylist] = []
    /// The charts by genre, for the tiles of Search.
    @Published private(set) var genres: [CatalogueGenreTiles.Tile] = []
    @Published private(set) var problem: String?
    @Published private(set) var loading = false
    private var loadedAt: Date?
    private let service = Catalogue.shared.charts

    func load(force: Bool = false) async {
        if loading || (!force && loadedAt.map { Date().timeIntervalSince($0) < 6 * 3_600 } == true) { return }
        loading = true; problem = nil
        defer { loading = false }
        do {
            // New does without them when Apple has none for this country
            if let l = try? await EditorialPlaylists.service.popular() { playlists = l }
            songs = try await service.mostPlayed(.track)
            albums = try await service.mostPlayed(.album)
            genres = CatalogueGenreTiles.tiles(songs: songs, albums: albums)
            loadedAt = Date()
        } catch { if !Task.isCancelled { problem = "The Apple Music charts could not be loaded. " + error.localizedDescription } }
    }
}

/// One search in the catalogue, for one kind of result at a time.
@MainActor final class CatalogueSearch: ObservableObject {
    @Published private(set) var items: [CatalogueItem] = []
    @Published private(set) var mayHaveMore = false
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    /// The question the results answer.
    @Published private(set) var answered = ""
    private var task: Task<Void, Never>?
    private let service = Catalogue.shared.search

    /// `pause`: while the user types, so that not every letter becomes a question.
    func run(_ term: String, _ kind: CatalogueItem.Kind, full: Bool = false, pause: Bool = false) {
        task?.cancel()
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > 1 else { items = []; mayHaveMore = false; problem = nil; answered = ""; loading = false; return }
        loading = true
        task = Task {
            if pause { try? await Task.sleep(nanoseconds: 700_000_000) }
            if Task.isCancelled { return }
            do {
                let p = try await service.search(t, kind: kind, full: full)
                if Task.isCancelled { return }
                items = p.items; mayHaveMore = p.mayHaveMore; problem = nil
            } catch {
                if Task.isCancelled { return }
                items = []; mayHaveMore = false; problem = error.localizedDescription
            }
            answered = t; loading = false
        }
    }
    func cancel() { task?.cancel(); loading = false }
}
