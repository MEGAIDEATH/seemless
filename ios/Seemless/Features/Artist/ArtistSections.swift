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
    /// The saved moving picture, shown over the still one.
    var clip: URL? = nil
    /// The user's songs of this artist.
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
                        picture.overlay { MotionVideo(url: clip) }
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
            guard !reduceMotion, !MotionEnvironment.shared.lowPower, !UITestSeed.isActive else { return }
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
            // plays the user's own songs of the artist
            if !tracks.isEmpty {
                Button { player.play(tracks, startAt: 0, shuffle: false) } label: {
                    Image(systemName: "play.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 56, height: 56).background(Circle().fill(Color(red: 0.98, green: 0.05, blue: 0.25)))
                }
                .accessibilityLabel("Play your songs by \(name)")
                .accessibilityIdentifier("artistsProfile.play")
            }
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
        ZoomLink {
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
            AlbumPicture(album: album, size: size).zoomCover(10)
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
            .sectionMove(kind)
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
    @State private var newOnly = false

    private func isNew(_ a: SimilarArtist) -> Bool { library.index.artists[ArtistID(a.id)] == nil }

    var body: some View {
        let page = pages.pages[artist.key]
        let all = page?.similar ?? [], new = all.filter(isNew)
        let list = newOnly ? new : all
        VStack(alignment: .leading, spacing: 10) {
            if !all.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer(minLength: 0)
                    if !new.isEmpty, new.count < all.count {
                        Button { withAnimation { newOnly.toggle() } } label: {
                            Label("\(new.count) new to you", systemImage: "sparkles").font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Capsule().fill(newOnly ? Theme.accent : Theme.surface)).foregroundStyle(newOnly ? Color.white : Theme.accent)
                        }
                        .buttonStyle(.plain).padding(.trailing, 16)
                        .accessibilityAddTraits(newOnly ? .isSelected : []).accessibilityHint("Shows only artists who are not in your library")
                        .accessibilityIdentifier("similar.new")
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(list) { a in
                            SimilarArtistCard(artist: a, isNew: isNew(a)).onAppear { if a.id == all.last?.id { Task { await pages.moreSimilar(artist) } } }
                        }
                        if page?.similarNext != nil { ProgressView().frame(width: 60, height: 200) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                }
                Text(source(all)).font(.caption2).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
            } else if page?.similarState == .loading {
                title
                HStack(spacing: 10) { ProgressView(); Text("Looking for similar artists…").font(.footnote).foregroundStyle(Theme.secondaryText) }.padding(.horizontal, 16)
            } else if page?.similarState == .done {
                title
                Text("No source names artists similar to \(artist.name) yet.").font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
            }
        }
        .padding(.top, 28)
        .previewProblems()
        .onDisappear { PreviewPlayer.shared.end(resume: true) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artistsProfile.similar")
    }

    private var title: some View { Text("Similar Artists").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.horizontal, 16) }

    private func source(_ l: [SimilarArtist]) -> String {
        let genre = l.contains { $0.basis == .catalogue }, heard = Set(l.filter { $0.basis == .listeners }.map(\.source)).sorted()
        if l.first?.basis == .genre { return "Artists of the same genre whom you have or follow. No service names artists similar to \(artist.name)." }
        var parts: [String] = []
        if l.contains(where: { $0.basis == .appleMusic }) { parts.append("From Apple Music.") }
        if !heard.isEmpty { parts.append("What other listeners also play, from \(ListFormatter.localizedString(byJoining: heard)).") }
        if genre { parts.append(heard.isEmpty ? "Artists of the same genre in Apple’s catalogue." : "Then artists of the same genre in Apple’s catalogue.") }
        return parts.joined(separator: " ")
    }
}

/// A similar artist as a poster: their picture, a mark for those the user does not have yet, and a taste of their
/// best-known song.
struct SimilarArtistCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var preview = PreviewPlayer.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var pages: ArtistPageService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let artist: SimilarArtist
    let isNew: Bool
    @State private var song: CatalogueItem?
    @State private var asking = false
    @State private var there = false
    private static let width: CGFloat = 164, height: CGFloat = 214

    var body: some View {
        let on = song.map { preview.current == $0.id } ?? false
        ArtistLink(artist: OnlineArtist(name: artist.name, catalogueId: artist.catalogueId, musicBrainzId: artist.musicBrainzId)) {
            ZStack(alignment: .bottomLeading) {
                ArtistAvatar(name: artist.name, catalogueId: artist.catalogueId, size: Self.height, corner: 0).frame(width: Self.width, height: Self.height)
                LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: UnitPoint(x: 0.5, y: 0.4), endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artist.name).font(.headline).lineLimit(2)
                    Text(on ? (song?.name ?? "") : isNew ? "New to you" : "In your library").font(.caption).opacity(0.85).lineLimit(1)
                }
                .foregroundStyle(.white).padding(12).padding(.trailing, 36)
            }
            .frame(width: Self.width, height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(on ? Theme.accent : .white.opacity(0.14), lineWidth: on ? 3 : 1) }
            .overlay(alignment: .topLeading) {
                if isNew { Image(systemName: "sparkles").font(.footnote.weight(.bold)).foregroundStyle(.white).padding(7).background(Circle().fill(Theme.accent)).padding(10) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(artist.name), \(isNew ? "new to you" : "in your library")")
        }
        .accessibilityIdentifier("similar.\(artist.name)")
        .overlay(alignment: .bottomTrailing) {
            Button { listen() } label: { PreviewMark(on: on, loading: asking || (on && preview.loading), progress: on ? preview.progress : 0, size: 36).frame(width: 48, height: 48).contentShape(Rectangle()) }
                .buttonStyle(.plain).padding(2)
                .accessibilityLabel(on ? "Stop the preview" : "Preview \(artist.name)")
        }
        .scaleEffect(there ? 1 : 0.86).opacity(there ? 1 : 0)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.75)) { there = true } }
        .contextMenu {
            let on = library.isFollowing(artist.name)
            Button { library.setFollowing(artist.name, !on, catalogueId: artist.catalogueId) } label: { Label(on ? "Unfollow Artist" : "Follow Artist", systemImage: on ? "star.slash" : "star") }
        }
    }

    /// Their most popular song, asked for when it is wanted.
    private func listen() {
        if let song { preview.toggle(song); return }
        guard !asking else { return }
        asking = true
        Task {
            let l = await pages.popularSongs(name: artist.name, key: artist.id, catalogueId: artist.catalogueId)
            asking = false
            if let s = l.first(where: { $0.previewURL != nil }) ?? l.first { song = s; preview.toggle(s) }
            else { preview.problem = BatterySaver.isOn ? BatterySaver.Offline().errorDescription : "Apple’s catalogue has no song of \(artist.name) to play." }
        }
    }
}
