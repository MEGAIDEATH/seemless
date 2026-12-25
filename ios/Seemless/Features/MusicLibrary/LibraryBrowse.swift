import SwiftUI
import SeemlessCore

// MARK: navigation

/// Album and artist pages are opened by their stable identifier (never by a position in a list), so a
/// tap always opens the album that was tapped, whatever order or filter the grid shows.
extension View {
    func libraryDestinations() -> some View {
        navigationDestination(for: AlbumID.self) { AlbumDetailView(albumId: $0) }
            .navigationDestination(for: ArtistID.self) { ArtistDetailView(artistId: $0) }
    }
}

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
    @State private var query = ""

    private var filtered: [AlbumSummary] {
        var list = Array(library.index.albums.values)
        if library.settings.albumFilterFavorites { list = list.filter { $0.favoriteCount > 0 } }
        let q = TextKey.fold(query)
        if !q.isEmpty { list = list.filter { TextKey.fold($0.title + " " + $0.artist).contains(q) } }
        return list
    }

    var body: some View {
        let pref = library.settings.sort(.albums), seed = library.shuffleSeed
        let list = filtered
        SortedItems(items: list, key: "\(pref)\(seed)\(query)\(library.settings.albumFilterFavorites)\(list.count)\(library.index.generation)",
                    sort: { LibrarySorter.albums($0, pref, seed: seed) }) { sorted in
            ScrollView {
                if library.settings.albumFilterFavorites && sorted.isEmpty {
                    EmptyFilterNote(text: "No favourite albums yet. An album appears here once one of its songs is a favourite.")
                }
                AlbumGrid(albums: sorted)
                    .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .background(Theme.background)
        .navigationTitle("Albums")
        .searchable(text: $query, prompt: "Albums or artists")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                FavoritesFilterButton(on: Binding(get: { library.settings.albumFilterFavorites }, set: { library.settings.albumFilterFavorites = $0 }),
                                      what: "albums")
                SortMenu(section: .albums)
            }
        }
    }
}

/// Square artwork in evenly spaced columns that fill the width (two on an iPhone in portrait, more on
/// wider screens and in landscape). Each cell links to its album by identifier.
struct AlbumGrid: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let albums: [AlbumSummary]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(albums) { a in
                NavigationLink(value: a.id) { AlbumCell(album: a) }
                    .buttonStyle(.plain)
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
        .contextMenu { AlbumMenu(album: album) }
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
        Menu {
            Button { library.createPlaylist(album.title, trackIds: album.trackIds) } label: { Label("New Playlist", systemImage: "plus") }
            ForEach(library.playlists) { p in Button(p.name) { library.addToPlaylist(p.id, album.trackIds) } }
        } label: { Label("Add to Playlist", systemImage: "music.note.list") }
        let allFav = album.favoriteCount == album.trackCount
        Button { library.setFavorite(album.trackIds, !allFav) } label: {
            Label(allFav ? "Remove Songs from Favourites" : "Add All Songs to Favourites", systemImage: allFav ? "heart.slash" : "heart")
        }
        if let onEdit { Button(action: onEdit) { Label("Edit Album Info…", systemImage: "pencil") } }
        else { AlbumEditLink(album: album) }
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

struct AlbumDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let albumId: AlbumID
    @State private var editingTrack: Track?
    @State private var info: Track?
    @State private var editingAlbum = false
    @State private var albumTint: Color?
    @Environment(\.horizontalSizeClass) private var hSize

    var body: some View {
        Group {
            if let album = library.index.albums[albumId] {
                content(album)
            } else {
                ContentUnavailableNote(title: "Album not found", text: "It may have been removed from the library or renamed.")
            }
        }
        .background(Theme.background)
        .navigationTitle(library.index.albums[albumId]?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .tint(albumTint ?? Theme.accent)
        .sheet(item: $editingTrack) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
        .sheet(isPresented: $editingAlbum) { AlbumEditorView(albumId: albumId) }
        .task(id: "\(albumId)\(library.settings.accentMode)\(library.artworkRevision)") { await loadTint() }
    }

    private var accent: Color { albumTint ?? Theme.accent }

    private func content(_ album: AlbumSummary) -> some View {
        let tracks = library.index.tracks(album.trackIds)
        let discs = Set(tracks.map { $0.discNumber ?? 1 })
        return List {
            header(album, tracks: tracks)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(discs.sorted(), id: \.self) { disc in
                Section {
                    ForEach(tracks.filter { ($0.discNumber ?? 1) == disc }) { t in
                        AlbumTrackRow(track: t, album: album, accent: accent, onPlay: { player.play(tracks, startAt: tracks.firstIndex(of: t) ?? 0, shuffle: false) },
                                      onEdit: { editingTrack = t }, onInfo: { info = t })
                    }
                } header: {
                    if discs.count > 1 { Text("Disc \(disc)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText) }
                }
            }
            Text(footer(album)).font(.footnote).foregroundStyle(Theme.secondaryText)
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu { AlbumMenu(album: album, onEdit: { editingAlbum = true }) } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Album actions")
            }
        }
    }

    private func header(_ album: AlbumSummary, tracks: [Track]) -> some View {
        VStack(spacing: 10) {
            ArtworkImage(trackId: album.artworkTrackId, size: hSize == .regular ? 320 : 260, corner: 12)
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                .padding(.top, 8)
            Text(album.title).font(.title2.weight(.bold)).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("albumDetail.title")
            NavigationLink(value: album.artistId) { Text(album.artist).font(.title3).foregroundStyle(accent) }
                .buttonStyle(.plain)
            let meta = [album.genre, album.year.map(String.init)].compactMap { $0 }
            if !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText) }
            HStack(spacing: 12) {
                Button { player.play(tracks, startAt: 0, shuffle: false) } label: {
                    Label("Play", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                Button { if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } } label: {
                    Label("Shuffle", systemImage: "shuffle").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .buttonStyle(.bordered)
            .tint(accent)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }

    private func footer(_ a: AlbumSummary) -> String {
        let minutes = Int((Double(a.durationMs) / 60_000).rounded())
        var parts = ["\(a.trackCount) song\(a.trackCount == 1 ? "" : "s")", "\(minutes) minute\(minutes == 1 ? "" : "s")"]
        if a.favoriteCount > 0 { parts.append("\(a.favoriteCount) favourite\(a.favoriteCount == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }

    /// "Artwork of the album you're viewing": the album's colour, made readable on the theme.
    private func loadTint() async {
        guard library.settings.accentMode == .album, let id = library.index.albums[albumId]?.artworkTrackId else { albumTint = nil; return }
        let store = library.artworkStore
        let c = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
        albumTint = c.map { ThemeState.shared.readable($0) }
    }
}

struct AlbumTrackRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let track: Track
    let album: AlbumSummary
    let accent: Color
    let onPlay: () -> Void
    let onEdit: () -> Void
    let onInfo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if player.current?.id == track.id { Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(accent) }
                else { Text(track.trackNumber.map(String.init) ?? "–").foregroundStyle(Theme.secondaryText) }
            }
            .font(.subheadline.monospacedDigit())
            .frame(minWidth: 24, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(2).foregroundStyle(player.current?.id == track.id ? accent : .primary)
                if track.displayArtist != album.artist {
                    Text(track.displayArtist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if !library.loops(for: track.id).isEmpty { Image(systemName: "infinity").font(.caption).foregroundStyle(accent).accessibilityLabel("Has saved loops") }
            Button { library.toggleFavorite(track.id) } label: {
                Image(systemName: track.favorite ? "heart.fill" : "heart").foregroundStyle(track.favorite ? accent : Theme.secondaryText)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(track.favorite ? "Remove \(track.title) from favourites" : "Add \(track.title) to favourites")
            Text(formatTime(track.durationMs)).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            Menu { TrackMenu(track: track, onEditTags: onEdit, onInfo: onInfo) } label: {
                Image(systemName: "ellipsis").frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More for \(track.title)")
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Play", onPlay)
        .contextMenu { TrackMenu(track: track, onEditTags: onEdit, onInfo: onInfo) }
        .listRowBackground(Color.clear)
    }
}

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
        if library.settings.artistFilterFavorites { list = list.filter { $0.favoriteCount > 0 } }
        let q = TextKey.fold(query)
        if !q.isEmpty { list = list.filter { TextKey.fold($0.name).contains(q) } }
        return list
    }

    var body: some View {
        let pref = library.settings.sort(.artists), seed = library.shuffleSeed
        let list = filtered
        SortedItems(items: list, key: "\(pref)\(seed)\(query)\(library.settings.artistFilterFavorites)\(list.count)\(library.index.generation)",
                    sort: { LibrarySorter.artists($0, pref, seed: seed) }) { sorted in
            List {
                if library.settings.artistFilterFavorites && sorted.isEmpty {
                    EmptyFilterNote(text: "No favourite artists yet. An artist appears here once one of their songs is a favourite.")
                        .listRowSeparator(.hidden)
                }
                ForEach(sorted) { a in
                    NavigationLink(value: a.id) {
                        HStack(spacing: 12) {
                            ArtworkImage(trackId: a.artworkTrackId, size: 48, corner: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.name).lineLimit(1)
                                Text(detail(a)).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                            }
                        }
                    }
                    .accessibilityIdentifier("artist.\(a.name)")
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("Artists")
        .searchable(text: $query, prompt: "Artists")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                FavoritesFilterButton(on: Binding(get: { library.settings.artistFilterFavorites }, set: { library.settings.artistFilterFavorites = $0 }),
                                      what: "artists")
                SortMenu(section: .artists)
            }
        }
    }

    private func detail(_ a: ArtistSummary) -> String {
        "\(a.albumIds.count) album\(a.albumIds.count == 1 ? "" : "s"), \(a.trackIds.count) song\(a.trackIds.count == 1 ? "" : "s")"
    }
}

struct ArtistDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let artistId: ArtistID
    @State private var editing: Track?
    @State private var info: Track?

    var body: some View {
        if let a = library.index.artists[artistId] {
            let albums = LibrarySorter.albums(a.albumIds.compactMap { library.index.albums[$0] }, SortPreference(key: .year, ascending: false))
            let tracks = albums.flatMap { library.index.tracks($0.trackIds) }
            List {
                ShuffleHeader(tracks: tracks)
                Section("Albums") {
                    AlbumGrid(albums: albums).padding(.vertical, 6)
                        .listRowSeparator(.hidden)
                }
                Section("Songs") {
                    ForEach(LibrarySorter.songs(tracks, SortPreference(key: .playCount, ascending: false)).prefix(20)) { t in
                        Button { player.play(tracks, startAt: tracks.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
                            .buttonStyle(.plain)
                            .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t }) }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle(a.name)
            .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
            .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
        } else {
            ContentUnavailableNote(title: "Artist not found", text: "Their songs may have been removed or retagged.")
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
            List {
                ShuffleHeader(tracks: sorted)
                ForEach(sorted) { t in
                    Button { player.play(sorted, startAt: sorted.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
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
            }
            .listStyle(.plain)
        }
        .navigationTitle("Songs")
        .searchable(text: $query, prompt: "Songs, artists, albums")
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { SortMenu(section: .songs, available: LibrarySorter.availableSongKeys(library.tracks)) } }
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
}
