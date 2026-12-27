import SwiftUI
import SeemlessCore

/// The genre tiles' picture seed: new each time the app starts, fixed while it runs.
enum GenreSession { static let seed = UInt64.random(in: 1...UInt64.max / 2) }

/// Works out the tiles off the main thread, again only when the library changes.
final class GenreTilesModel: ObservableObject {
    static let shared = GenreTilesModel()
    @Published private(set) var tiles: [GenreTiles.Tile] = []
    private var generation = -1
    private var task: Task<Void, Never>?

    @MainActor func update(_ library: LibraryModel) {
        guard library.index.generation != generation else { return }
        generation = library.index.generation
        let tracks = library.tracks
        task?.cancel()
        task = Task { [weak self] in
            let t = await Task.detached(priority: .userInitiated) { GenreTiles.tiles(tracks, seed: GenreSession.seed) }.value
            if !Task.isCancelled { self?.tiles = t }
        }
    }
}

/// A two-column grid of genre tiles; each opens the genre's songs.
struct GenreTileGrid: View {
    @EnvironmentObject var library: LibraryModel
    @ObservedObject private var model = GenreTilesModel.shared
    var limit: Int? = nil

    var body: some View {
        let shown = limit.map { Array(model.tiles.prefix($0)) } ?? model.tiles
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(shown) { tile in
                NavigationLink { TrackListView(title: tile.name, tracks: library.index.tracks(tile.trackIds)) } label: { GenreTileCell(tile: tile) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("genre.\(tile.key)")
            }
        }
        .onAppear { model.update(library) }
        .onChange(of: library.index.generation) { _ in model.update(library) }
    }
}

struct GenreTileCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let tile: GenreTiles.Tile
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if tile.artworkTrackId != nil {
                ArtworkBackdrop(trackId: tile.artworkTrackId)
            } else {
                LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.accent.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 1) {
                Text(tile.name).font(.headline).foregroundStyle(.white).lineLimit(2)
                Text("\(tile.trackIds.count) song\(tile.trackIds.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.white.opacity(0.8))
            }
            .padding(10)
        }
        .aspectRatio(1.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(tile.name), \(tile.trackIds.count) songs")
    }
}
