import SwiftUI
import SeemlessCore

/// New: Apple Music's catalogue to search and browse, music the user does not have yet (Discover), and what the artists they follow have released
/// (Following). Looked up in Apple's catalogue, with artist names only. Songs of the library play here;
/// everything else opens its page, where it can be downloaded or found in Apple Music.
struct NewView: View {
    enum Page: String, CaseIterable { case discover = "Discover", following = "Following" }
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var service: NewMusicService
    @Environment(\.scenePhase) private var scene
    @Binding var path: NavigationPath
    @AppStorage("new.page") private var page = Page.discover
    @State private var shown: CatalogueItem?
    @StateObject private var charts = CatalogueCharts()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Picker("Show", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
                        .accessibilityIdentifier("new.page")
                    switch page {
                    case .discover: discover
                    case .following: FollowingView(shown: $shown)
                    }
                }
                .padding(.bottom, 24)
            }
            .refreshable { service.refresh(force: true); if page == .discover, library.settings.onlineDiscovery { await charts.load(force: true) } }
            .task(id: "\(page.rawValue)\(library.settings.onlineDiscovery)") { if page == .discover, library.settings.onlineDiscovery { await charts.load() } }
            .themedBackground()
            .pageDestinations()
            .navigationTitle("New")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { DownloadsLink() }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink { FollowedArtistsView() } label: { Image(systemName: "star.circle") }
                        .accessibilityLabel("Followed Artists")
                }
            }
            .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        }
        .onAppear { service.refresh() }
        .onDisappear { if page == .following { service.followingVisited() } }
        .onChange(of: page) { p in if p == .discover { service.followingVisited() } }
        .onChange(of: scene) { s in if s == .background, page == .following { service.followingVisited() } }
        .onChange(of: library.settings.onlineDiscovery) { on in if on { service.refresh(force: true) } else { service.cancel() } }
        .onChange(of: library.store.followedArtists.map(\.key)) { _ in service.followsChanged() }
    }

    @ViewBuilder private var discover: some View {
        if !library.settings.onlineDiscovery { DiscoveryPermission() }
        else {
            CatalogueSearchLink()
            FreeMusicLink().padding(.horizontal, 16).padding(.vertical, 6)
            if library.tracks.isEmpty && library.store.followedArtists.isEmpty { NewNote(text: "Import music or follow artists to get recommendations of your own.") } else { recommendations }
            ChartShelves(charts: charts) { shown = $0 }
        }
    }

    @ViewBuilder private var recommendations: some View {
        Group {
            NewStatus()
            if !service.featured.isEmpty { FeaturedShelf(items: service.featured) { shown = $0 } }
            if !service.latestSongs.isEmpty {
                let all = service.latestSongs
                HomeSectionTitle(title: "Latest Songs") { SongPickList(title: "Latest Songs", songs: all) }
                RowColumns(items: all.prefix(16).map(SongPickList.entry)) { e in SongEntryRow(entry: e, play: { _ in }, open: { shown = $0 }) }
            }
            if !service.newReleases.isEmpty {
                HomeSectionTitle(title: "New Releases", subtitle: "Out in the last four months")
                ReleaseShelf(items: service.newReleases.map { ($0.album, false) })
            }
            if !service.songs.isEmpty {
                let all = service.songs
                HomeSectionTitle(title: "Songs You Might Like", subtitle: "By your artists, not in your library") { SongPickList(title: "Songs You Might Like", songs: all) }
                RowColumns(items: all.prefix(16).map(SongPickList.entry)) { e in SongEntryRow(entry: e, play: { _ in }, open: { shown = $0 }) }
            }
            if !service.earlierReleases.isEmpty {
                HomeSectionTitle(title: "Earlier This Year", subtitle: "Released four to twelve months ago")
                ReleaseShelf(items: service.earlierReleases.map { ($0.album, false) })
            }
            if case .ready = service.phase, service.newReleases.isEmpty, service.songs.isEmpty, service.latestSongs.isEmpty, service.earlierReleases.isEmpty {
                NewNote(text: "Nothing new was found for your artists. Listen more, or follow artists, and check again later.")
            }
            if let u = service.updatedAt {
                Text("Updated \(u.formatted(.relative(presentation: .named))) · from Apple’s iTunes catalogue")
                    .font(.caption).foregroundStyle(Theme.secondaryText).padding(16)
            }
        }
    }
}

/// Asks to turn on Online Discovery, saying what is sent.
struct DiscoveryPermission: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 48)).foregroundStyle(Theme.accent)
            Text("Discover New Music").font(.title3.weight(.semibold))
            Text("Seemless works out on this iPhone which artists you listen to, then looks up their releases and songs in Apple’s iTunes catalogue. It also shows Apple Music’s charts and searches the catalogue for what you type. Only artist names and your searches are sent: never your history, files or lyrics.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 28)
            Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("new.enable")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
    }
}

struct NewNote: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(32)
    }
}

/// The lookup's progress, or why it did not work.
struct NewStatus: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var service: NewMusicService
    var body: some View {
        switch service.phase {
        case .working(let d, let t):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(min(d, max(t, 1))), total: Double(max(t, 1)))
                Text("Looking up \(t) artists…").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .padding(16)
            .accessibilityElement(children: .combine)
        case .failed(let m):
            Label(m, systemImage: "wifi.exclamationmark").font(.subheadline).foregroundStyle(Theme.secondaryText).padding(16)
        default: EmptyView()
        }
    }
}

/// The large cards at the top: a line about why, the name, the artist, and big artwork.
private struct FeaturedShelf: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let items: [NewMusic.Feature]
    let open: (CatalogueItem) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        let w = min(max(260, width - 48), 420)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(items) { f in
                    Group {
                        if f.item.kind == .album { NavigationLink { ReleaseView(release: f.item) } label: { card(f, w) } }
                        else { Button { open(f.item) } label: { card(f, w) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("featured.\(f.item.name)")
                    .contextMenu { CatalogueMenu(item: f.item) }
                    .overlay(alignment: .bottomTrailing) { DownloadButton(what: f.item.name, onArtwork: true) { DownloadRequest(f.item) }.padding(8) }
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 8)
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $0 } })
    }

    private func card(_ f: NewMusic.Feature, _ w: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(f.label.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
            Text(f.item.name).font(.title3).lineLimit(1)
            Text(f.item.artist ?? "").font(.title3).foregroundStyle(Theme.secondaryText).lineLimit(1)
            ZStack(alignment: .bottomLeading) {
                Color.clear.overlay { RemoteArtwork(url: f.item.artwork(pixels: 1000), size: w, corner: 0) }.clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.reason).font(.subheadline.weight(.semibold))
                    if let r = f.item.released { Text(r).font(.caption) }
                }
                .foregroundStyle(.white).lineLimit(2).padding(14).padding(.trailing, 44)
            }
            .frame(width: w, height: w * 0.78)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, 6)
        }
        .frame(width: w, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The whole list of a song section.
struct SongPickList: View {
    let title: String
    let songs: [NewMusic.SongPick]
    @State private var shown: CatalogueItem?
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(songs.map(Self.entry)) { e in
                    SongEntryRow(entry: e, play: { _ in }, open: { shown = $0 })
                    Divider().padding(.leading, 62)
                }
            }
            .padding(.horizontal, 16)
        }
        .themedBackground()
        .navigationTitle(title)
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
    }
    static func entry(_ p: NewMusic.SongPick) -> SongEntry {
        let s = p.song
        return SongEntry(id: s.id, title: s.name, subtitle: [s.artist, s.album.map { $0.replacingOccurrences(of: " - Single", with: "") }, s.released].compactMap { $0 }.joined(separator: " · "), item: s)
    }
}

/// The artists you follow, with Unfollow.
struct FollowedArtistsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        let list = library.store.followedArtists.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        ThemedList(grouped: true) {
            if list.isEmpty {
                Text("Follow artists from their page or from New. Their releases appear in Following, and they count more in your recommendations.").foregroundStyle(Theme.secondaryText)
            }
            ForEach(list) { f in
                HStack(spacing: 12) {
                    NavigationLink { PageView(route: .catalogue(OnlineArtist(name: f.name, catalogueId: f.catalogueId))) } label: {
                        HStack(spacing: 12) {
                            ArtistAvatar(name: f.name, catalogueId: f.catalogueId, size: 44)
                            Text(f.name).lineLimit(1)
                        }
                    }
                    DownloadButton(what: f.name) { DownloadRequest(artist: f.name, catalogueId: f.catalogueId) }
                    FollowButton(name: f.name)
                }
            }
            .onDelete { for i in $0 { library.setFollowing(list[i].name, false) } }
        }
        .navigationTitle("Followed Artists")
    }
}
