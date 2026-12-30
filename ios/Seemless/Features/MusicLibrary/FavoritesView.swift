import SwiftUI
import SeemlessCore

/// Library › Favourites: the favourite songs, as a list or a grid (remembered). Favourite albums and artists are found with
/// the filter of their own sections.
struct FavoritesView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var editing: Track?
    @State private var info: Track?
    private struct Shown: Equatable { let songs: Int, order: SortPreference, seed: UInt64 }
    @State private var kept = Kept<Shown, [Track]>()

    var body: some View {
        let order = library.settings.sort(.favoriteSongs)
        let songs = kept.value(Shown(songs: library.tracksVersion, order: order, seed: library.shuffleSeed)) {
            LibrarySorter.songs(library.tracks.filter(\.favorite), order, seed: library.shuffleSeed)
        }
        Group {
            if library.settings.favoritesLayout == .grid { grid(songs) } else { list(songs) }
        }
        .sectionMove(library.settings.favoritesLayout)
        .navigationTitle("Favourites")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                PageMenu(id: "favourites", layout: $library.settings.favoritesLayout, sort: .favoriteSongs)
            }
        }
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }

    @ViewBuilder private func top(_ songs: [Track]) -> some View {
        if songs.isEmpty {
            EmptyFilterNote(text: "No favourite songs yet. Hold a song and add it to your favourites.").frame(maxWidth: .infinity)
        } else {
            PlayShuffleButtons(play: { player.play(songs, startAt: 0, shuffle: false) },
                               shuffle: { player.play(songs, startAt: Int.random(in: 0..<songs.count), shuffle: true) })
        }
    }

    private func grid(_ songs: [Track]) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                top(songs)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                    ForEach(songs) { t in song(t, in: songs) { SongCard(track: t) } }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .themedBackground()
    }

    private func list(_ songs: [Track]) -> some View {
        ThemedList {
            top(songs).listRowSeparator(.hidden)
            ForEach(songs) { t in song(t, in: songs) { TrackRow(track: t) } }
        }
        .listStyle(.plain)
    }

    private func song<L: View>(_ t: Track, in songs: [Track], @ViewBuilder label: () -> L) -> some View {
        Button { player.play(songs, startAt: songs.firstIndex { $0.id == t.id } ?? 0, shuffle: false) } label: { label() }
            .buttonStyle(.plain)
            .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t }) }
            .accessibilityIdentifier("favourite.\(t.title)")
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
            ArtworkImage(trackId: album.artworkTrackId, size: 56, corner: 6).zoomCover(6)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).lineLimit(1)
                Text("\(album.artist) · \(album.trackCount) song\(album.trackCount == 1 ? "" : "s")").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
    }
}
