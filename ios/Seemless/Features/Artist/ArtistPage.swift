import SwiftUI
import SeemlessCore

/// The **Artist Page**: the user's own music by one artist. A large picture with the name set over it, Shuffle /
/// Play / Follow, then their most played songs, albums, favourites and About. What Apple's
/// catalogue lists is on the `ArtistsProfileView`, which this page links to. The picture is the same as there (see
/// `ArtistPhoto`); otherwise the artwork of their most played album,
/// shown blurred as a backdrop so it is never mistaken for a photo of the artist.
struct ArtistPage: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var info: ArtistInfoService
    @EnvironmentObject var pages: ArtistPageService
    @EnvironmentObject var motion: MotionArtworkService
    @Environment(\.openURL) private var openURL
    let artistId: ArtistID
    @State private var editing: Track?
    @State private var info2: Track?
    @State private var photo: UIImage?
    @State private var tint: Color?
    @State private var choosing = false
    @ObservedObject private var own = OwnArtwork.shared

    var body: some View {
        Group {
            if let a = library.index.artists[artistId] { page(a) }
            else { ContentUnavailableNote(title: "Artist not found", text: "Their songs may have been removed or retagged.") }
        }
        .themedBackground()
        .sheet(item: $editing) { TagEditorView(trackId: $0.id) }
        .sheet(item: $info2) { TrackInfoView(trackId: $0.id) }
        .sheet(isPresented: $choosing) { ArtistPictureEditor(artistId: artistId, name: library.index.artists[artistId]?.name ?? "") }
    }

    private var accent: Color { tint ?? Theme.accent }

    private func page(_ a: ArtistSummary) -> some View {
        let albums = LibrarySorter.albums(a.albumIds.compactMap { library.index.albums[$0] }, SortPreference(key: .year, ascending: false))
        let tracks = albums.flatMap { library.index.tracks($0.trackIds) }
        let top = Array(LibrarySorter.songs(tracks, SortPreference(key: .playCount, ascending: false)).prefix(5))
        let favs = tracks.filter(\.favorite)
        let backdropId = LibrarySorter.albums(albums, SortPreference(key: .playCount, ascending: false)).first?.artworkTrackId ?? a.artworkTrackId
        let profile = info.profile(a.id.raw)
        let photoURL = profile.flatMap { $0.uncertain ? nil : $0.summary?.imageURL }
        let appleURL = pages.pictureURL(a.id.raw, pixels: 1200), who = online(a, profile)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                hero(a, tracks: tracks, backdropId: backdropId, profile: profile)
                if !top.isEmpty {
                    sectionLink("Top Songs") { TrackListView(title: "\(a.name): Most Played", tracks: LibrarySorter.songs(tracks, SortPreference(key: .playCount, ascending: false))) }
                    ForEach(top) { t in songRow(t, in: top) }
                }
                if !albums.isEmpty {
                    sectionLink("Albums") { AlbumGridPage(title: a.name, albums: albums) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(albums) { al in
                                NavigationLink { AlbumDetailView(albumId: al.id) } label: { AlbumCell(album: al).frame(width: 150) }.buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                if !favs.isEmpty {
                    sectionHeader("Favourite Songs")
                    ForEach(favs.prefix(10)) { t in songRow(t, in: favs) }
                }
                if a.id.raw != "unknown-artist" { profileLink(a, profile) }
                ArtistAboutSection(artist: a, tracks: tracks)
                if own.has(.artist(a.id.raw)) {
                    EmptyView()
                } else if photo != nil, appleURL != nil {
                    Text("Picture: Apple Music").font(.caption2).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.top, 10)
                } else if let p = profile, photoURL != nil, photo != nil, let page = p.summary?.imagePageURL.flatMap(URL.init(string:)) {
                    Button { openURL(page) } label: { Text("Photo: Wikimedia Commons (author and licence)").font(.caption2) }
                        .foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.top, 10)
                }
            }
            .padding(.bottom, 28)
        }
        .ignoresSafeArea(edges: .top)
        .navigationTitle(a.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            // the name stays the navigation bar's title (for VoiceOver and tests) but is not drawn over the picture
            ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Button { library.pendingShare = .artistMusic(a.id) } label: { Label("Share All Music…", systemImage: "music.note") }.accessibilityIdentifier("artist.share.music")
                    Button { library.pendingShare = .artist(who) } label: { Label("Share Artist…", systemImage: "person.crop.circle") }.accessibilityIdentifier("artist.share.artist")
                } label: { bar("square.and.arrow.up") }
                    .accessibilityLabel("Share \(a.name)").accessibilityIdentifier("artist.share")
                Menu {
                    Button { player.playNext(a.trackIds) } label: { Label("Play Next", systemImage: "text.insert") }
                    Button { player.addToQueue(a.trackIds) } label: { Label("Add to Queue", systemImage: "text.append") }
                    AddToPlaylistMenu(title: "Add to Playlist", systemImage: "music.note.list", newName: a.name) { a.trackIds }
                    ArtistFavoriteButton(artist: a)
                    Button { library.pendingPage = .catalogue(who) } label: { Label("Show in Apple Music’s Catalogue", systemImage: "globe") }
                    ArtistLinkButtons(artist: who)
                    Button { choosing = true } label: { Label("Change Picture…", systemImage: "photo") }.accessibilityIdentifier("artist.picture")
                } label: { bar("ellipsis") }
                .accessibilityLabel("Actions for \(a.name)").accessibilityIdentifier("artist.menu")
            }
        }
        .tint(accent)
        .task(id: "\(a.id.raw)\(library.settings.onlineDiscovery)") {
            if a.id.raw != "unknown-artist" { await pages.picture(name: a.name, key: a.id.raw, catalogueId: who.catalogueId) }
        }
        .task(id: "\(appleURL?.absoluteString ?? "-")\(photoURL ?? "-")\(library.settings.onlineMetadata)") {
            photo = await ArtistPhoto.load(apple: appleURL, wikipedia: photoURL, allowDownload: library.settings.onlineMetadata)
        }
        .task(id: "\(backdropId?.uuidString ?? "-")\(library.artworkRevision)") {
            guard let id = backdropId else { tint = nil; return }
            let store = library.artworkStore
            let c = await Task.detached(priority: .userInitiated) { store.accent(id) }.value
            tint = c.map { ThemeState.shared.readable($0) }
        }
    }

    private func online(_ a: ArtistSummary, _ p: ArtistProfile?) -> OnlineArtist {
        // the identifier the songs themselves carry names the right one of two artists with the same name
        OnlineArtist(name: a.name, catalogueId: p?.catalogueId ?? library.index.tracks(a.trackIds).lazy.compactMap { $0.catalogue?.artistId }.first, musicBrainzId: p?.musicBrainzId)
    }

    /// The newest release of the last two months that New or release monitoring found.
    private func newestFind(_ a: OnlineArtist) -> String? {
        let now = Date()
        return pages.news.releases(by: a.name, id: a.catalogueId).compactMap { i in NewMusic.date(i.releaseDate).map { (i, $0) } }
            .filter { $0.1 <= now && now.timeIntervalSince($0.1) < 60 * 86_400 }.max { $0.1 < $1.1 }?.0.name
    }

    /// The way to the other page, for what is not in the library.
    private func profileLink(_ a: ArtistSummary, _ p: ArtistProfile?) -> some View {
        NavigationLink { ArtistsProfileView(artist: online(a, p)) } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe").font(.title3).foregroundStyle(accent).frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Artists Profile").font(.body.weight(.semibold))
                    Text(newestFind(online(a, p)).map { "New: \($0)" } ?? "Newest album, all releases and similar artists from Apple’s catalogue").font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 26)
        .accessibilityIdentifier("artist.profile")
    }

    private func bar(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.45)))
    }

    // MARK: hero

    private func hero(_ a: ArtistSummary, tracks: [Track], backdropId: UUID?, profile: ArtistProfile?) -> some View {
        let subject = OwnArtwork.Subject.artist(a.id.raw), chosen = own.picture(subject)
        let picture: HeaderPicture
        if let chosen { picture = .file(chosen) } else if let photo { picture = .given(photo) } else { picture = .song(backdropId) }
        let clip: URL? = own.clip(subject) ?? (chosen == nil ? motion.clip(artist: a.id.raw) : nil)
        let shape: CGFloat? = own.aspect(subject) ?? (chosen == nil && photo == nil ? 1 : nil)
        return MeltHeader(picture: picture, clip: clip, aspect: shape,
                          page: Theme.background, softened: chosen == nil && photo == nil) {
            VStack(spacing: 14) {
                Text(a.name)
                    .font(.system(size: 50, weight: .black, design: .serif).italic())
                    .minimumScaleFactor(0.4).lineLimit(2).multilineTextAlignment(.center)
                    .foregroundStyle(LinearGradient(colors: [accent, accent.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    .padding(.horizontal, 20)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("artist.name")
                HStack(spacing: 22) {
                    circle("shuffle", label: "Shuffle \(a.name)", size: 50) {
                        if !tracks.isEmpty { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) }
                    }
                    Button { if !tracks.isEmpty { player.play(tracks, startAt: 0, shuffle: false) } } label: {
                        Image(systemName: "play.fill").font(.system(size: 28, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 76, height: 76).background(Circle().fill(accent))
                            .shadow(color: accent.opacity(0.4), radius: 10, y: 4)
                    }
                    .accessibilityLabel("Play \(a.name)")
                    .accessibilityIdentifier("artist.play")
                    let following = library.isFollowing(a.name)
                    circle(following ? "star.fill" : "star", label: following ? "Unfollow \(a.name)" : "Follow \(a.name)", size: 50) {
                        library.setFollowing(a.name, !following, catalogueId: profile?.catalogueId)
                    }
                    .accessibilityIdentifier("artist.follow")
                }
            }
            .padding(.bottom, 8)
        }
    }

    private func circle(_ symbol: String, label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(accent)
                .frame(width: size, height: size).background(Circle().fill(.ultraThinMaterial))
        }
        .accessibilityLabel(label)
    }

    // MARK: sections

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

    private func songRow(_ t: Track, in list: [Track]) -> some View {
        VStack(spacing: 0) {
            Button { player.play(list, startAt: list.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }
                .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 6)
                .contextMenu { TrackMenu(track: t, onEditTags: { editing = t }, onInfo: { info2 = t }) }
            Divider().padding(.leading, 76)
        }
    }
}

/// All of an artist's albums as a grid (from "Albums ›" on the artist page).
struct AlbumGridPage: View {
    let title: String
    let albums: [AlbumSummary]
    var body: some View {
        ScrollView { AlbumGrid(albums: albums).padding(16) }
            .themedBackground()
            .navigationTitle(title)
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

/// A picture, GIF or video of the user's own at the top of an artist's page.
struct ArtistPictureEditor: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var own = OwnArtwork.shared
    @Environment(\.dismiss) private var dismiss
    let artistId: ArtistID
    let name: String
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    ArtworkPickButtons(id: "artistPicture") { p in
                        do { try own.set(.artist(artistId.raw), p); dismiss() } catch { message = error.localizedDescription }
                    }
                    if own.has(.artist(artistId.raw)) {
                        Button(role: .destructive) { own.remove(.artist(artistId.raw)); dismiss() } label: { Label("Remove Picture", systemImage: "trash") }
                    }
                } footer: { Text("A picture, a GIF or a video of up to 30 seconds. It is shown at the top of this artist’s page, in its own shape and without sound.") }
            }
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Picture", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
        }
    }
}
