import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// The Library: browsing and managing music. The title, a "…" menu (Organize, Import, Find Loops), a tile for each
/// section (`LibraryTiles.swift`), and what was added recently. Recently Played and
/// For You are on Home.
struct LibraryView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @Binding var path: NavigationPath
    @State private var importing = false
    @State private var receiving = false
    @State private var organizing = false
    @State private var selected: HomeItem?
    @State private var tiles = LibraryTileContent()
    @State private var keptRecent = Kept<RecentKey, [RecentItem]>()

    static let importTypes: [UTType] = [.audio, .zip, UTType("org.xiph.flac"), UTType("org.xiph.ogg-audio"), UTType(filenameExtension: "ogg"),
                                        UTType(filenameExtension: "flac"), UTType(filenameExtension: "oga")].compactMap { $0 }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.tracks.isEmpty { emptyState } else { content }
            }
            .pageDestinations()
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if organizing {
                        Button("Done") { selected = nil; withAnimation { organizing = false } }.fontWeight(.semibold).accessibilityIdentifier("library.done")
                    } else {
                    Menu {
                        if !library.tracks.isEmpty {
                            Button { withAnimation { organizing = true } } label: { Label("Organize", systemImage: "square.grid.2x2") }.accessibilityIdentifier("library.organize")
                        }
                        Button { importing = true } label: { Label("Import Songs or ZIP", systemImage: "square.and.arrow.down") }
                        Button { receiving = true } label: { Label("Receive from Computer", systemImage: "desktopcomputer") }.accessibilityIdentifier("library.receive")
                        Button { analysis.analyzeAll(library.tracks) } label: { Label("Find Loops in All Songs", systemImage: "wand.and.stars") }
                        if analysis.pendingCount > 0 {
                            Button(role: .destructive) { analysis.cancelAll() } label: { Label("Stop Finding Loops", systemImage: "stop") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                    .disabled(library.importing)
                    }
                }
            }
            .sheet(isPresented: Binding(get: { organizing && selected != nil }, set: { if !$0 { selected = nil } })) {
                if let item = selected { TilePanel(content: tiles, item: item) { selected = nil }.tilePanelSheet() }
            }
            .onChange(of: library.tracks.isEmpty) { empty in if empty { organizing = false; selected = nil } }
            .sheet(isPresented: $receiving) { ReceiveView(importer: library.archives) }

            .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): library.importChosen(urls)
                case .failure(let e): library.importMessages.append(e.localizedDescription)
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                ArchiveImportBadge(service: library.archives)
                if library.importing { ProgressView("Importing…").padding(10).background(.thinMaterial, in: Capsule()).padding(.top, 8) }
                else if analysis.pendingCount > 0 {
                    Label("Finding loops: \(analysis.pendingCount) song\(analysis.pendingCount == 1 ? "" : "s") left", systemImage: "wand.and.stars")
                        .font(.footnote).padding(8).background(.thinMaterial, in: Capsule()).padding(.top, 8)
                }
                }
            }
            .alert("Import", isPresented: Binding(get: { !library.importMessages.isEmpty }, set: { if !$0 { library.importMessages.removeAll() } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.importMessages.joined(separator: "\n")) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "infinity").font(.system(size: 54)).foregroundStyle(Theme.accent)
            Text("Your library is empty").font(.title3.weight(.semibold))
            Text("Import songs or a ZIP file with songs from Files. Seemless copies them to Files › On My iPhone › Seemless › Music, by artist and album, so loops keep working even if the originals move.\nFLAC, WAV, AIFF, ALAC, AAC/M4A, MP3 and Ogg Vorbis are supported. Songs from Apple Music cannot be imported (they are protected).")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 32)
            Button { importing = true } label: { Label("Import Songs", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
            ReceiveButton(receiving: $receiving)
        }
    }

    /// A scrolling page (not a List): each tile is its own control, so a tap opens exactly the album
    /// that was tapped. (Several links inside one List row all fire the first one — the old bug.)
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if organizing {
                    // room to bring the last tile above the panel
                    TileOrganizer(content: tiles, selected: $selected).padding(.bottom, selected == nil ? 0 : 230)
                } else { sectionTiles }
                let recent = organizing ? [] : self.recent
                if !recent.isEmpty {
                    sectionTitle("Recently Added", subtitle: nil)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                        ForEach(recent) { r in recentCell(r) }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .task(id: tileKey) { await loadTiles() }
    }

    private var tileKey: LibraryTileContent.Key {
        LibraryTileContent.Key(generation: library.index.generation, playlists: library.playlists.count + library.smartPlaylists.count, loops: library.loops.count, first: playlistCovers)
    }
    private var playlistCovers: [UUID] {
        var out: [UUID] = []
        for p in library.playlists { if out.count == 12 { break }; if let c = library.playlistArtwork(p).first, !out.contains(c) { out.append(c) } }
        return out
    }
    private func loadTiles() async {
        let index = library.index, tracks = library.tracks, loops = library.loops, covers = playlistCovers, count = library.playlists.count + library.smartPlaylists.count
        let made = await Task.detached(priority: .userInitiated) { LibraryTileContent.make(index: index, tracks: tracks, loops: loops, playlists: covers, playlistCount: count) }.value
        if !Task.isCancelled, made != tiles { tiles = made }
    }

    private var sectionTiles: some View {
        TileLayout {
            ForEach(library.settings.homeItems, id: \.self) { item in
                NavigationLink { destination(item) } label: { LibraryTileView(item: item, tile: library.settings.tile(item), content: tiles) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.\(item.rawValue)")
                    .layoutValue(key: TileLayout.Wide.self, value: library.settings.tile(item).wide)
            }
        }
        .padding(.horizontal, 16).padding(.top, 4)
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
        .padding(.horizontal, 16).padding(.top, 26).padding(.bottom, 10)
    }

    @ViewBuilder private func recentCell(_ r: RecentItem) -> some View {
        switch r.kind {
        case .album(let a):
            ZoomLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a) }.buttonStyle(.plain).contextMenu { AlbumMenu(album: a) }
                .accessibilityIdentifier("recent.\(a.title)")
        case .playlist(let p):
            ZoomLink { PlaylistDetailView(playlistId: p.id) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    PlaylistArtwork(playlist: p, corner: 8).zoomCover(8)
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("Playlist").font(.subheadline).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer(minLength: 0)
                        if p.favorite { Image(systemName: "heart.fill").font(.caption).foregroundStyle(Theme.accent).accessibilityLabel("Favourite") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { PlaylistMenu(playlist: p) }
        }
    }

    @ViewBuilder private func destination(_ item: HomeItem) -> some View {
        switch item {
        case .playlists: PlaylistsView()
        case .artists: ArtistsView()
        case .albums: AlbumsView()
        case .songs: SongsView()
        case .genres: GenresView()
        case .favorites: FavoritesView()
        case .savedLoops: SavedLoopsView(embedded: true)
        }
    }

    struct RecentItem: Identifiable {
        enum Kind { case album(AlbumSummary), playlist(Playlist) }
        let id: String, date: Date, kind: Kind
    }

    private struct RecentKey: Equatable { let generation: Int, playlists: [Playlist] }
    /// Newest albums and playlists (simplicity: just what is new).
    private var recent: [RecentItem] { keptRecent.value(RecentKey(generation: library.index.generation, playlists: library.playlists), findRecent) }
    private func findRecent() -> [RecentItem] {
        var items: [RecentItem] = library.index.albums.values.map { RecentItem(id: "a" + $0.id.raw, date: $0.addedAt, kind: .album($0)) }
        items += library.playlists.map { RecentItem(id: "p" + $0.id.uuidString, date: $0.createdAt, kind: .playlist($0)) }
        items.sort { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
        return Array(items.prefix(12))
    }
}

extension HomeItem {
    var title: String {
        switch self {
        case .playlists: return "Playlists"; case .artists: return "Artists"; case .albums: return "Albums"; case .songs: return "Songs"
        case .genres: return "Genres"; case .favorites: return "Favourites"; case .savedLoops: return "Saved Loops"
        }
    }
    var icon: String {
        switch self {
        case .playlists: return "music.note.list"; case .artists: return "music.mic"; case .albums: return "square.stack"; case .songs: return "music.note"
        case .genres: return "guitars"; case .favorites: return "heart"; case .savedLoops: return "infinity"
        }
    }
}

/// Play and Shuffle buttons above a song list.
struct ShuffleHeader: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var player: PlayerController
    @Environment(\.dynamicTypeSize) private var typeSize
    let tracks: [Track]
    var body: some View {
        if !tracks.isEmpty {
            PlayShuffleButtons(play: { player.play(tracks, startAt: 0, shuffle: false) },
                               shuffle: { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) })
                .listRowSeparator(.hidden)
        }
    }
}

/// "12 songs, 48 minutes" at the end of a playlist.
struct ListLength: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let tracks: [Track]
    var body: some View {
        Text(AlbumFacts.length(count: tracks.count, durationMs: tracks.reduce(0) { $0 + $1.durationMs }))
            .font(.footnote).foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
            .listRowSeparator(.hidden).accessibilityIdentifier("playlist.length")
    }
}

/// Play and Shuffle side by side, or stacked at accessibility text sizes so the labels stay whole.
struct PlayShuffleButtons: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    var tint: Color? = nil
    let play: () -> Void
    let shuffle: () -> Void
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Button(action: play) { Label("Play", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }
            Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }
        }
        .buttonStyle(.bordered)
        .tint(tint ?? themeObserver.palette.accent)
    }
}

struct GenresView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @ObservedObject private var model = GenreTilesModel.shared

    var body: some View {
        ScrollView { GenreTileGrid().padding(16) }
            .themedBackground()
            .navigationTitle("Genres")
            .overlay { if model.tiles.isEmpty && !library.tracks.contains(where: { TextKey.genre($0.genre) != nil }) { Text("No genres in the tags of your songs.").foregroundStyle(Theme.secondaryText) } }
    }
}

/// Songs of one album, artist, genre or smart playlist.
struct TrackListView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var player: PlayerController
    let title: String
    let tracks: [Track]
    /// How many songs and how long, below them.
    var showsLength = false
    @State private var editing: Track?
    @State private var info: Track?

    var body: some View {
        ThemedList {
            ShuffleHeader(tracks: tracks)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { player.play(tracks, startAt: i, shuffle: false) } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t }) }
            }
            if showsLength, !tracks.isEmpty { ListLength(tracks: tracks) }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .overlay { if tracks.isEmpty { Text("No songs").foregroundStyle(Theme.secondaryText) } }
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }
}

struct AlbumEditItem: Identifiable { let id: AlbumID }
