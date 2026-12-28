import SwiftUI
import SeemlessCore

/// The **Artists Profile**: an artist in Apple Music's catalogue, whether or not the user has any of their
/// music. Picture, name and Follow; newest album; Top Songs; every release; About; Similar Artists. Opened from
/// New, Following, catalogue search and recommendations. The user's own songs are on the `ArtistPage`; when the
/// artist is in the library this page has a link to it.
/// The picture is the artist's own from Apple Music, else the free photograph of their Wikipedia article, else
/// their newest cover, blurred so it is never mistaken for a photo of the artist.
struct ArtistsProfileView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var info: ArtistInfoService
    @EnvironmentObject var pages: ArtistPageService
    @EnvironmentObject var monitor: ReleaseMonitorService
    @Environment(\.openURL) private var openURL
    let artist: OnlineArtist
    @State private var shown: CatalogueItem?
    @State private var photo: UIImage?

    var body: some View {
        let key = artist.key, name = artist.name
        let live = pages.pages[key] ?? ArtistPageService.Page()
        let local = library.index.localArtist(artist).flatMap { library.index.artists[$0] }
        let mine = library.index.tracks(local?.trackIds ?? [])
        let profile = info.profile(key)
        let catalogueId = live.catalogueId ?? artist.catalogueId ?? profile?.catalogueId
        let all = ArtistCatalogue.profile(albums: (local?.albumIds ?? []).compactMap { library.index.albums[$0] }, tracks: mine, discography: live.discography, popular: live.popular)
        let link = appleMusic(live, catalogueId)
        let appleURL = pages.pictureURL(key, pixels: 1200)
        let wikiURL = profile.flatMap { $0.uncertain ? nil : $0.summary?.imageURL }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ArtistHero(name: name, catalogueId: catalogueId, photo: photo, backdropId: nil, fallbackURL: all.newest?.item?.artwork(pixels: 600), tracks: mine, appleMusic: link)
                if let local { localLink(local) }
                if let n = all.newest { newest(n) }
                if !all.topSongs.isEmpty { topSongs(name, all.topSongs) }
                if !all.albums.isEmpty { releases(name, all.albums) }
                status(live)
                ArtistAboutSection(name: name, key: key, notes: live.artist?.notes)
                SimilarArtistsSection(artist: full(live))
                credit(profile, apple: appleURL != nil)
            }
            .padding(.bottom, 28)
        }
        .themedBackground()
        .ignoresSafeArea(edges: .top)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            // the name stays the navigation bar's title (for VoiceOver and tests) but is not drawn over the picture
            ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu { menu(catalogueId, link, local, profile) } label: {
                    Image(systemName: "ellipsis").font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.45)))
                }
                .accessibilityLabel("Actions for \(name)").accessibilityIdentifier("artistsProfile.menu")
            }
        }
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        .task(id: "\(key)\(library.settings.onlineDiscovery)\(library.settings.onlineMetadata)") { await pages.load(artist) }
        .task(id: "\(appleURL?.absoluteString ?? "-")\(wikiURL ?? "-")\(library.settings.onlineMetadata)") {
            if let u = appleURL, let i = await RemoteImages.shared.image(u, maxPixel: 1400) { photo = i; return }
            guard let u = wikiURL else { photo = nil; return }
            photo = await ArtistImageStore.shared.image(u, allowDownload: library.settings.onlineMetadata)
        }
    }

    private func full(_ p: ArtistPageService.Page) -> OnlineArtist { var a = artist; a.catalogueId = p.catalogueId ?? a.catalogueId; return a }

    private func appleMusic(_ p: ArtistPageService.Page, _ id: Int?) -> URL? {
        if let u = p.artist?.url ?? p.discography.lazy.compactMap(\.artistURL).first { return URL(string: u) }
        return id.flatMap { URL(string: "https://music.apple.com/\((Locale.current.region?.identifier ?? "US").lowercased())/artist/\($0)") }
    }

    @ViewBuilder private func menu(_ id: Int?, _ link: URL?, _ local: ArtistSummary?, _ profile: ArtistProfile?) -> some View {
        let on = library.isFollowing(artist.name)
        Button { library.setFollowing(artist.name, !on, catalogueId: id) } label: { Label(on ? "Unfollow" : "Follow", systemImage: on ? "star.slash" : "star") }
        if let local { Button { library.pendingPage = .artist(local.id) } label: { Label("Show in Your Library", systemImage: "music.note.house") } }
        if let link { Button { openURL(link) } label: { Label("Open in Apple Music", systemImage: "arrow.up.forward.app") } }
        Button { library.pendingDownload = DownloadRequest(artist: artist.name, catalogueId: id, artworkTrackId: local?.artworkTrackId) } label: { Label("Download…", systemImage: "arrow.down.circle") }
        Button { library.pendingShare = .artist(OnlineArtist(name: artist.name, catalogueId: id, musicBrainzId: artist.musicBrainzId ?? profile?.musicBrainzId)) } label: { Label("Share Artist…", systemImage: "square.and.arrow.up") }
    }

    // MARK: sections

    private func localLink(_ a: ArtistSummary) -> some View {
        NavigationLink { ArtistPage(artistId: a.id) } label: {
            HStack(spacing: 12) {
                ArtworkImage(trackId: a.artworkTrackId, size: 44, corner: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("In Your Library").font(.body.weight(.semibold))
                    Text("\(a.trackIds.count) song\(a.trackIds.count == 1 ? "" : "s") by \(artist.name)").font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 16)
        .accessibilityIdentifier("artistsProfile.local")
    }

    private func newest(_ n: ArtistCatalogue.Album) -> some View {
        AlbumLink(album: n) {
            HStack(spacing: 16) {
                RemoteArtwork(url: n.item?.artwork(pixels: 600), size: 124, corner: 10)
                VStack(alignment: .leading, spacing: 4) {
                    if let f = n.item.flatMap({ i in monitor.monitor.found.first { $0.id == i.id } }), Date().timeIntervalSince(f.foundAt) < 14 * 86_400 { NewMark() }
                    if let d = n.date { Text(d.formatted(date: .abbreviated, time: .omitted).uppercased()).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText) }
                    Text(n.item?.name ?? n.title).font(.title3).lineLimit(3).multilineTextAlignment(.leading)
                    if let c = n.trackCount { Text("\(c) song\(c == 1 ? "" : "s")").font(.subheadline).foregroundStyle(Theme.secondaryText) }
                    if n.local != nil { Label("In your library", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.accent) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("The newest \(n.format.lowercased())")
        }
        .accessibilityIdentifier("artistsProfile.newest")
        .padding(.horizontal, 16).padding(.top, 26)
    }

    @ViewBuilder private func topSongs(_ name: String, _ songs: [ArtistCatalogue.Song]) -> some View {
        let entries = songs.map { s in
            SongEntry(id: s.id, title: s.item?.name ?? s.title, subtitle: [s.item?.album?.replacingOccurrences(of: " - Single", with: ""), s.item?.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                      durationMs: nil, local: s.local, item: s.item)
        }
        sectionLink("Top Songs") { CatalogueSongList(title: "\(name): Top Songs", entries: entries) }
        RowColumns(items: entries) { e in SongEntryRow(entry: e, play: { player.play([$0], startAt: 0, shuffle: false) }, open: { shown = $0 }) }
    }

    @ViewBuilder private func releases(_ name: String, _ all: [ArtistCatalogue.Album]) -> some View {
        let albums = all.filter { $0.format != "Single" && $0.format != "EP" }, short = all.filter { $0.format == "Single" || $0.format == "EP" }
        if !albums.isEmpty { shelf("Albums", name, albums, .albums, all) }
        if !short.isEmpty { shelf("Singles & EPs", name, short, .eps, all) }
    }

    @ViewBuilder private func shelf(_ title: String, _ name: String, _ list: [ArtistCatalogue.Album], _ kind: ArtistAlbumsPage.Kind, _ all: [ArtistCatalogue.Album]) -> some View {
        sectionLink(title) { ArtistAlbumsPage(title: name, albums: all, kind: kind) }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(list.prefix(20)) { a in AlbumLink(album: a) { ArtistAlbumCell(album: a, size: 150) } }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func status(_ p: ArtistPageService.Page) -> some View {
        if !library.settings.onlineDiscovery {
            VStack(alignment: .leading, spacing: 8) {
                Text("Turn on Online Discovery to see \(artist.name)’s picture, newest album, popular songs and all releases from Apple’s catalogue. Only the artist’s name is sent.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true }.font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 16).padding(.top, 20)
        } else if p.loading {
            HStack(spacing: 10) { ProgressView(); Text("Looking up \(artist.name)…").font(.footnote).foregroundStyle(Theme.secondaryText) }.padding(.horizontal, 16).padding(.top, 20)
        } else if let problem = p.problem {
            HStack {
                Text(problem).font(.footnote).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button("Try Again") { Task { await pages.load(artist) } }.font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 16).padding(.top, 20)
        }
    }

    @ViewBuilder private func credit(_ p: ArtistProfile?, apple: Bool) -> some View {
        if photo != nil {
            if apple { Text("Picture: Apple Music").font(.caption2).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.top, 14) }
            else if let page = p?.summary?.imagePageURL.flatMap(URL.init(string:)) {
                Button { openURL(page) } label: { Text("Photo: Wikimedia Commons (author and licence)").font(.caption2) }
                    .foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.top, 14)
            }
        }
    }

    private func sectionLink<D: View>(_ s: String, @ViewBuilder destination: @escaping () -> D) -> some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 4) {
                Text(s).font(.title2.weight(.bold))
                Image(systemName: "chevron.right").font(.headline.weight(.bold)).foregroundStyle(Theme.secondaryText)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 16).padding(.top, 26).padding(.bottom, 8)
    }
}
