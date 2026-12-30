import SwiftUI
import SeemlessCore

/// Library › Favourites: favourite songs or favourite albums, each as a list or a grid (remembered).
struct FavoritesView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var editing: Track?
    @State private var info: Track?

    private var songs: [Track] {
        LibrarySorter.songs(library.tracks.filter(\.favorite), library.settings.sort(.favoriteSongs), seed: library.shuffleSeed)
    }
    private var albums: [AlbumSummary] {
        let dates = Dictionary(library.favoriteAlbums.map { ($0.key, $0.favoritedAt) }, uniquingKeysWith: { a, _ in a })
        let list = library.favoriteAlbums.compactMap { library.index.albums[AlbumID($0.key)] }
        return LibrarySorter.albums(list, library.settings.sort(.favoriteAlbums), seed: library.shuffleSeed, favorited: dates)
    }

    var body: some View {
        let albumsShown = library.settings.favoritesKind == .albums
        let isGrid = library.settings.favoritesLayout == .grid
        Group {
            if isGrid { grid(albumsShown) } else { list(albumsShown) }
        }
        .navigationTitle("Favourites")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                LayoutButton(layout: $library.settings.favoritesLayout, id: "favourites.layout")
                SortMenu(section: albumsShown ? .favoriteAlbums : .favoriteSongs)
            }
        }
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }

    private var kindPicker: some View {
        Picker("Show", selection: Binding(get: { library.settings.favoritesKind }, set: { library.settings.favoritesKind = $0 })) {
            ForEach(FavoritesKind.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("favourites.kind")
    }

    private func note(_ albumsShown: Bool) -> some View {
        EmptyFilterNote(text: albumsShown ? "No favourite albums yet. Hold an album, or tap the three dots on its page."
                                          : "No favourite songs yet. Hold a song and add it to your favourites.")
            .frame(maxWidth: .infinity)
    }

    private func buttons(_ tracks: [Track]) -> some View {
        PlayShuffleButtons(play: { player.play(tracks, startAt: 0, shuffle: false) },
                           shuffle: { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) })
    }

    @ViewBuilder private func grid(_ albumsShown: Bool) -> some View {
        let songs = self.songs, albums = self.albums
        let tracks = albumsShown ? library.index.tracks(albums.flatMap(\.trackIds)) : songs
        ScrollView {
            VStack(spacing: 14) {
                kindPicker
                if tracks.isEmpty { note(albumsShown) } else { buttons(tracks) }
                if albumsShown { AlbumGrid(albums: albums) } else { songGrid(songs) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .themedBackground()
    }

    private func songGrid(_ songs: [Track]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(songs) { t in
                Button { player.play(songs, startAt: songs.firstIndex(of: t) ?? 0, shuffle: false) } label: { SongCard(track: t) }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t }) }
                    .accessibilityIdentifier("favourite.\(t.title)")
            }
        }
    }

    @ViewBuilder private func list(_ albumsShown: Bool) -> some View {
        let songs = self.songs, albums = self.albums
        let tracks = albumsShown ? library.index.tracks(albums.flatMap(\.trackIds)) : songs
        ThemedList {
            kindPicker.listRowSeparator(.hidden)
            if tracks.isEmpty { note(albumsShown).listRowSeparator(.hidden) } else { buttons(tracks).listRowSeparator(.hidden) }
            if albumsShown {
                ForEach(albums) { a in
                    NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumRow(album: a) }
                        .contextMenu { AlbumMenu(album: a) }
                        .accessibilityIdentifier("album.\(a.title)")
                }
            } else {
                ForEach(songs) { t in
                    Button { player.play(songs, startAt: songs.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t }) }
                        .accessibilityIdentifier("favourite.\(t.title)")
                }
            }
        }
        .listStyle(.plain)
    }
}

/// A song as a cell of a grid.
struct SongCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var player: PlayerController
    let track: Track
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkImage(trackId: track.id, corner: 8).aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).font(.subheadline.weight(.medium)).foregroundStyle(player.current?.id == track.id ? Theme.accent : Color.primary).lineLimit(1)
                Text(track.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track.title), \(track.displayArtist)")
    }
}

/// An album as a row of a list.
struct AlbumRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let album: AlbumSummary
    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: album.artworkTrackId, size: 56, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).lineLimit(1)
                Text("\(album.artist) · \(album.trackCount) song\(album.trackCount == 1 ? "" : "s")").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
    }
}

/// Switches a section between a grid and a list; the choice is remembered.
struct LayoutButton: View {
    @Binding var layout: PlaylistLayout
    let id: String
    var body: some View {
        Button { layout = layout == .grid ? .list : .grid } label: { Image(systemName: layout == .grid ? "list.bullet" : "square.grid.2x2") }
            .accessibilityLabel(layout == .grid ? "Show as List" : "Show as Grid")
            .accessibilityIdentifier(id)
    }
}
