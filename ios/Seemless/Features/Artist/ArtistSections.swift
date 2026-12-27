import SwiftUI
import SeemlessCore

/// The top of an artist page: the picture fills the width whatever its shape, darkens towards the name, and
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
    let accent: Color
    let tracks: [Track]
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
                    .accessibilityIdentifier("artist.name")
                HStack(spacing: 12) {
                    let following = library.isFollowing(name)
                    Button { library.setFollowing(name, !following, catalogueId: catalogueId) } label: {
                        Label(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus").font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 40).background(Capsule().fill(.white.opacity(0.22)))
                    }
                    .accessibilityLabel(following ? "Unfollow \(name)" : "Follow \(name)")
                    .accessibilityIdentifier("artist.follow")
                    if tracks.count > 1 {
                        Button { player.play(tracks, startAt: Int.random(in: 0..<tracks.count), shuffle: true) } label: {
                            Image(systemName: "shuffle").font(.subheadline.weight(.bold)).foregroundStyle(.white).frame(width: 40, height: 40).background(Circle().fill(.white.opacity(0.22)))
                        }
                        .accessibilityLabel("Shuffle \(name)")
                    }
                }
            }
            Spacer(minLength: 0)
            if !tracks.isEmpty {
                Button { player.play(tracks, startAt: 0, shuffle: false) } label: {
                    Image(systemName: "play.fill").font(.system(size: 24, weight: .bold)).foregroundStyle(Color(uiColor: AccentExtraction.foreground(on: UIColor(accent))))
                        .frame(width: 60, height: 60).background(Circle().fill(accent))
                }
                .accessibilityLabel("Play \(name)")
                .accessibilityIdentifier("artist.play")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.bottom, 18)
    }
}

/// Opens an album of an artist page: the library's page when songs of it are there, else the catalogue's.
struct AlbumLink<Content: View>: View {
    let album: ArtistCatalogue.Album
    @ViewBuilder let label: () -> Content
    var body: some View {
        NavigationLink {
            if let id = album.local { AlbumDetailView(albumId: id) } else if let i = album.item { ReleaseView(release: i) }
        } label: { label() }
        .buttonStyle(.plain)
        .contextMenu {
            if let i = album.item {
                if album.local != nil { NavigationLink { ReleaseView(release: i) } label: { Label("Complete Album in the Catalogue", systemImage: "list.number") } }
                CatalogueMenu(item: i)
            }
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
    @State private var kind = Kind.all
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

/// Similar Artists, last on the page: artists other listeners also play (ListenBrainz, Last.fm) and those of
/// the library that share genres (MusicBrainz). Nothing is shown when no source knows any.
struct SimilarArtistsSection: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var info: ArtistInfoService
    let key: String
    let online: [SimilarArtist]

    var body: some View {
        let mine = info.store.similarInLibrary(to: key, libraryKeys: Set(library.index.artists.keys.map(\.raw))).compactMap { library.index.artists[ArtistID($0)] }
            .map { SimilarArtist(name: $0.name, source: "MusicBrainz genres") }
        let list = SimilarArtist.merge([online + mine], of: key, limit: 18)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Similar Artists").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(list) { a in
                            VStack(spacing: 8) {
                                ArtistLink(artist: OnlineArtist(name: a.name, musicBrainzId: a.musicBrainzId)) {
                                    VStack(spacing: 6) {
                                        ArtistAvatar(name: a.name, size: 120)
                                        Text(a.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                    }
                                }
                                FollowButton(name: a.name, compact: false)
                            }
                            .frame(width: 130)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                Text("From \(ListFormatter.localizedString(byJoining: Array(Set(list.map(\.source))).sorted())).").font(.caption2).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
            }
            .padding(.top, 28)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("artist.similar")
        }
    }
}
