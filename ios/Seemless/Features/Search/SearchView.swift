import SwiftUI
import SeemlessCore

/// Search. Opening it shows tiles to browse: the library's genres with covers from the library, and, with Online
/// Discovery on, Apple Music's charts and genres with their own covers; then a few albums picked at random. Typing in the
/// bar at the bottom (`SearchBar`) searches the library index on a background task, a moment after the last
/// keystroke; a newer query cancels the one still running. Results are grouped and lazily drawn.
struct SearchView: View {
    @State private var identifying = false
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Binding var path: NavigationPath
    @ObservedObject private var state = SearchState.shared
    /// Groups of results shown whole.
    @State private var whole: Set<String> = []
    @State private var results = LibraryIndex.SearchResults()
    @State private var resultsQuery = ""
    @State private var searching = false
    @State private var landingSeed = UInt64.random(in: 1...UInt64.max / 2)

    @StateObject private var charts = CatalogueCharts()

    static let landingCount = 6
    private struct Landing: Equatable { let generation: Int, seed: UInt64 }
    @State private var keptAlbums = Kept<Landing, [AlbumSummary]>()
    @State private var keptGenres = Kept<Int, Bool>()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    if trimmed.isEmpty { landing } else { resultsView }
                }
                .padding(.top, 4).padding(.bottom, 24)
                .sectionMove(trimmed.isEmpty)
            }
            .themedBackground()
            // only a drag by the user hides the keyboard (an immediate dismissal also fired when focusing
            // the search field moved the content, so the keyboard closed again at once)
            .scrollDismissesKeyboard(.interactively)
            .pageDestinations()
            .accountDestinations()
            .navigationTitle("Search")
            .homeTitleBesideAvatar()
            .task(id: library.settings.onlineDiscovery) { if library.settings.onlineDiscovery { await charts.load() } }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink(value: HomeRoute.account) { ProfileAvatar(size: 34) }
                        .accessibilityLabel("Account").accessibilityIdentifier("search.account")
                }
            }
            .sheet(isPresented: $identifying) { RecognitionView() }
            .onReceive(NotificationCenter.default.publisher(for: .seemlessOpenRecognition)) { _ in identifying = true }
            .task(id: SearchKey(query: trimmed, generation: library.index.generation)) { await runSearch() }
            .onChange(of: trimmed) { _ in whole = [] }
            .onAppear { if trimmed.isEmpty { landingSeed = UInt64.random(in: 1...UInt64.max / 2) } }
        }
    }

    private struct SearchKey: Equatable { let query: String; let generation: Int }
    private var trimmed: String { state.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: landing

    @ViewBuilder private var landing: some View {
        let albums = keptAlbums.value(Landing(generation: library.index.generation, seed: landingSeed)) { library.index.randomAlbums(Self.landingCount, seed: landingSeed) }
        if keptGenres.value(library.tracksVersion, { library.tracks.contains { TextKey.genre($0.genre) != nil } }) {
            GenreTileGrid(limit: 12).padding(.horizontal, 16)
        } else if albums.isEmpty {
            Text("Import songs to search them here.").foregroundStyle(Theme.secondaryText).padding(16)
        }
        appleMusic
        if !albums.isEmpty {
            header("Discover Your Albums")
            AlbumGrid(albums: albums).padding(.horizontal, 16)
                .accessibilityIdentifier("search.landing")
        }
    }

    /// Only catalogue covers here, and only once the user allowed asking for them.
    @ViewBuilder private var appleMusic: some View {
        header("Apple Music")
        if library.settings.onlineDiscovery {
            CatalogueTileGrid(charts: charts).padding(.horizontal, 16)
            if charts.loading && charts.songs.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(24) }
            if let p = charts.problem {
                VStack(spacing: 8) {
                    Text(p).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await charts.load(force: true) } }
                }
                .frame(maxWidth: .infinity).padding(16)
            }
        } else {
            NavigationLink { ScrollView { DiscoveryPermission() }.themedBackground() } label: {
                Label("Browse Apple Music Here…", systemImage: "sparkles").foregroundStyle(Theme.accent).padding(.horizontal, 16).frame(minHeight: 44)
            }
            .buttonStyle(.plain).accessibilityIdentifier("search.enableDiscovery")
        }
    }

    /// From a search in the library to the same search in the catalogue, or to what a pasted link points to.
    @ViewBuilder private var catalogueWay: some View {
        if library.settings.onlineDiscovery, !trimmed.isEmpty {
            let links = AppleMusicLink.all(in: trimmed)
            if !links.isEmpty { AppleMusicLinkRows(links: links).padding(.horizontal, 16).padding(.top, 8) }
            else {
                NavigationLink { CatalogueSearchView(term: trimmed) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
                        Text("Search Apple Music for “\(trimmed)”").foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.top, 8).accessibilityIdentifier("search.appleMusic")
            }
        }
    }

    /// `all`: the group is longer than what is shown of it.
    private func header(_ s: String, count: Int? = nil, all: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(s).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            if let count, count > 0 { Text("\(count)").font(.subheadline).foregroundStyle(Theme.secondaryText) }
            Spacer(minLength: 0)
            if let all, !whole.contains(all) {
                Button("Show All") { whole.insert(all) }.font(.subheadline).foregroundStyle(Theme.accent).accessibilityIdentifier("search.all.\(all)")
            }
        }
        .padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 8)
    }

    // MARK: results

    private var songs: [Track] { library.index.tracks(results.songs) }

    private var playlists: [Playlist] {
        let q = TextKey.fold(trimmed)
        return q.isEmpty ? [] : library.playlists.filter { TextKey.fold($0.name).contains(q) }
    }

    @ViewBuilder private var resultsView: some View {
        let songs = self.songs
        let albums = results.albums.compactMap { library.index.albums[$0] }
        let artists = results.artists.compactMap { library.index.artists[$0] }
        let lists = playlists
        catalogueWay
        if searching && resultsQuery != trimmed && results.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(24)
        } else if songs.isEmpty && albums.isEmpty && artists.isEmpty && lists.isEmpty {
            Text("No results for “\(trimmed)”.")
                .foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity).padding(24)
                .accessibilityIdentifier("search.noResults")
        }
        if !artists.isEmpty {
            header("Artists", count: results.totalArtists, all: artists.count > 4 ? "artists" : nil)
            ForEach(artists.prefix(whole.contains("artists") ? 50 : 4)) { a in
                ZoomLink { ArtistPage(artistId: a.id) } label: {
                    HStack(spacing: 12) {
                        ArtworkImage(trackId: a.artworkTrackId, size: 44, corner: 22).zoomCover(22)
                        Text(a.name).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if !albums.isEmpty {
            header("Albums", count: results.totalAlbums, all: albums.count > 6 ? "albums" : nil)
            AlbumGrid(albums: Array(albums.prefix(whole.contains("albums") ? 50 : 6))).padding(.horizontal, 16)
        }
        if !songs.isEmpty {
            header("Songs", count: results.totalSongs, all: songs.count > 10 ? "songs" : nil)
            ForEach(songs.prefix(whole.contains("songs") ? 200 : 10)) { t in
                Button { player.play(songs, startAt: songs.firstIndex { $0.id == t.id } ?? 0, shuffle: false) } label: { TrackRow(track: t).padding(.horizontal, 16).padding(.vertical, 4) }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenu(track: t) }
            }
        }
        if !lists.isEmpty {
            header("Playlists")
            // the same columns as the albums above, so their covers have the same size
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                ForEach(lists) { p in
                    ZoomLink { PlaylistDetailView(playlistId: p.id) } label: { PlaylistCard(playlist: p) }
                        .buttonStyle(.plain)
                        .contextMenu { PlaylistMenu(playlist: p) }
                        .accessibilityIdentifier("search.playlist.\(p.name)")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    /// Waits briefly for typing to pause, then searches off the main thread. SwiftUI cancels this task
    /// when the query changes, and the search checks for that between categories.
    private func runSearch() async {
        let q = trimmed
        guard !q.isEmpty else { results = .init(); resultsQuery = ""; searching = false; return }
        searching = true
        try? await Task.sleep(nanoseconds: 220_000_000)
        guard !Task.isCancelled else { return }
        let index = library.index
        let task = Task.detached(priority: .userInitiated) { index.search(q, limit: 200, isCancelled: { Task.isCancelled }) }
        let r = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        results = r; resultsQuery = q; searching = false
    }
}
