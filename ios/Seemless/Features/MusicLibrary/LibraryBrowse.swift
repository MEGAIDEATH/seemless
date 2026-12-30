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
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .accessibilityLabel("Sort, currently \(current.key.label), \(current.ascending ? current.key.ascendingLabel : current.key.descendingLabel)")
        .accessibilityIdentifier("sort.\(section.rawValue)")
    }
}

/// Sorts on a background task when the list is large, keeping the last result on screen meanwhile.
struct SortedItems<Item: Sendable, Content: View>: View {
    let items: [Item]
    let key: String
    let sort: @Sendable ([Item]) -> [Item]
    @ViewBuilder let content: ([Item]) -> Content
    @State private var result: [Item]?
    @State private var resultKey: String?

    var body: some View {
        if items.count < 2000 {
            content(sort(items))
        } else {
            content(result ?? [])
                .overlay { if resultKey != key && result == nil { ProgressView() } }
                .task(id: key) {
                    let input = items, s = sort
                    let r = await Task.detached(priority: .userInitiated) { s(input) }.value
                    if !Task.isCancelled { result = r; resultKey = key }
                }
        }
    }
}

// MARK: albums

struct AlbumsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var query = ""
    @State private var selecting = false
    @State private var chosen: Set<AlbumID> = []

    private var filtered: [AlbumSummary] {
        var list = Array(library.index.albums.values)
        if library.settings.albumFilterFavorites { 
            let keys = Set(library.favoriteAlbums.map(\.key))
            list = list.filter { keys.contains($0.id.raw) }
        }
        let q = TextKey.fold(query)
        if !q.isEmpty { list = list.filter { TextKey.fold($0.title + " " + $0.artist).contains(q) } }
        return list
    }

    var body: some View {
        let pref = library.settings.sort(.albums), seed = library.shuffleSeed
        let list = filtered
        SortedItems(items: list, key: "\(pref)\(seed)\(query)\(library.settings.albumFilterFavorites)\(list.count)\(library.index.generation)",
                    sort: { LibrarySorter.albums($0, pref, seed: seed) }) { sorted in
            Group { if library.settings.albumLayout == .grid { grid(sorted) } else { rows(sorted) } }
                .toolbar { toolbar(sorted) }
                .safeAreaInset(edge: .bottom) { if selecting { bar(sorted.filter { chosen.contains($0.id) }) } }
        }
        .themedBackground()
        .navigationTitle("Albums")
        .searchable(text: $query, prompt: "Albums or artists")
    }

    @ToolbarContentBuilder private func toolbar(_ sorted: [AlbumSummary]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if selecting {
                SelectAllButton(all: chosen.count >= sorted.count) { chosen = $0 ? Set(sorted.map(\.id)) : [] }
            } else {
                FavoritesFilterButton(on: Binding(get: { library.settings.albumFilterFavorites }, set: { library.settings.albumFilterFavorites = $0 }),
                                      what: "albums")
                SortMenu(section: .albums)
                LayoutButton(layout: $library.settings.albumLayout, id: "albums.layout")
            }
            SelectButton(selecting: $selecting, id: "albums.select") { chosen = [] }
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
            note(sorted).listRowSeparator(.hidden)
            if !sorted.isEmpty && !selecting { buttons(sorted).listRowSeparator(.hidden) }
            ForEach(sorted) { a in
                if selecting {
                    Button { toggle(a) } label: { HStack { AlbumRow(album: a); Spacer(minLength: 8); SelectionMark(on: chosen.contains(a.id)) }.contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityAddTraits(chosen.contains(a.id) ? .isSelected : [])
                        .accessibilityIdentifier("select.\(a.title)")
                } else {
                    NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumRow(album: a) }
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
                NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a) }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumMenu(album: a) }
                    .accessibilityIdentifier("album.\(a.title)")
            }
        }
    }
}

struct AlbumCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let album: AlbumSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkImage(trackId: album.artworkTrackId, corner: 8)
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

struct FavoritesFilterButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Binding var on: Bool
    let what: String
    var body: some View {
        Menu {
            Picker("Show", selection: $on) {
                Text("All \(what.capitalized)").tag(false)
                Text("Favourite \(what.capitalized)").tag(true)
            }
        } label: { Image(systemName: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
        .accessibilityLabel(on ? "Showing favourite \(what)" : "Showing all \(what)")
        .accessibilityIdentifier("filter.\(what)")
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
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @State private var query = ""

    private var filtered: [ArtistSummary] {
        var list = Array(library.index.artists.values)
        if library.settings.artistFilterFavorites {
            let keys = Set(library.favoriteArtists.map(\.key))
            list = list.filter { keys.contains($0.id.raw) }
        }
        let q = TextKey.fold(query)
        if !q.isEmpty { list = list.filter { TextKey.fold($0.name).contains(q) } }
        return list
    }

    var body: some View {
        let pref = library.settings.sort(.artists), seed = library.shuffleSeed
        let list = filtered
        SortedItems(items: list, key: "\(pref)\(seed)\(query)\(library.settings.artistFilterFavorites)\(list.count)\(library.index.generation)",
                    sort: { LibrarySorter.artists($0, pref, seed: seed) }) { sorted in
            if library.settings.artistLayout == .grid { grid(sorted) } else { rows(sorted) }
        }
        .navigationTitle("Artists")
        .searchable(text: $query, prompt: "Artists")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                FavoritesFilterButton(on: Binding(get: { library.settings.artistFilterFavorites }, set: { library.settings.artistFilterFavorites = $0 }),
                                      what: "artists")
                SortMenu(section: .artists)
                LayoutButton(layout: $library.settings.artistLayout, id: "artists.layout")
            }
        }
    }

    private func rows(_ sorted: [ArtistSummary]) -> some View {
        ThemedList {
            if library.settings.artistFilterFavorites && sorted.isEmpty {
                EmptyFilterNote(text: "No favourite artists yet. Hold an artist, or tap the three dots on their page.")
                    .listRowSeparator(.hidden)
            }
            ForEach(sorted) { a in
                NavigationLink { ArtistPage(artistId: a.id) } label: {
                    HStack(spacing: 12) {
                        ArtworkImage(trackId: a.artworkTrackId, size: 48, corner: 24)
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
            if library.settings.artistFilterFavorites && sorted.isEmpty {
                EmptyFilterNote(text: "No favourite artists yet. Hold an artist, or tap the three dots on their page.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(sorted) { a in
                    NavigationLink { ArtistPage(artistId: a.id) } label: {
                        VStack(spacing: 6) {
                            ArtworkImage(trackId: a.artworkTrackId, corner: 0).aspectRatio(1, contentMode: .fit).clipShape(Circle())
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
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @State private var query = ""
    @State private var selecting = false
    @State private var chosen: Set<UUID> = []
    @State private var pendingDelete: Track?
    @State private var editing: Track?
    @State private var info: Track?

    private var filtered: [Track] {
        let q = TextKey.fold(query)
        guard !q.isEmpty else { return library.tracks }
        let words = q.split(separator: " ").map(String.init)
        return library.tracks.filter { t in
            let hay = library.index.searchText[t.id] ?? TextKey.fold("\(t.title) \(t.artist ?? "") \(t.album ?? "")")
            return words.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        let pref = library.settings.sort(.songs), seed = library.shuffleSeed
        let list = filtered
        SortedItems(items: list, key: "\(pref)\(seed)\(query)\(list.count)\(library.index.generation)",
                    sort: { LibrarySorter.songs($0, pref, seed: seed) }) { sorted in
            ThemedList {
                if !selecting { ShuffleHeader(tracks: sorted) }
                ForEach(sorted) { t in
                    if selecting { selectRow(t) } else { row(t, in: sorted) }
                }
            }
            .listStyle(.plain)
            .toolbar { toolbar(sorted) }
            .safeAreaInset(edge: .bottom) { if selecting { bar(sorted.filter { chosen.contains($0.id) }) } }
        }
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

    private func row(_ t: Track, in sorted: [Track]) -> some View {
        Button { player.play(sorted, startAt: sorted.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("song.\(t.title)")
            .swipeActions { Button(role: .destructive) { pendingDelete = t } label: { Label("Remove", systemImage: "trash") } }
            .swipeActions(edge: .leading) {
                Button { player.playNext([t.id]) } label: { Label("Play Next", systemImage: "text.insert") }.tint(Theme.accent)
                Button { library.toggleFavorite(t.id) } label: { Label(t.favorite ? "Unfavourite" : "Favourite", systemImage: t.favorite ? "heart.slash" : "heart") }
            }
            .contextMenu {
                TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t })
                Button { analysis.analyze(t, force: true) } label: { Label("Find Loops Again", systemImage: "wand.and.stars") }
                Button(role: .destructive) { pendingDelete = t } label: { Label("Remove from Seemless", systemImage: "trash") }
            }
    }

    private func selectRow(_ t: Track) -> some View {
        let on = chosen.contains(t.id)
        return Button { if chosen.remove(t.id) == nil { chosen.insert(t.id) } } label: {
            HStack { TrackRow(track: t); SelectionMark(on: on) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("select.\(t.title)")
    }

    @ToolbarContentBuilder private func toolbar(_ sorted: [Track]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if selecting {
                SelectAllButton(all: chosen.count >= sorted.count) { chosen = $0 ? Set(sorted.map(\.id)) : [] }
            } else {
                SortMenu(section: .songs, available: LibrarySorter.availableSongKeys(library.tracks))
            }
            SelectButton(selecting: $selecting, id: "songs.select") { chosen = [] }
        }
    }

    private func bar(_ tracks: [Track]) -> some View {
        let ids = tracks.map(\.id), all = !tracks.isEmpty && tracks.allSatisfy(\.favorite)
        return SelectionBar(count: tracks.count, what: "Song", name: "New Playlist", trackIds: ids, favorite: all,
                            onFavorite: { library.setFavorite(ids, !all) },
                            onDone: { withAnimation { selecting = false }; chosen = [] })
    }
}
