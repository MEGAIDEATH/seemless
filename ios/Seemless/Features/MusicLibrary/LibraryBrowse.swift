import SwiftUI
import SeemlessCore

// MARK: navigation
//
// Album and artist pages are opened by their stable identifier (each link carries the id of the album
// it shows, never a position in a list), so a tap always opens the album that was tapped.

// MARK: sorting

/// One sort control for every section: the options that section has, both directions, remembered per section.
struct SortMenu: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let section: SortSection
    var available: [SortKey]? = nil
    /// Inside another menu it has its name.
    var titled = false

    var body: some View {
        let current = library.settings.sort(section)
        Menu {
            Picker("Sort by", selection: Binding(get: { current.key }, set: { k in
                library.settings.setSort(SortPreference(key: k, ascending: k.naturalAscending), for: section)
            })) {
                ForEach(available ?? section.options, id: \.self) { Text($0.label).tag($0) }
            }
            if current.key != .random {
                Picker("Order", selection: Binding(get: { current.ascending }, set: { a in
                    library.settings.setSort(SortPreference(key: current.key, ascending: a), for: section)
                })) {
                    Text(current.key.ascendingLabel).tag(true)
                    Text(current.key.descendingLabel).tag(false)
                }
            } else {
                Button { library.shuffleSeed &+= 1 } label: { Label("Shuffle Again", systemImage: "shuffle") }
            }
        } label: {
            if titled { Label("Sort by \(current.key.label)", systemImage: "arrow.up.arrow.down") } else { Image(systemName: "arrow.up.arrow.down") }
        }
        .accessibilityLabel("Sort, currently \(current.key.label), \(current.ascending ? current.key.ascendingLabel : current.key.descendingLabel)")
        .accessibilityIdentifier("sort.\(section.rawValue)")
    }
}

// MARK: albums

struct AlbumsView: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View { AlbumsPage(list: library.lists.albums) }
}

private struct AlbumsPage: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var list: PreparedList<AlbumSummary>
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var query = ""
    @State private var selecting = false
    @State private var chosen: Set<AlbumID> = []

    var body: some View {
        let q = TextKey.fold(query), all = list.items ?? []
        let sorted = q.isEmpty ? all : all.filter { TextKey.fold($0.title + " " + $0.artist).contains(q) }
        Group { if library.settings.albumLayout == .grid { grid(sorted) } else { rows(sorted) } }
            .sectionMove(library.settings.albumLayout)
            .overlay { if list.items == nil { ProgressView() } }
            .toolbar { toolbar(sorted) }
            .safeAreaInset(edge: .bottom) { if selecting { bar(sorted.filter { chosen.contains($0.id) }) } }
            .themedBackground()
            .navigationTitle("Albums")
            .searchable(text: $query, prompt: "Albums or artists")
    }

    @ToolbarContentBuilder private func toolbar(_ sorted: [AlbumSummary]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if selecting {
                SelectAllButton(all: chosen.count >= sorted.count) { chosen = $0 ? Set(sorted.map(\.id)) : [] }
                SelectDoneButton { chosen = []; selecting = false }
            } else {
                PageMenu(id: "albums", layout: $library.settings.albumLayout, favorites: $library.settings.albumFilterFavorites, sort: .albums,
                         select: { chosen = []; selecting = true })
            }
        }
    }

    private func bar(_ albums: [AlbumSummary]) -> some View {
        let ids = albums.flatMap(\.trackIds), all = !albums.isEmpty && albums.allSatisfy(library.isFavorite)
        return SelectionBar(count: albums.count, what: "Album", name: albums.first?.title ?? "", trackIds: ids, favorite: all,
                            onFavorite: { library.setFavorite(albums, !all) },
                            onDone: { withAnimation { selecting = false }; chosen = [] })
    }

    private func toggle(_ a: AlbumSummary) { if chosen.remove(a.id) == nil { chosen.insert(a.id) } }

    private func grid(_ sorted: [AlbumSummary]) -> some View {
        ScrollView {
            FavoritesChip(on: $library.settings.albumFilterFavorites).padding(.horizontal, 16)
            note(sorted)
            if !sorted.isEmpty && !selecting { buttons(sorted).padding(.horizontal, 16).padding(.top, 8) }
            if selecting {
                LazyVGrid(columns: AlbumGrid.columns, alignment: .leading, spacing: 20) {
                    ForEach(sorted) { a in
                        Button { toggle(a) } label: {
                            AlbumCell(album: a).overlay(alignment: .topTrailing) { SelectionMark(on: chosen.contains(a.id)).padding(8) }
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(chosen.contains(a.id) ? .isSelected : [])
                        .accessibilityIdentifier("select.\(a.title)")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            } else {
                AlbumGrid(albums: sorted).padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
    }

    private func rows(_ sorted: [AlbumSummary]) -> some View {
        ThemedList {
            if library.settings.albumFilterFavorites { FavoritesChip(on: $library.settings.albumFilterFavorites).listRowSeparator(.hidden) }
            note(sorted).listRowSeparator(.hidden)
            if !sorted.isEmpty && !selecting { buttons(sorted).listRowSeparator(.hidden) }
            // the choice is outside the rows: every row is one view, so the list need not build them all to count them
            if selecting {
                ForEach(sorted) { a in
                    Button { toggle(a) } label: { HStack { AlbumRow(album: a); Spacer(minLength: 8); SelectionMark(on: chosen.contains(a.id)) }.contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityAddTraits(chosen.contains(a.id) ? .isSelected : [])
                        .accessibilityIdentifier("select.\(a.title)")
                }
            } else {
                ForEach(sorted) { a in
                    ZoomLink { AlbumDetailView(albumId: a.id) } label: { AlbumRow(album: a) }
                        .contextMenu { AlbumMenu(album: a) }
                        .accessibilityIdentifier("album.\(a.title)")
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder private func note(_ sorted: [AlbumSummary]) -> some View {
        if library.settings.albumFilterFavorites && sorted.isEmpty {
            EmptyFilterNote(text: "No favourite albums yet. Hold an album, or tap the three dots on its page.")
        }
    }

    private func buttons(_ sorted: [AlbumSummary]) -> some View {
        PlayShuffleButtons(play: { play(sorted, shuffle: false) }, shuffle: { play(sorted, shuffle: true) })
    }

    /// Every album shown, one after the other as they are sorted, or all their songs mixed.
    private func play(_ albums: [AlbumSummary], shuffle: Bool) {
        let tracks = library.index.tracks(albums.flatMap(\.trackIds))
        guard !tracks.isEmpty else { return }
        player.play(tracks, startAt: shuffle ? Int.random(in: 0..<tracks.count) : 0, shuffle: shuffle)
    }
}

/// Square artwork in evenly spaced columns that fill the width (two on an iPhone in portrait, more on
/// wider screens and in landscape). Each cell links to its album by identifier.
struct AlbumGrid: View {
    @ObservedObject var themeObserver = ThemeState.shared
    static let columns = [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)]
    let albums: [AlbumSummary]
    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 20) {
            ForEach(albums) { a in
                ZoomLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a) }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumMenu(album: a) }
                    .accessibilityIdentifier("album.\(a.title)")
            }
        }
    }
}

struct AlbumCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let album: AlbumSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkImage(trackId: album.artworkTrackId, corner: 8).zoomCover(8)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(album.artist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(album.title), \(album.artist)")
    }
}

/// Album actions, shared by the grid's context menu and the album page.
struct AlbumMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let album: AlbumSummary
    var onEdit: (() -> Void)? = nil

    var body: some View {
        let tracks = library.index.tracks(album.trackIds)
        Button { player.play(tracks, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play") }
        Button { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } } label: { Label("Shuffle", systemImage: "shuffle") }
        Button { player.playNext(album.trackIds) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(album.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
        AddToPlaylistMenu(title: "Add to Playlist", systemImage: "music.note.list", newName: album.title) { album.trackIds }
        let favorite = library.isFavorite(album)
        Button { library.toggleFavorite(album) } label: {
            Label(favorite ? "Remove Album from Favourites" : "Add Album to Favourites", systemImage: favorite ? "heart.slash" : "heart")
        }
        if let onEdit { Button(action: onEdit) { Label("Edit Album Info…", systemImage: "pencil") } }
        else { AlbumEditLink(album: album) }
        Button { library.pendingFetch = .album(album.id) } label: { Label("Fetch Metadata…", systemImage: "text.magnifyingglass") }
        Button { AppleMusicLinks.copy(album, library: library) } label: { Label("Copy Apple Music Link", systemImage: "link") }
        Button { library.pendingLinks = LinkRequest(subject: .album(AppleMusicLinks.item(album, library))) } label: { Label("Links of Its Songs…", systemImage: "list.bullet") }
        Button { library.pendingShare = .album(album.id) } label: { Label("Share Album…", systemImage: "square.and.arrow.up") }
    }
}

/// Opens the album editor from a context menu (which cannot own a sheet itself).
struct AlbumEditLink: View {
    @EnvironmentObject var library: LibraryModel
    let album: AlbumSummary
    var body: some View {
        Button { library.pendingAlbumEdit = album.id } label: { Label("Edit Album Info…", systemImage: "pencil") }
    }
}

struct EmptyFilterNote: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "heart").font(.largeTitle).foregroundStyle(Theme.secondaryText)
            Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .padding(32)
    }
}

// MARK: album page

struct ContentUnavailableNote: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let title: String
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: artists

struct ArtistsView: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View { ArtistsPage(list: library.lists.artists) }
}

private struct ArtistsPage: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var list: PreparedList<ArtistSummary>
    @EnvironmentObject var library: LibraryModel
    @State private var query = ""

    var body: some View {
        let q = TextKey.fold(query), all = list.items ?? []
        let sorted = q.isEmpty ? all : all.filter { TextKey.fold($0.name).contains(q) }
        Group { if library.settings.artistLayout == .grid { grid(sorted) } else { rows(sorted) } }
            .sectionMove(library.settings.artistLayout)
            .overlay { if list.items == nil { ProgressView() } }
        .navigationTitle("Artists")
        .searchable(text: $query, prompt: "Artists")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                PageMenu(id: "artists", layout: $library.settings.artistLayout, favorites: $library.settings.artistFilterFavorites, sort: .artists)
            }
        }
    }

    private func rows(_ sorted: [ArtistSummary]) -> some View {
        ThemedList {
            if library.settings.artistFilterFavorites { FavoritesChip(on: $library.settings.artistFilterFavorites).listRowSeparator(.hidden) }
            if library.settings.artistFilterFavorites && sorted.isEmpty {
                EmptyFilterNote(text: "No favourite artists yet. Hold an artist, or tap the three dots on their page.")
                    .listRowSeparator(.hidden)
            }
            ForEach(sorted) { a in
                ZoomLink { ArtistPage(artistId: a.id) } label: {
                    HStack(spacing: 12) {
                        ArtworkImage(trackId: a.artworkTrackId, size: 48, corner: 24).zoomCover(24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.name).lineLimit(1)
                            Text(detail(a)).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                    }
                }
                .contextMenu { ArtistMenu(artist: a) }
                .accessibilityIdentifier("artist.\(a.name)")
            }
        }
        .listStyle(.plain)
    }

    private func grid(_ sorted: [ArtistSummary]) -> some View {
        ScrollView {
            FavoritesChip(on: $library.settings.artistFilterFavorites).padding(.horizontal, 16)
            if library.settings.artistFilterFavorites && sorted.isEmpty {
                EmptyFilterNote(text: "No favourite artists yet. Hold an artist, or tap the three dots on their page.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(sorted) { a in
                    ZoomLink { ArtistPage(artistId: a.id) } label: {
                        VStack(spacing: 6) {
                            ArtworkImage(trackId: a.artworkTrackId, corner: 0).aspectRatio(1, contentMode: .fit).clipShape(Circle()).zoomCover(80)
                            Text(a.name).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(detail(a)).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        .contentShape(Rectangle()).accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { ArtistMenu(artist: a) }
                    .accessibilityIdentifier("artist.\(a.name)")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .themedBackground()
    }

    private func detail(_ a: ArtistSummary) -> String {
        "\(a.albumIds.count) album\(a.albumIds.count == 1 ? "" : "s"), \(a.trackIds.count) song\(a.trackIds.count == 1 ? "" : "s")"
    }
}

/// What a held artist offers.
struct ArtistMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let artist: ArtistSummary
    var body: some View {
        let tracks = library.index.tracks(artist.trackIds)
        Button { player.play(tracks, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play") }.disabled(tracks.isEmpty)
        Button { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } } label: { Label("Shuffle", systemImage: "shuffle") }.disabled(tracks.isEmpty)
        Button { player.playNext(artist.trackIds) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(artist.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
        AddToPlaylistMenu(title: "Add to Playlist", systemImage: "music.note.list", newName: artist.name) { artist.trackIds }
        ArtistFavoriteButton(artist: artist)
    }
}

struct ArtistFavoriteButton: View {
    @EnvironmentObject var library: LibraryModel
    let artist: ArtistSummary
    var body: some View {
        if artist.id.raw != "unknown-artist" {
            let on = library.isFavorite(artist)
            Button { library.toggleFavorite(artist) } label: { Label(on ? "Remove Artist from Favourites" : "Add Artist to Favourites", systemImage: on ? "heart.slash" : "heart") }
        }
    }
}

// MARK: songs

/// All songs. No favourites filter here (by design): Favourites has its own list.
struct SongsView: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View { SongsPage(list: library.lists.songs) }
}

private struct SongsPage: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var list: PreparedList<UUID>
    @StateObject private var filter = SongFilter()
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var query = ""
    @State private var selecting = false
    @State private var chosen: Set<UUID> = []
    @State private var pendingDelete: Track?
    @State private var editing: Track?
    @State private var info: Track?
    @State private var keys = Kept<Int, [SortKey]>()

    var body: some View {
        let all = list.items ?? []
        let ids = TextKey.fold(query).isEmpty ? all : filter.found.items ?? all
        SongList(ids: ids, selecting: selecting, chosen: chosen,
                 play: { play(ids, from: $0) },
                 shuffle: { play(ids, from: nil) },
                 choose: { if chosen.remove($0) == nil { chosen.insert($0) } },
                 remove: { pendingDelete = $0 }, edit: { editing = $0 }, info: { info = $0 })
            .equatable()
            .overlay { if list.items == nil { ProgressView() } }
            .toolbar { toolbar(ids) }
            .safeAreaInset(edge: .bottom) { if selecting { bar(ids) } }
            .onChange(of: query) { filter.look(for: $0, in: all, library.index) }
            .onChange(of: list.items) { filter.look(for: query, in: $0 ?? [], library.index) }
        .navigationTitle("Songs")
        .searchable(text: $query, prompt: "Songs, artists, albums")
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
        .confirmationDialog("Remove “\(pendingDelete?.title ?? "")” from Seemless?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Remove Song", role: .destructive) {
                if let t = pendingDelete {
                    if player.current?.id == t.id { player.stop() }
                    library.remove([t.id])
                }
                pendingDelete = nil
            }
        } message: { Text("Seemless deletes its own copy of the file. The original in Files is not touched. Saved loops are kept.") }
    }

    /// Nil: mixed, beginning with any song.
    private func play(_ ids: [UUID], from first: UUID?) {
        let tracks = ids.compactMap(library.track)
        guard !tracks.isEmpty else { return }
        if let first { player.play(tracks, startAt: tracks.firstIndex { $0.id == first } ?? 0, shuffle: false) }
        else { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) }
    }

    @ToolbarContentBuilder private func toolbar(_ ids: [UUID]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if selecting {
                SelectAllButton(all: chosen.count >= ids.count) { chosen = $0 ? Set(ids) : [] }
                SelectDoneButton { chosen = []; selecting = false }
            } else {
                PageMenu(id: "songs", sort: .songs, sortKeys: keys.value(library.index.generation) { LibrarySorter.availableSongKeys(library.tracks) }, select: { chosen = []; selecting = true })
            }
        }
    }

    private func bar(_ shown: [UUID]) -> some View {
        let ids = shown.filter(chosen.contains), tracks = ids.compactMap(library.track), all = !tracks.isEmpty && tracks.allSatisfy(\.favorite)
        return SelectionBar(count: tracks.count, what: "Song", name: "New Playlist", trackIds: ids, favorite: all,
                            onFavorite: { library.setFavorite(ids, !all) },
                            onDone: { withAnimation { selecting = false }; chosen = [] })
    }
}

/// The rows of Songs. Drawn again only when the songs or the selection change, not with every change of the player or the
/// library; and each song is exactly one view, so the list never builds thousands of rows to know how long it is.
private struct SongList: View, Equatable {
    let ids: [UUID]
    let selecting: Bool
    let chosen: Set<UUID>
    let play: (UUID?) -> Void
    let shuffle: () -> Void
    let choose: (UUID) -> Void
    let remove: (Track) -> Void
    let edit: (Track) -> Void
    let info: (Track) -> Void

    static func == (a: SongList, b: SongList) -> Bool { a.selecting == b.selecting && a.ids == b.ids && a.chosen == b.chosen }

    var body: some View {
        ThemedList {
            if !selecting && !ids.isEmpty {
                PlayShuffleButtons(play: { play(ids.first) }, shuffle: shuffle).listRowSeparator(.hidden)
            }
            ForEach(ids, id: \.self) { id in
                SongListRow(id: id, selecting: selecting, on: chosen.contains(id), play: play, choose: choose, remove: remove, edit: edit, info: info)
            }
        }
        .listStyle(.plain)
    }
}

private struct SongListRow: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let id: UUID
    let selecting: Bool
    let on: Bool
    let play: (UUID?) -> Void
    let choose: (UUID) -> Void
    let remove: (Track) -> Void
    let edit: (Track) -> Void
    let info: (Track) -> Void

    var body: some View {
        let t = library.track(id)
        Button { if selecting { choose(id) } else { play(id) } } label: {
            HStack {
                if let t { TrackRow(track: t) }
                if selecting { SelectionMark(on: on) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on && selecting ? .isSelected : [])
        .accessibilityIdentifier((selecting ? "select." : "song.") + (t?.title ?? ""))
        .swipeActions {
            if !selecting, let t { Button(role: .destructive) { remove(t) } label: { Label("Remove", systemImage: "trash") } }
        }
        .swipeActions(edge: .leading) {
            if !selecting, let t {
                Button { player.playNext([id]) } label: { Label("Play Next", systemImage: "text.insert") }.tint(Theme.accent)
                Button { library.toggleFavorite(id) } label: { Label(t.favorite ? "Unfavourite" : "Favourite", systemImage: t.favorite ? "heart.slash" : "heart") }
            }
        }
        .contextMenu { if !selecting, let t { TrackMenu(track: t, onEditTags: { edit(t) }, onInfo: { info(t) }) } }
    }
}
