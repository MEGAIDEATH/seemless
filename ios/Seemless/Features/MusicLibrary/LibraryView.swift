import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

/// The Library home, as on Android: the title, a "…" menu (Edit, Import, Find Loops), icon rows for
/// Playlists, Artists, Albums and Songs (editable), and what was added recently.
struct LibraryView: View {
    @EnvironmentObject var mixes: MixService
    @ObservedObject var themeObserver = ThemeState.shared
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

    /// A scrolling page (not a List): each tile is its own control, so a tap opens exactly the album
    /// that was tapped. (Several links inside one List row all fire the first one — the old bug.)
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(library.settings.homeItems, id: \.self) { item in
                    NavigationLink { destination(item) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 30)
                            Text(item.title).font(.title3).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                        }
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.\(item.rawValue)")
                    Divider().padding(.leading, 44)
                }
                .padding(.horizontal, 16)
                if mixes.preferences.enabled && !mixes.feed.mixes.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("For You").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        NavigationLink("See All") { ForYouView() }.font(.subheadline).accessibilityIdentifier("home.forYou")
                    }
                    .padding(.horizontal, 16).padding(.top, 26).padding(.bottom, 10)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(mixes.feed.mixes.prefix(8)) { m in
                                NavigationLink { MixDetailView(mixId: m.id) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        MixArtwork(trackIds: m.trackIds, size: 150)
                                        Text(m.title).font(.subheadline.weight(.medium)).lineLimit(2).frame(width: 150, alignment: .leading)
                                    }
                                }
                                .buttonStyle(.plain)
                                .contextMenu { MixMenu(mix: m) }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                if let habit = habitSection {
                    sectionTitle(habit.title, subtitle: habit.subtitle)
                    trackShelf(habit.tracks)
                }
                let played = recentlyPlayedAlbums
                if !played.isEmpty {
                    sectionTitle("Recently Played", subtitle: nil)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(played) { a in
                                NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a).frame(width: 150) }.buttonStyle(.plain).contextMenu { AlbumMenu(album: a) }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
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
        .background(Theme.background)
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
        .padding(.horizontal, 16).padding(.top, 26).padding(.bottom, 10)
    }

    private func trackShelf(_ tracks: [Track]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(tracks) { t in
                    Button { player.play(tracks, startAt: tracks.firstIndex(of: t) ?? 0, shuffle: false) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ArtworkImage(trackId: t.id, size: 120, corner: 8)
                            Text(t.title).font(.caption).lineLimit(1).frame(width: 120, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func recentCell(_ r: RecentItem) -> some View {
        switch r.kind {
        case .album(let a):
            NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a) }.buttonStyle(.plain).contextMenu { AlbumMenu(album: a) }
                .accessibilityIdentifier("recent.\(a.title)")
        case .playlist(let p):
            NavigationLink { PlaylistDetailView(playlistId: p.id) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    ArtworkImage(trackId: library.tracks(of: p).first { $0.hasArtwork }?.id, corner: 8)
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
        case .favorites: TrackListView(title: "Favourites", tracks: LibrarySorter.songs(library.tracks.filter(\.favorite), SortPreference(key: .dateFavorited, ascending: false)))
        case .savedLoops: SavedLoopsView(embedded: true)
        case .recap: RecapView(embedded: true)
        case .achievements: AchievementsView()
        }
    }

    /// "Your Morning Music" etc.: what this time of day usually sounds like (once there is enough history).
    private var habitSection: (title: String, subtitle: String, tracks: [Track])? {
        let _ = library.historyVersion
        let entries = library.history.records.compactMap { r in r.localTrackId.map { HistoryEntry(trackId: $0, timestamp: r.startedAt, offsetSeconds: r.utcOffsetSeconds, listenedMs: r.listenedMs, completed: r.completed, skipped: r.skipped) } }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard case .ready(let sections) = ListeningPatternAnalyzer().analyze(entries, now: now) else { return nil }
        let part = "part:" + DayPart.of(hour: Calendar.current.component(.hour, from: Date())).rawValue
        guard let s = sections.first(where: { $0.key == part }) else { return nil }
        let tracks = s.trackIds.compactMap { library.track($0) }
        return tracks.count >= 3 ? (s.title, s.subtitle, tracks) : nil
    }

    struct RecentItem: Identifiable {
        enum Kind { case album(AlbumSummary), playlist(Playlist) }
        let id: String, date: Date, kind: Kind
    }

    /// Newest albums and playlists (simplicity: just what is new).
    private var recent: [RecentItem] {
        var items: [RecentItem] = library.index.albums.values.map { RecentItem(id: "a" + $0.id.raw, date: $0.addedAt, kind: .album($0)) }
        items += library.playlists.map { RecentItem(id: "p" + $0.id.uuidString, date: $0.createdAt, kind: .playlist($0)) }
        items.sort { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
        return Array(items.prefix(12))
    }

    /// Albums by when one of their songs was last played (real play dates only).
    private var recentlyPlayedAlbums: [AlbumSummary] {
        let played = library.index.albums.values.filter { $0.lastPlayedAt != nil }
        return Array(played.sorted { $0.lastPlayedAt! > $1.lastPlayedAt! }.prefix(10))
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
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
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

struct TrackGroup: Identifiable {
    let name: String
    let artist: String
    let tracks: [Track]
    var id: String { name + "\u{1}" + artist }
}

struct GenresView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel

    private var genres: [TrackGroup] {
        var grouped: [String: [Track]] = [:]
        for t in library.tracks { if let k = TextKey.genre(t.genre) { grouped[k, default: []].append(t) } }
        return grouped.values.map { ts in TrackGroup(name: ts[0].genre ?? "", artist: "", tracks: ts.sorted { $0.title < $1.title }) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let list = genres
        List(list) { g in
            NavigationLink { TrackListView(title: g.name, tracks: g.tracks) } label: {
                HStack { Text(g.name); Spacer(); Text("\(g.tracks.count)").foregroundStyle(Theme.secondaryText) }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Genres")
        .overlay { if list.isEmpty { Text("No genres in the tags of your songs.").foregroundStyle(Theme.secondaryText) } }
    }
}

/// Songs of one album, artist, genre or smart playlist.
struct TrackListView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var player: PlayerController
    let title: String
    let tracks: [Track]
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
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .overlay { if tracks.isEmpty { Text("No songs").foregroundStyle(Theme.secondaryText) } }
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info) { TrackInfoView(trackId: $0.id) }
    }
}

struct AlbumEditItem: Identifiable { let id: AlbumID }
