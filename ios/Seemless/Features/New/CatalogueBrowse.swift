import SwiftUI
import SeemlessCore

extension SongEntry {
    /// A song of the catalogue; `owned` when it is in the library, where it plays instead.
    init(_ s: CatalogueItem, owned: UUID?, rank: Int? = nil) {
        self.init(id: s.id, title: s.name, subtitle: [rank.map { "\($0)" }, s.artist, s.album?.replacingOccurrences(of: " - Single", with: "")].compactMap { $0 }.joined(separator: " · "),
                  durationMs: s.durationMs, local: owned, item: s)
    }
}

/// The charts in New, each song and album with its Download button.
struct ChartShelves: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var news: NewMusicService
    @ObservedObject var charts: CatalogueCharts
    let open: (CatalogueItem) -> Void

    var body: some View {
        if !charts.songs.isEmpty {
            let all = Self.entries(charts.songs, news.owned)
            HomeSectionTitle(title: "Top Songs", subtitle: "Most played on Apple Music") { CatalogueSongList(title: "Top Songs", entries: all) }
            RowColumns(items: Array(all.prefix(16))) { e in SongEntryRow(entry: e, play: { player.play([$0], startAt: 0, shuffle: false) }, open: open) }
        }
        if !charts.albums.isEmpty {
            HomeSectionTitle(title: "Top Albums", subtitle: "Most played on Apple Music")
            ReleaseShelf(items: charts.albums.map { ($0, false) })
        }
        if charts.loading && charts.songs.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(24) }
        if let p = charts.problem {
            VStack(spacing: 8) {
                Text(p).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                Button("Try Again") { Task { await charts.load(force: true) } }
            }
            .frame(maxWidth: .infinity).padding(24)
        }
    }
    static func entries(_ l: [CatalogueItem], _ owned: OwnedCatalogue) -> [SongEntry] { l.enumerated().map { SongEntry($1, owned: owned.song($1), rank: $0 + 1) } }
}

struct CatalogueSongList: View {
    @EnvironmentObject var player: PlayerController
    let title: String
    let entries: [SongEntry]
    @State private var shown: CatalogueItem?
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(entries) { e in
                    SongEntryRow(entry: e, play: { player.play([$0], startAt: 0, shuffle: false) }, open: { shown = $0 })
                    Divider().padding(.leading, 62)
                }
            }
            .padding(.horizontal, 16)
        }
        .themedBackground()
        .navigationTitle(title)
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
    }
}

/// The way from New into the whole catalogue.
struct CatalogueSearchLink: View {
    @ObservedObject var themeObserver = ThemeState.shared
    var body: some View {
        NavigationLink { CatalogueSearchView() } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Songs, Albums and Artists on Apple Music").lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .accessibilityLabel("Search Apple Music")
        .accessibilityIdentifier("new.search")
    }
}

/// Searches Apple's catalogue. Every result opens its page or details, and can be downloaded from here.
struct CatalogueSearchView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var news: NewMusicService
    @StateObject private var search = CatalogueSearch()
    @State private var term: String
    @State private var kind = CatalogueItem.Kind.track
    @State private var shown: CatalogueItem?
    init(term: String = "") { _term = State(initialValue: term) }
    private var links: [AppleMusicLink] { AppleMusicLink.all(in: term) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                AppleMusicLinkRows(links: links)
                Picker("Show", selection: $kind) {
                    Text("Songs").tag(CatalogueItem.Kind.track); Text("Albums").tag(CatalogueItem.Kind.album); Text("Artists").tag(CatalogueItem.Kind.artist)
                }
                .pickerStyle(.segmented).padding(.vertical, 8)
                .accessibilityIdentifier("catalogue.kind")
                if search.loading { ProgressView().frame(maxWidth: .infinity).padding(16) }
                if let p = search.problem {
                    VStack(spacing: 8) {
                        Text(p).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        Button("Try Again") { search.run(term, kind) }
                    }
                    .frame(maxWidth: .infinity).padding(24)
                } else if search.items.isEmpty, !search.loading {
                    NewNote(text: search.answered.isEmpty ? "Search for a song, an album or an artist." : "Nothing was found for “\(search.answered)”.")
                }
                ForEach(search.items) { i in
                    row(i)
                    Divider().padding(.leading, 62)
                }
                if search.mayHaveMore, !search.loading {
                    Button("Show More Results") { search.run(term, kind, full: true) }
                        .frame(maxWidth: .infinity, minHeight: 44).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 16)
        }
        .themedBackground()
        .navigationTitle("Apple Music")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, Albums, Artists")
        .autocorrectionDisabled()
        .onSubmit(of: .search) { search.run(term, kind) }
        .onChange(of: term) { t in search.run(AppleMusicLink.all(in: t).isEmpty ? t : "", kind, pause: true) }
        .onAppear { if search.answered.isEmpty, links.isEmpty { search.run(term, kind) } }
        .onChange(of: kind) { k in search.run(term, k) }
        .onDisappear { search.cancel() }
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
    }

    @ViewBuilder private func row(_ i: CatalogueItem) -> some View {
        switch i.kind {
        case .track: SongEntryRow(entry: SongEntry(i, owned: news.owned.song(i)), play: { player.play([$0], startAt: 0, shuffle: false) }, open: { shown = $0 })
        case .album:
            HStack(spacing: 6) {
                NavigationLink { ReleaseView(release: i) } label: {
                    HStack(spacing: 12) {
                        RemoteArtwork(url: i.artwork(pixels: 200), size: 56, corner: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.name).lineLimit(1)
                            Text(i.artist ?? "").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                            Text([i.releaseFormat, i.released].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
                .contextMenu { CatalogueMenu(item: i) }
                DownloadButton(what: i.name) { DownloadRequest(i) }
            }
            .padding(.vertical, 6)
        case .artist:
            HStack(spacing: 6) {
                ArtistLink(artist: OnlineArtist(name: i.name, catalogueId: i.artistId)) {
                    HStack(spacing: 12) {
                        // a picture for each result would take a request each; it is on the artist's page
                        Image(systemName: "music.mic").font(.title3).foregroundStyle(Theme.accent).frame(width: 50, height: 50).background(Circle().fill(Theme.card))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.name).lineLimit(1)
                            if let g = i.genre { Text(g).font(.subheadline).foregroundStyle(Theme.secondaryText) }
                        }
                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                }
                DownloadButton(what: i.name) { DownloadRequest(i) }
            }
            .padding(.vertical, 6)
        }
    }
}

/// One row for every link that was pasted.
struct AppleMusicLinkRows: View {
    let links: [AppleMusicLink]
    var body: some View { ForEach(Array(links.enumerated()), id: \.offset) { _, l in AppleMusicLinkRow(link: l) } }
}

/// Opens what a pasted Apple Music link points to.
struct AppleMusicLinkRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let link: AppleMusicLink
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "link").foregroundStyle(Theme.accent)
                    Text(name).foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    if loading { ProgressView() } else { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText) }
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(loading).accessibilityIdentifier("appleMusicLink.open")
            if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.secondaryText) }
        }
    }

    private var name: String {
        switch link.target { case .artist: return "Open This Artist"; case .album: return "Open This Album"; case .song: return "Open This Song’s Album" }
    }

    private func open() {
        loading = true; problem = nil
        Task { @MainActor in
            defer { loading = false }
            let c = DownloadServices.shared.catalogue
            do {
                var page: PageRoute?
                switch link.target {
                case .artist(let id): page = try await c.artists.artist(id).map { .catalogue(OnlineArtist(name: $0.name, catalogueId: id)) }
                case .album(let id): page = try await c.albums.songs(id).first?.releaseOfSong.map { .release($0) }
                case .song(let id, let album):
                    var s = try await c.tracks.tracks(ids: [id]).first
                    if s == nil, let album { s = try await c.albums.songs(album).first }
                    page = s?.releaseOfSong.map { .release($0) }
                }
                if let page { library.pendingPage = page } else { problem = "Apple Music does not list this in your country." }
            } catch { problem = "The link could not be opened. \(error.localizedDescription)" }
        }
    }
}

/// What the charts hold of one genre.
struct CatalogueGenreView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var news: NewMusicService
    let tile: CatalogueGenreTiles.Tile
    @State private var shown: CatalogueItem?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !tile.albums.isEmpty {
                    HomeSectionTitle(title: "Top Albums", subtitle: "Most played on Apple Music")
                    ReleaseShelf(items: tile.albums.map { ($0, false) })
                }
                if !tile.songs.isEmpty {
                    HomeSectionTitle(title: "Top Songs", subtitle: "Most played on Apple Music")
                    ForEach(tile.songs) { s in
                        SongEntryRow(entry: SongEntry(s, owned: news.owned.song(s)), play: { player.play([$0], startAt: 0, shuffle: false) }, open: { shown = $0 }).padding(.horizontal, 16)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(tile.name)
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
    }
}

/// The part of the Search page that shows Apple Music: its charts and their genres, with their own covers.
struct CatalogueTileGrid: View {
    @EnvironmentObject var news: NewMusicService
    @ObservedObject var charts: CatalogueCharts
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            if let s = charts.songs.first {
                NavigationLink { CatalogueSongList(title: "Top Songs", entries: ChartShelves.entries(charts.songs, news.owned)) } label: { tile("Top Songs", s) }
            }
            if let a = charts.albums.first {
                NavigationLink { CatalogueAlbumList(title: "Top Albums", albums: charts.albums) } label: { tile("Top Albums", a) }
            }
            ForEach(charts.genres) { g in NavigationLink { CatalogueGenreView(tile: g) } label: { tile(g.name, g.artworkItem) } }
        }
        .buttonStyle(.plain)
    }
    private func tile(_ name: String, _ i: CatalogueItem) -> some View {
        PictureTile(title: name, look: "apple|" + name, hasPicture: i.artworkURL != nil) { RemoteBackdrop(url: i.artwork(pixels: 600)) }
            .accessibilityElement(children: .ignore).accessibilityLabel("\(name), on Apple Music").accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("catalogueTile.\(name)")
    }
}

struct CatalogueAlbumList: View {
    let title: String
    let albums: [CatalogueItem]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(albums) { a in NavigationLink { ReleaseView(release: a) } label: { ReleaseCell(item: a, size: 150) }.buttonStyle(.plain).contextMenu { CatalogueMenu(item: a) } }
            }
            .padding(16)
        }
        .themedBackground()
        .navigationTitle(title)
    }
}
