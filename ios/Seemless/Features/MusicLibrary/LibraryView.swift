import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// The Library home, as on Android: the title, a "…" menu (Edit, Import, Find Loops), icon rows for
/// Playlists, Artists, Albums and Songs (editable), and what was added recently.
struct LibraryView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @State private var importing = false
    @State private var editing = false

    static let importTypes: [UTType] = [.audio, UTType("org.xiph.flac"), UTType("org.xiph.ogg-audio"), UTType(filenameExtension: "ogg"),
                                        UTType(filenameExtension: "flac"), UTType(filenameExtension: "oga")].compactMap { $0 }

    var body: some View {
        NavigationStack {
            Group {
                if library.tracks.isEmpty { emptyState } else { content }
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { editing = true } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                        Button { importing = true } label: { Label("Import Songs", systemImage: "square.and.arrow.down") }
                        Button { analysis.analyzeAll(library.tracks) } label: { Label("Find Loops in All Songs", systemImage: "wand.and.stars") }
                        if analysis.pendingCount > 0 {
                            Button(role: .destructive) { analysis.cancelAll() } label: { Label("Stop Finding Loops", systemImage: "stop") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                    .disabled(library.importing)
                }
            }
            .sheet(isPresented: $editing) { HomeEditor() }
            .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): library.importFiles(urls)
                case .failure(let e): library.importMessages.append(e.localizedDescription)
                }
            }
            .overlay(alignment: .top) {
                if library.importing { ProgressView("Importing…").padding(10).background(.thinMaterial, in: Capsule()).padding(.top, 8) }
                else if analysis.pendingCount > 0 {
                    Label("Finding loops: \(analysis.pendingCount) song\(analysis.pendingCount == 1 ? "" : "s") left", systemImage: "wand.and.stars")
                        .font(.footnote).padding(8).background(.thinMaterial, in: Capsule()).padding(.top, 8)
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
            Text("Import songs from Files. Seemless copies them into its own storage, so loops keep working even if the originals move.\nFLAC, WAV, AIFF, ALAC, AAC/M4A, MP3 and Ogg Vorbis are supported. Songs from Apple Music cannot be imported (they are protected).")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 32)
            Button { importing = true } label: { Label("Import Songs", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
        }
    }

    private var content: some View {
        List {
            Section {
                ForEach(library.settings.homeItems, id: \.self) { item in
                    NavigationLink { destination(item) } label: {
                        Label { Text(item.title).font(.title3) } icon: { Image(systemName: item.icon).foregroundStyle(Theme.accent) }
                            .padding(.vertical, 4)
                    }
                }
            }
            if !recent.isEmpty {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 16) {
                        ForEach(recent) { r in
                            NavigationLink { r.destination } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    ArtworkView(image: r.image, size: 150, corner: 10)
                                    Text(r.title).font(.subheadline).lineLimit(1)
                                    Text(r.subtitle).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                                }
                                .frame(width: 150, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                } header: { Text("Recently Added").font(.title2.weight(.bold)).foregroundStyle(.primary).textCase(nil) }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder private func destination(_ item: HomeItem) -> some View {
        switch item {
        case .playlists: PlaylistsView()
        case .artists: ArtistsView()
        case .albums: AlbumsView()
        case .songs: SongsView()
        case .genres: GenresView()
        case .favorites: TrackListView(title: "Favourites", tracks: library.tracks.filter(\.favorite))
        case .savedLoops: SavedLoopsView(embedded: true)
        case .recap: RecapView(embedded: true)
        case .achievements: AchievementsView()
        }
    }

    struct RecentItem: Identifiable {
        let id: String, title: String, subtitle: String, image: UIImage?, date: Date
        let destination: AnyView
    }

    /// Newest albums and playlists (simplicity: just what is new).
    private var recent: [RecentItem] {
        let albums: [RecentItem] = Dictionary(grouping: library.tracks) { $0.displayAlbum + "\u{1}" + ($0.albumArtist ?? $0.displayArtist) }.map { _, ts in
            let sorted = ts.sorted { ($0.discNumber ?? 0, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 0, $1.trackNumber ?? 0, $1.title) }
            let first = sorted[0]
            return RecentItem(id: "a" + first.displayAlbum + (first.albumArtist ?? first.displayArtist), title: first.displayAlbum, subtitle: first.albumArtist ?? first.displayArtist,
                              image: sorted.lazy.compactMap { library.artwork(for: $0) }.first, date: ts.map(\.addedAt).max()!,
                              destination: AnyView(TrackListView(title: first.displayAlbum, tracks: sorted)))
        }
        let playlists: [RecentItem] = library.playlists.map { p in
            let ts = library.tracks(of: p)
            return RecentItem(id: "p" + p.id.uuidString, title: p.name, subtitle: "Playlist", image: ts.lazy.compactMap { library.artwork(for: $0) }.first,
                              date: p.createdAt, destination: AnyView(PlaylistDetailView(playlistId: p.id)))
        }
        return Array((albums + playlists).sorted { $0.date > $1.date }.prefix(12))
    }
}

extension HomeItem {
    var title: String {
        switch self {
        case .playlists: return "Playlists"; case .artists: return "Artists"; case .albums: return "Albums"; case .songs: return "Songs"
        case .genres: return "Genres"; case .favorites: return "Favourites"; case .savedLoops: return "Saved Loops"
        case .recap: return "Listening Recap"; case .achievements: return "Achievements"
        }
    }
    var icon: String {
        switch self {
        case .playlists: return "music.note.list"; case .artists: return "music.mic"; case .albums: return "square.stack"; case .songs: return "music.note"
        case .genres: return "guitars"; case .favorites: return "heart"; case .savedLoops: return "infinity"
        case .recap: return "chart.bar"; case .achievements: return "rosette"
        }
    }
}

/// "…" → Edit: which shortcuts the Library shows, and in what order.
struct HomeEditor: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Shown") {
                    ForEach(library.settings.homeItems, id: \.self) { item in Label(item.title, systemImage: item.icon) }
                        .onMove { library.settings.homeItems.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { library.settings.homeItems.remove(atOffsets: $0) }
                }
                Section("More") {
                    ForEach(HomeItem.allCases.filter { !library.settings.homeItems.contains($0) }, id: \.self) { item in
                        Button { library.settings.homeItems.append(item) } label: { Label(item.title, systemImage: item.icon) }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Library")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// All songs, sortable, searchable.
struct SongsView: View {
    enum Sort: String, CaseIterable { case title = "Title", artist = "Artist", album = "Album", added = "Recently Added", duration = "Duration", plays = "Most Played" }
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @State private var sort: Sort = .title
    @State private var query = ""
    @State private var pendingDelete: Track?
    @State private var editing: Track?
    @State private var info: Track?

    var body: some View {
        let list = songs
        List {
            ShuffleHeader(tracks: list)
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                Button { player.play(list, startAt: i, shuffle: false) } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .swipeActions { Button(role: .destructive) { pendingDelete = t } label: { Label("Remove", systemImage: "trash") } }
                    .swipeActions(edge: .leading) { Button { player.playNext([t.id]) } label: { Label("Play Next", systemImage: "text.insert") }.tint(Theme.accent) }
                    .contextMenu {
                        TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t })
                        Button { analysis.analyze(t, force: true) } label: { Label("Find Loops Again", systemImage: "wand.and.stars") }
                        Button(role: .destructive) { pendingDelete = t } label: { Label("Remove from Seemless", systemImage: "trash") }
                    }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Songs")
        .searchable(text: $query, prompt: "Songs, artists, albums")
        .toolbar {
            Menu { Picker("Sort by", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) } } } label: { Image(systemName: "arrow.up.arrow.down") }
                .accessibilityLabel("Sort songs")
        }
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

    private var songs: [Track] {
        let q = TextKey.fold(query)
        let l = q.isEmpty ? library.tracks : library.tracks.filter { TextKey.fold("\($0.title) \($0.artist ?? "") \($0.album ?? "")").contains(q) }
        switch sort {
        case .title: return l.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: return l.sorted { ($0.displayArtist, $0.displayAlbum, $0.trackNumber ?? 0) < ($1.displayArtist, $1.displayAlbum, $1.trackNumber ?? 0) }
        case .album: return l.sorted { ($0.displayAlbum, $0.discNumber ?? 0, $0.trackNumber ?? 0) < ($1.displayAlbum, $1.discNumber ?? 0, $1.trackNumber ?? 0) }
        case .added: return l.sorted { $0.addedAt > $1.addedAt }
        case .duration: return l.sorted { $0.durationMs > $1.durationMs }
        case .plays: return l.sorted { $0.playCount > $1.playCount }
        }
    }
}

/// Play and Shuffle buttons above a song list.
struct ShuffleHeader: View {
    @EnvironmentObject var player: PlayerController
    let tracks: [Track]
    var body: some View {
        if !tracks.isEmpty {
            HStack(spacing: 12) {
                Button { player.play(tracks, startAt: 0, shuffle: false) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                Button { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.bordered)
            .listRowSeparator(.hidden)
        }
    }
}

struct TrackGroup: Identifiable {
    let name: String
    let artist: String
    let tracks: [Track]
    var id: String { name + "\u{1}" + artist }
}

struct AlbumsView: View {
    @EnvironmentObject var library: LibraryModel
    @State private var query = ""
    var body: some View {
        let albums = Dictionary(grouping: library.tracks) { $0.displayAlbum + "\u{1}" + ($0.albumArtist ?? $0.displayArtist) }
            .map { _, ts in TrackGroup(name: ts[0].displayAlbum, artist: ts[0].albumArtist ?? ts[0].displayArtist,
                                       tracks: ts.sorted { ($0.discNumber ?? 0, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 0, $1.trackNumber ?? 0, $1.title) }) }
            .filter { query.isEmpty || TextKey.fold($0.name + " " + $0.artist).contains(TextKey.fold(query)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 16) {
                ForEach(albums) { a in
                    NavigationLink { TrackListView(title: a.name, tracks: a.tracks) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ArtworkView(image: a.tracks.lazy.compactMap { library.artwork(for: $0) }.first, size: 150, corner: 10)
                            Text(a.name).font(.subheadline).lineLimit(1)
                            Text(a.artist).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        .frame(width: 150, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .navigationTitle("Albums")
        .searchable(text: $query)
    }
}

struct ArtistsView: View {
    @EnvironmentObject var library: LibraryModel
    @State private var query = ""
    var body: some View {
        let artists = Dictionary(grouping: library.tracks) { TextKey.artist($0.albumArtist ?? $0.artist) ?? "?" }
            .map { _, ts in TrackGroup(name: ts[0].albumArtist ?? ts[0].displayArtist, artist: "", tracks: ts.sorted { ($0.displayAlbum, $0.trackNumber ?? 0) < ($1.displayAlbum, $1.trackNumber ?? 0) }) }
            .filter { query.isEmpty || TextKey.fold($0.name).contains(TextKey.fold(query)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        List(artists) { a in
            NavigationLink { TrackListView(title: a.name, tracks: a.tracks) } label: {
                HStack(spacing: 12) {
                    ArtworkView(image: a.tracks.lazy.compactMap { library.artwork(for: $0) }.first, size: 44, corner: 22)
                    Text(a.name)
                    Spacer()
                    Text("\(a.tracks.count)").foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Artists")
        .searchable(text: $query)
    }
}

struct GenresView: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        let genres = Dictionary(grouping: library.tracks.filter { TextKey.genre($0.genre) != nil }) { TextKey.genre($0.genre)! }
            .map { _, ts in TrackGroup(name: ts[0].genre ?? "", artist: "", tracks: ts.sorted { $0.title < $1.title }) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        List(genres) { g in
            NavigationLink { TrackListView(title: g.name, tracks: g.tracks) } label: {
                HStack { Text(g.name); Spacer(); Text("\(g.tracks.count)").foregroundStyle(Theme.secondaryText) }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Genres")
        .overlay { if genres.isEmpty { Text("No genres in the tags of your songs.").foregroundStyle(Theme.secondaryText) } }
    }
}

/// Songs of one album, artist, genre or smart playlist.
struct TrackListView: View {
    @EnvironmentObject var player: PlayerController
    let title: String
    let tracks: [Track]
    @State private var editing: Track?
    @State private var info: Track?

    var body: some View {
        List {
            ShuffleHeader(tracks: tracks)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { player.play(tracks, startAt: i, shuffle: false) } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info = t }) }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .overlay { if tracks.isEmpty { Text("No songs").foregroundStyle(Theme.secondaryText) } }
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }
}
