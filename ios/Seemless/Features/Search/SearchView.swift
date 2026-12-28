import SwiftUI
import SeemlessCore

/// Search. Opening it shows tiles to browse: the library's genres with covers from the library, and, with Online
/// Discovery on, Apple Music's charts and genres with their own covers; then a few albums picked at random. Typing searches the library index on a background task, a moment after the last
/// keystroke; a newer query cancels the one still running. Results are grouped and lazily drawn.
struct SearchView: View {
    @State private var identifying = false
    @ObservedObject var themeObserver = ThemeState.shared
    enum Scope: String, CaseIterable { case all = "All", songs = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists" }
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Binding var path: NavigationPath
    @State private var query = ""
    @State private var scope: Scope = .all
    @State private var favoritesOnly = false
    @State private var loopableOnly = false
    @State private var format: String?
    @State private var results = LibraryIndex.SearchResults()
    @State private var resultsQuery = ""
    @State private var searching = false
    @State private var landingSeed = UInt64.random(in: 1...UInt64.max / 2)

    @StateObject private var charts = CatalogueCharts()

    static let landingCount = 6

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    if trimmed.isEmpty && !anyFilter { landing } else { filters; resultsView }
                }
                .padding(.bottom, 24)
            }
            .themedBackground()
            // only a drag by the user hides the keyboard (an immediate dismissal also fired when focusing
            // the search field moved the content, so the keyboard closed again at once)
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, albums, artists, playlists")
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
                ToolbarItem(placement: .navigationBarTrailing) {
                    // while tiles are shown; results have the same choices above them
                    if trimmed.isEmpty && !anyFilter {
                        Menu {
                            Button { favoritesOnly = true } label: { Label("Favourites", systemImage: "heart") }
                            Button { loopableOnly = true } label: { Label("Has a Loop", systemImage: "infinity") }
                            Menu("Format") { ForEach(formats, id: \.self) { f in Button(f) { format = f } } }
                        } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                        .accessibilityLabel("Show Songs By").accessibilityIdentifier("search.filters")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { identifying = true } label: { Label("Identify Song", systemImage: "shazam.logo") }
                        .accessibilityIdentifier("search.identify")
                }
            }
            .sheet(isPresented: $identifying) { RecognitionView() }
            .onReceive(NotificationCenter.default.publisher(for: .seemlessOpenRecognition)) { _ in identifying = true }
            .task(id: SearchKey(query: trimmed, generation: library.index.generation)) { await runSearch() }
            .onAppear { if trimmed.isEmpty { landingSeed = UInt64.random(in: 1...UInt64.max / 2) } }
        }
    }

    private struct SearchKey: Equatable { let query: String; let generation: Int }
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var anyFilter: Bool { favoritesOnly || loopableOnly || format != nil }

    // MARK: landing

    @ViewBuilder private var landing: some View {
        let albums = library.index.randomAlbums(Self.landingCount, seed: landingSeed)
        if library.tracks.contains(where: { TextKey.genre($0.genre) != nil }) {
            header("Your Library")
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
            CatalogueSearchLink()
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

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Scope", selection: $scope) { ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    chip("Favourites", $favoritesOnly)
                    chip("Has a loop", $loopableOnly)
                    Menu {
                        Button("Any format") { format = nil }
                        ForEach(formats, id: \.self) { f in Button(f) { format = f } }
                    } label: { Pill(text: format ?? "Format", color: format == nil ? Theme.secondaryText : Theme.accent) }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private var formats: [String] { Array(Set(library.tracks.map(\.format))).sorted() }

    private func chip(_ label: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { Pill(text: label, color: on.wrappedValue ? Theme.accent : Theme.secondaryText) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }

    private func header(_ s: String, count: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(s).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            if let count, count > 0 { Text("\(count)").font(.subheadline).foregroundStyle(Theme.secondaryText) }
        }
        .padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 8)
    }

    // MARK: results

    /// Filters (favourites, has a loop, format) narrow the songs.
    private func passes(_ t: Track) -> Bool {
        (!favoritesOnly || t.favorite) && (format == nil || t.format == format)
            && (!loopableOnly || (!t.unloopable && (t.selectedLoopId != nil || library.analysis(for: t.id)?.result.candidates.isEmpty == false)))
    }

    private var songs: [Track] {
        if trimmed.isEmpty { return LibrarySorter.songs(library.tracks.filter(passes), SortPreference(key: .title, ascending: true)).prefix(200).map { $0 } }
        return library.index.tracks(results.songs).filter(passes)
    }

    private var playlists: [Playlist] {
        let q = TextKey.fold(trimmed)
        return q.isEmpty ? [] : library.playlists.filter { TextKey.fold($0.name).contains(q) }
    }

    @ViewBuilder private var resultsView: some View {
        let songs = self.songs
        let albums = trimmed.isEmpty ? [] : results.albums.compactMap { library.index.albums[$0] }
        let artists = trimmed.isEmpty ? [] : results.artists.compactMap { library.index.artists[$0] }
        let lists = playlists
        catalogueWay
        if searching && resultsQuery != trimmed && results.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(24)
        } else if songs.isEmpty && albums.isEmpty && artists.isEmpty && lists.isEmpty {
            Text(trimmed.isEmpty ? "No songs match these filters." : "No results for “\(trimmed)”.")
                .foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity).padding(24)
                .accessibilityIdentifier("search.noResults")
        }
        if scope == .all || scope == .artists, !artists.isEmpty {
            header("Artists", count: results.totalArtists)
            ForEach(artists.prefix(scope == .all ? 4 : 50)) { a in
                NavigationLink { ArtistPage(artistId: a.id) } label: {
                    HStack(spacing: 12) {
                        ArtworkImage(trackId: a.artworkTrackId, size: 44, corner: 22)
                        Text(a.name).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if scope == .all || scope == .albums, !albums.isEmpty {
            header("Albums", count: results.totalAlbums)
            AlbumGrid(albums: Array(albums.prefix(scope == .all ? 6 : 50))).padding(.horizontal, 16)
        }
        if scope == .all || scope == .songs, !songs.isEmpty {
            header("Songs", count: trimmed.isEmpty ? songs.count : results.totalSongs)
            ForEach(songs.prefix(scope == .all ? 10 : 200)) { t in
                Button { player.play(songs, startAt: songs.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t).padding(.horizontal, 16).padding(.vertical, 4) }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenu(track: t) }
            }
        }
        if scope == .all || scope == .playlists, !lists.isEmpty {
            header("Playlists")
            // the same columns as the albums above, so their covers have the same size
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                ForEach(lists) { p in
                    NavigationLink { PlaylistDetailView(playlistId: p.id) } label: { PlaylistCard(playlist: p) }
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
