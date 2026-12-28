import SwiftUI
import SeemlessCore

/// The top of the Artists Profile: the picture fills the width whatever its shape, darkens towards the name, and
/// moves a little (slower than the page, and very slowly by itself). The movement is Seemless's own: Apple's
/// animated artist pictures are not available to other apps.
struct ArtistHero: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let catalogueId: Int?
    let photo: UIImage?
    let backdropId: UUID?
    let fallbackURL: String?
    /// The user's songs of this artist.
    let tracks: [Track]
    let appleMusic: URL?
    @Environment(\.openURL) private var openURL
    @State private var drift = false
    @ScaledMetric(relativeTo: .largeTitle) private var nameSize: CGFloat = 42
    private let height: CGFloat = 440

    var body: some View {
        GeometryReader { g in
            let y = g.frame(in: .global).minY
            let pull = max(0, y)
            ZStack(alignment: .bottom) {
                Color.black
                    .overlay {
                        picture
                            .scaleEffect(drift ? 1.07 : 1)
                            .offset(y: reduceMotion ? 0 : min(0, y) * -0.35)
                    }
                    .clipped()
                LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.22), .init(color: .clear, location: 0.45), .init(color: .black.opacity(0.8), location: 1)],
                               startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
                controls
            }
            .frame(width: g.size.width, height: height + pull)
            .offset(y: -pull)
        }
        .frame(height: height)
        .onAppear {
            // XCTest waits for animations to end, so there is none under test
            guard !reduceMotion, !ProcessInfo.processInfo.isLowPowerModeEnabled, !UITestSeed.isActive else { return }
            withAnimation(.easeInOut(duration: 26).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    @ViewBuilder private var picture: some View {
        if let photo {
            Image(uiImage: photo).resizable().scaledToFill().accessibilityLabel("Photo of \(name)")
                .transition(.opacity)
        } else if backdropId != nil {
            ArtworkBackdrop(trackId: backdropId).blur(radius: 28).scaleEffect(1.3).opacity(0.9).accessibilityHidden(true)
        } else {
            RemoteArtwork(url: fallbackURL, size: height + 60, corner: 0, placeholder: "person.fill").blur(radius: 28).opacity(0.9)
        }
    }

    private var controls: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text(name)
                    .font(.system(size: min(nameSize, 60), weight: .heavy))
                    .minimumScaleFactor(0.45).lineLimit(2)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("artistsProfile.name")
                HStack(spacing: 12) {
                    let following = library.isFollowing(name)
                    Button { library.setFollowing(name, !following, catalogueId: catalogueId) } label: {
                        Label(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus").font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 40).background(Capsule().fill(.white.opacity(0.22)))
                    }
                    .accessibilityLabel(following ? "Unfollow \(name)" : "Follow \(name)")
                    .accessibilityIdentifier("artistsProfile.follow")
                }
            }
            Spacer(minLength: 0)
            // the user's own songs of the artist play here; without any, Apple Music plays the artist
            Button { if tracks.isEmpty { if let appleMusic { openURL(appleMusic) } } else { player.play(tracks, startAt: 0, shuffle: false) } } label: {
                Image(systemName: "play.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 56, height: 56).background(Circle().fill(Color(red: 0.98, green: 0.05, blue: 0.25)))
            }
            .disabled(tracks.isEmpty && appleMusic == nil)
            .accessibilityLabel(tracks.isEmpty ? "Play \(name) in Apple Music" : "Play your songs by \(name)")
            .accessibilityIdentifier("artistsProfile.play")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.bottom, 18)
    }
}

/// Opens a release of an Artists Profile in the catalogue; its page links to the album in the library.
struct AlbumLink<Content: View>: View {
    @EnvironmentObject var library: LibraryModel
    let album: ArtistCatalogue.Album
    @ViewBuilder let label: () -> Content
    var body: some View {
        NavigationLink {
            if let i = album.item { ReleaseView(release: i) } else if let id = album.local { AlbumDetailView(albumId: id) }
        } label: { label() }
        .buttonStyle(.plain)
        .contextMenu {
            if let id = album.local { Button { library.pendingPage = .album(id) } label: { Label("Show in Your Library", systemImage: "music.note.house") } }
            if let i = album.item { CatalogueMenu(item: i) }
        }
    }
}

struct AlbumPicture: View {
    let album: ArtistCatalogue.Album
    let size: CGFloat
    var body: some View {
        if let id = album.artworkTrackId { ArtworkImage(trackId: id, size: size, corner: 10) }
        else { RemoteArtwork(url: album.item?.artwork(pixels: 600), size: size, corner: 10) }
    }
}

struct ArtistAlbumCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let album: ArtistCatalogue.Album
    let size: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            AlbumPicture(album: album, size: size)
            Text(album.title).font(.subheadline.weight(.medium)).lineLimit(1).padding(.top, 4)
            HStack(spacing: 4) {
                Text([album.year.map(String.init), album.format].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                if album.local != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("In your library") }
            }
            .font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Every release of an artist, newest first (from "All Albums ›").
struct ArtistAlbumsPage: View {
    enum Kind: String, CaseIterable { case all = "All", albums = "Albums", eps = "Singles & EPs" }
    let title: String
    let albums: [ArtistCatalogue.Album]
    @State private var kind: Kind
    init(title: String, albums: [ArtistCatalogue.Album], kind: Kind = .all) { self.title = title; self.albums = albums; _kind = State(initialValue: kind) }
    var body: some View {
        let list = albums.filter { a in kind == .all || (kind == .albums) == (a.format != "Single" && a.format != "EP") }
        ScrollView {
            Picker("Show", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).padding(16)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                ForEach(list) { a in AlbumLink(album: a) { ArtistAlbumCell(album: a, size: 158) } }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(title)
    }
}

/// Similar Artists on the Artists Profile: Apple's own list where Seemless may ask for it, else artists other
/// listeners also play, else artists of the same genre the user has or follows. The line below says which.
struct SimilarArtistsSection: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var pages: ArtistPageService
    let artist: OnlineArtist

    var body: some View {
        let page = pages.pages[artist.key]
        let list = page?.similar ?? []
        VStack(alignment: .leading, spacing: 10) {
            if !list.isEmpty {
                title
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(list) { a in
                            cell(a).onAppear { if a.id == list.last?.id { Task { await pages.moreSimilar(artist) } } }
                        }
                        if page?.similarNext != nil { ProgressView().frame(width: 60, height: 120) }
                    }
                    .padding(.horizontal, 16)
                }
                Text(source(list)).font(.caption2).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
            } else if page?.similarState == .loading {
                title
                HStack(spacing: 10) { ProgressView(); Text("Looking for similar artists…").font(.footnote).foregroundStyle(Theme.secondaryText) }.padding(.horizontal, 16)
            } else if page?.similarState == .done {
                title
                Text(library.settings.onlineMetadata ? "No source names artists similar to \(artist.name) yet."
                     : "Turn on Online Information to find artists that listeners of \(artist.name) also play. Only the artist’s name is sent, to MusicBrainz and ListenBrainz.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
                if !library.settings.onlineMetadata {
                    Button("Turn On Online Information") { library.settings.onlineMetadata = true }.font(.footnote.weight(.semibold)).padding(.horizontal, 16)
                }
            }
        }
        .padding(.top, 28)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artistsProfile.similar")
    }

    private var title: some View { Text("Similar Artists").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.horizontal, 16) }

    private func cell(_ a: SimilarArtist) -> some View {
        ArtistLink(artist: OnlineArtist(name: a.name, catalogueId: a.catalogueId, musicBrainzId: a.musicBrainzId)) {
            VStack(spacing: 6) {
                ArtistAvatar(name: a.name, catalogueId: a.catalogueId, size: 120)
                Text(a.name).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(width: 130)
            .accessibilityElement(children: .combine)
        }
        .contextMenu {
            let on = library.isFollowing(a.name)
            Button { library.setFollowing(a.name, !on, catalogueId: a.catalogueId) } label: { Label(on ? "Unfollow Artist" : "Follow Artist", systemImage: on ? "star.slash" : "star") }
        }
    }

    private func source(_ l: [SimilarArtist]) -> String {
        switch l.first?.basis {
        case .genre: return "Artists of the same genre whom you have or follow. No service names artists similar to \(artist.name)."
        case .appleMusic: return "From Apple Music."
        default: return "What other listeners also play, from \(ListFormatter.localizedString(byJoining: Array(Set(l.map(\.source))).sorted()))."
        }
    }
}
