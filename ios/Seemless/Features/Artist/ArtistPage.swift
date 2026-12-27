import SwiftUI
import SeemlessCore

/// An artist's page, the same for artists in the library and ones known only from the catalogue: the
/// artist's picture across the top with their name, Follow and Play over it, then Newest Album, Top Songs,
/// All Albums, the user's favourites, About, and Similar Artists last.
/// The picture is the artist's own from Apple Music (Online Discovery), else the free photograph of their
/// Wikipedia article (Online Information), else the artwork of their most played album, blurred so it is
/// never mistaken for a photo of the artist.
struct ArtistDetailView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var info: ArtistInfoService
    @EnvironmentObject var pages: ArtistPageService
    @Environment(\.openURL) private var openURL
    let artistId: ArtistID
    /// Set when the page was opened from the catalogue.
    var online: OnlineArtist? = nil
    @State private var shown: CatalogueItem?
    @State private var photo: UIImage?
    @State private var tint: Color?

    var body: some View {
        Group {
            if let a = library.index.artists[artistId] { page(a.name, a) }
            else if let o = online { page(o.name, nil) }
            else { ContentUnavailableNote(title: "Artist not found", text: "Their songs may have been removed or retagged.") }
        }
        .themedBackground()
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
    }

    private var accent: Color { tint ?? Theme.accent }

    private func page(_ name: String, _ a: ArtistSummary?) -> some View {
        let key = artistId.raw
        let albums = (a?.albumIds ?? []).compactMap { library.index.albums[$0] }
        let tracks = LibrarySorter.albums(albums, SortPreference(key: .year, ascending: false)).flatMap { library.index.tracks($0.trackIds) }
        let favs = tracks.filter(\.favorite)
        let backdropId = LibrarySorter.albums(albums, SortPreference(key: .playCount, ascending: false)).first?.artworkTrackId ?? a?.artworkTrackId
        let profile = info.profile(key)
        let live = pages.pages[key] ?? ArtistPageService.Page()
        let catalogueId = online?.catalogueId ?? live.catalogueId ?? profile?.catalogueId
        let all = ArtistCatalogue.make(albums: albums, tracks: tracks, discography: live.discography, popular: live.popular)
        let wikiURL = profile.flatMap { $0.uncertain ? nil : $0.summary?.imageURL }
        let appleURL = pages.pictureURL(key, pixels: 1200)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ArtistHero(name: name, catalogueId: catalogueId, photo: photo, backdropId: backdropId, fallbackURL: all.newest?.item?.artwork(pixels: 600),
                           accent: accent, tracks: tracks)
                if let n = all.newest { newest(n) }
                if !all.topSongs.isEmpty { topSongs(name, all.topSongs, tracks) }
                if !all.albums.isEmpty { allAlbums(name, all.albums) }
                status(live, name: name, catalogueId: catalogueId)
                if !favs.isEmpty {
                    sectionHeader("Favourite Songs")
                    RowColumns(items: favs.prefix(20).map(Self.entry)) { row($0, among: favs) }
                }
                if let a {
                    summaryCard(a, albums: albums, tracks: tracks, profile: profile)
                    ArtistAboutSection(artist: a)
                }
                SimilarArtistsSection(key: key, online: live.similar)
                credit(profile, apple: appleURL != nil)
            }
            .padding(.bottom, 28)
        }
        .ignoresSafeArea(edges: .top)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            // the name stays the navigation bar's title (for VoiceOver and tests) but is not drawn over the picture
            ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { library.pendingShare = .artist(OnlineArtist(name: name, catalogueId: catalogueId, musicBrainzId: profile?.musicBrainzId)) } label: {
                    Image(systemName: "square.and.arrow.up").font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.45)))
                }
                .accessibilityLabel("Share \(name)").accessibilityIdentifier("artist.share")
                DownloadButton(what: name, onArtwork: true) { DownloadRequest(artist: name, catalogueId: catalogueId, artworkTrackId: a?.artworkTrackId) }
            }
        }
        .tint(accent)
        .task(id: "\(key)\(library.settings.onlineDiscovery)\(library.settings.onlineMetadata)\(profile?.musicBrainzId ?? "")") {
            await pages.load(name: name, key: key, catalogueId: online?.catalogueId ?? profile?.catalogueId, musicBrainzId: profile?.musicBrainzId ?? online?.musicBrainzId, lastFm: profile?.similar ?? [])
        }
        .task(id: "\(appleURL?.absoluteString ?? "-")\(wikiURL ?? "-")\(library.settings.onlineMetadata)") {
            if let u = appleURL, let i = await RemoteImages.shared.image(u, maxPixel: 1400) { photo = i; return }
            guard let u = wikiURL else { photo = nil; return }
            photo = await ArtistImageStore.shared.image(u, allowDownload: library.settings.onlineMetadata)
        }
        .task(id: "\(backdropId?.uuidString ?? "-")\(library.artworkRevision)") {
            guard let id = backdropId else { tint = nil; return }
            let store = library.artworkStore
            let c = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
            tint = c.map { ThemeState.shared.readable($0) }
        }
    }

    // MARK: sections

    @ViewBuilder private func newest(_ n: ArtistCatalogue.Album) -> some View {
        sectionHeader("Newest \(n.format == "Single" || n.format == "EP" ? n.format : "Album")")
        AlbumLink(album: n) {
            HStack(spacing: 16) {
                AlbumPicture(album: n, size: 120)
                VStack(alignment: .leading, spacing: 4) {
                    if let d = n.date { Text(d.formatted(date: .abbreviated, time: .omitted).uppercased()).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText) }
                    else if let y = n.year { Text(String(y)).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText) }
                    Text(n.title).font(.title3.weight(.semibold)).lineLimit(3).multilineTextAlignment(.leading)
                    Text([n.format, n.trackCount.map { "\($0) song\($0 == 1 ? "" : "s")" }].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    if n.local != nil { Label("In your library", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(accent) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("artist.newest")
        .padding(.horizontal, 16)
    }

    @ViewBuilder private func topSongs(_ name: String, _ songs: [ArtistCatalogue.Song], _ tracks: [Track]) -> some View {
        let queue = songs.compactMap { $0.local.flatMap { library.track($0) } }
        if tracks.isEmpty { sectionHeader("Top Songs") }
        else { sectionLink("Top Songs") { TrackListView(title: "\(name): Most Played", tracks: LibrarySorter.songs(tracks, SortPreference(key: .playCount, ascending: false))) } }
        RowColumns(items: songs.map { s in
            SongEntry(id: s.id, title: s.title, subtitle: [s.album, s.item?.year.map(String.init)].compactMap { $0 }.joined(separator: " · "), durationMs: s.durationMs, local: s.local, item: s.item)
        }) { row($0, among: queue) }
    }

    @ViewBuilder private func allAlbums(_ name: String, _ albums: [ArtistCatalogue.Album]) -> some View {
        sectionLink("All Albums") { ArtistAlbumsPage(title: name, albums: albums) }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums.prefix(20)) { a in AlbumLink(album: a) { ArtistAlbumCell(album: a, size: 150) } }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func status(_ p: ArtistPageService.Page, name: String, catalogueId: Int?) -> some View {
        if !library.settings.onlineDiscovery {
            VStack(alignment: .leading, spacing: 8) {
                Text("Turn on Online Discovery to see \(name)’s picture, newest album, popular songs and all releases from Apple’s catalogue. Only the artist’s name is sent.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true }.font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 16).padding(.top, 20)
        } else if p.loading {
            HStack(spacing: 10) { ProgressView(); Text("Looking up \(name)…").font(.footnote).foregroundStyle(Theme.secondaryText) }.padding(.horizontal, 16).padding(.top, 20)
        } else if let problem = p.problem {
            HStack {
                Text(problem).font(.footnote).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button("Try Again") { Task { await pages.load(name: name, key: artistId.raw, catalogueId: catalogueId, musicBrainzId: nil, lastFm: []) } }.font(.footnote.weight(.semibold))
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

    private static func entry(_ t: Track) -> SongEntry { SongEntry(id: t.id.uuidString, title: t.title, subtitle: t.album ?? "", durationMs: t.durationMs, local: t.id) }

    private func row(_ e: SongEntry, among queue: [Track]) -> some View {
        SongEntryRow(entry: e, play: { t in
            if let i = queue.firstIndex(where: { $0.id == t.id }) { player.play(queue, startAt: i, shuffle: false) } else { player.play([t], startAt: 0, shuffle: false) }
        }, open: { shown = $0 })
    }

    private func summaryCard(_ a: ArtistSummary, albums: [AlbumSummary], tracks: [Track], profile: ArtistProfile?) -> some View {
        let plays = tracks.reduce(0) { $0 + $1.playCount }
        let counts = "\(tracks.count) song\(tracks.count == 1 ? "" : "s") · \(albums.count) album\(albums.count == 1 ? "" : "s")" + (plays > 0 ? " · \(plays) play\(plays == 1 ? "" : "s")" : "")
        let facts = profile.map { p in [p.type, p.area ?? p.country, p.activeYears].compactMap { $0 } } ?? []
        let genres = profile?.genres.prefix(3).map(\.capitalized) ?? Array(Set(tracks.compactMap(\.genre))).sorted().prefix(3).map { $0 }
        return HStack(spacing: 14) {
            ArtworkImage(trackId: a.artworkTrackId, size: 64, corner: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text("In Your Library").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                Text(counts).font(.subheadline.weight(.semibold))
                if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                if !genres.isEmpty { Text(genres.joined(separator: ", ")).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
        .padding(.horizontal, 16).padding(.top, 26)
        .accessibilityElement(children: .combine)
    }

    private func sectionHeader(_ s: String) -> some View {
        Text(s).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 16).padding(.top, 26).padding(.bottom, 8)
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

/// A song's artwork filling its frame (cropped, not letterboxed), for backdrops.
struct ArtworkBackdrop: View {
    @EnvironmentObject var library: LibraryModel
    let trackId: UUID?
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Theme.surface
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .task(id: "\(trackId?.uuidString ?? "-")\(library.artworkRevision)") {
            guard let id = trackId, library.track(id)?.hasArtwork == true else { image = nil; return }
            image = await withCheckedContinuation { c in library.artworkStore.load(id, maxPixel: 600) { c.resume(returning: $0) } }
        }
    }
}
