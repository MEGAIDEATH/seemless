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
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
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
    let tile: GenreTiles.Tile
    var body: some View {
        PictureTile(title: tile.name, look: tile.key, hasPicture: tile.artworkTrackId != nil) { ArtworkBackdrop(trackId: tile.artworkTrackId) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(tile.name), \(tile.trackIds.count) song\(tile.trackIds.count == 1 ? "" : "s")")
            .accessibilityAddTraits(.isButton)
    }
}

/// A tile of the Search page: a real cover across a wide rounded card, the name at the bottom left. Many covers
/// side by side are restless, so most are printed in one colour; the colour belongs to the name and stays the same.
struct PictureTile<Picture: View>: View {
    let title: String
    /// What the colour is chosen by.
    let look: String
    var hasPicture = true
    @ViewBuilder let picture: () -> Picture

    private static var inks: [Int] { [0x14C47E, 0xFF2D55, 0xE8B60C, 0x5B8DEF, 0xB04AC4, 0xFF7A33, 0x9FB31A, 0x22B8CF] }
    private var number: Int { Int(TopPicks.unit("tile|" + look) * 1_000) }

    var body: some View {
        let ink = Color(hex: Self.inks[number % Self.inks.count])
        let printed = number / Self.inks.count % 3 != 0
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if !hasPicture { LinearGradient(colors: [ink, ink.mix(.black, 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                else if printed { picture().grayscale(1).contrast(1.1).colorMultiply(ink) }
                else { picture() }
            }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(printed ? 0.5 : 0.7)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                Text(title).font(.headline.weight(.semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 3)
                    .lineLimit(2).multilineTextAlignment(.leading).padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A cover from Apple's catalogue that fills the space it is given.
struct RemoteBackdrop: View {
    let url: String?
    var body: some View {
        GeometryReader { g in RemoteArtwork(url: url, size: max(g.size.width, 1), corner: 0).frame(width: g.size.width, height: g.size.height).clipped() }
    }
}
