import SwiftUI
import SeemlessCore

/// Where Home can lead: the Account page, and from there Recap and Settings (deep links use these).
enum HomeRoute: Hashable { case account, recap, milestones, settings, loops }

/// Home: Top Picks for You, Recently Played, For You and what this time of day usually sounds like.
/// The avatar at the top right opens Account.
struct HomeView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var mixes: MixService
    @EnvironmentObject var collections: PersonalCollections
    @Binding var path: NavigationPath
    @StateObject private var picks = TopPicksModel()
    @StateObject private var habits = HabitShelfModel()
    @State private var importing = false
    @State private var receiving = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.tracks.isEmpty { empty } else { content }
            }
            .navigationTitle("Home")
            .homeTitleBesideAvatar()
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink(value: HomeRoute.account) { ProfileAvatar(size: 34) }
                        .accessibilityLabel("Account")
                        .accessibilityIdentifier("home.account")
                }
            }
            .pageDestinations()
            .accountDestinations()
            .fileImporter(isPresented: $importing, allowedContentTypes: LibraryView.importTypes, allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { library.importChosen(urls) }
            }
        }
        .sheet(isPresented: $receiving) { ReceiveView(importer: library.archives) }
        .onAppear { refreshPicks() }
        .onChange(of: library.index.generation) { _ in refreshPicks() }
        .onChange(of: library.historyVersion) { _ in refreshPicks() }
        .onChange(of: mixes.feed.mixes.map(\.id)) { _ in refreshPicks() }
        .onChange(of: library.playlists) { _ in refreshPicks() }
    }

    private func refreshPicks() {
        habits.refresh(library)
        picks.refresh(TopPicks.Input(albums: Array(library.index.albums.values), artists: Array(library.index.artists.values), playlists: library.playlists,
                                     mixes: mixes.preferences.enabled ? mixes.feed.mixes : [], tracks: library.index.tracks, history: library.history.records))
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "infinity").font(.system(size: 54)).foregroundStyle(Theme.accent)
            Text("Welcome to Seemless").font(.title3.weight(.semibold))
            Text("Import your music, as songs or as a ZIP file, to see picks, mixes and what you played here.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 32)
            Button { importing = true } label: { Label("Import Songs", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
            ReceiveButton(receiving: $receiving)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedBackground()
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !picks.picks.isEmpty {
                    HomeSectionTitle(title: "Top Picks for You")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(picks.picks) { p in TopPickCard(pick: p) }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                let played = recentlyPlayedAlbums
                if !played.isEmpty {
                    HomeSectionTitle(title: "Recently Played") {
                        TrackListView(title: "Recently Played", tracks: library.recentlyPlayed(limit: 100))
                    }
                    .accessibilityIdentifier("home.recentlyPlayed")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(played) { a in
                                NavigationLink { AlbumDetailView(albumId: a.id) } label: { AlbumCell(album: a).frame(width: 150) }
                                    .buttonStyle(.plain).contextMenu { AlbumMenu(album: a) }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                if mixes.preferences.enabled && !mixes.feed.mixes.isEmpty {
                    HomeSectionTitle(title: "For You") { ForYouView() }
                        .accessibilityIdentifier("home.forYou")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            if !collections.rotationEntries.isEmpty {
                                NavigationLink { RotationView() } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        RotationArtwork(tracks: collections.rotation, size: 150, corner: 10)
                                        Text(Rotation.name).font(.subheadline.weight(.medium)).frame(width: 150, alignment: .leading)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("home.rotation")
                            }
                            ForEach(mixes.feed.mixes.prefix(8)) { m in
                                NavigationLink { MixDetailView(mixId: m.id) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        MixArtwork(trackIds: m.trackIds, size: 150)
                                        Text(m.title).font(.subheadline.weight(.medium)).lineLimit(2).frame(width: 150, alignment: .leading)
                                    }
                                }
                                .buttonStyle(.plain)
                                .contextMenu { MixMenu(mix: m) }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                } else if !mixes.preferences.enabled {
                    HomeSectionTitle(title: "For You") { ForYouView() }
                        .accessibilityIdentifier("home.forYou")
                    Text("Personalised mixes are off. Turn them on in For You.").font(.subheadline).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16)
                }
                if let habit = habitSection {
                    HomeSectionTitle(title: habit.title, subtitle: habit.subtitle)
                    trackShelf(habit.tracks)
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
    }

    private func trackShelf(_ tracks: [Track]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(tracks) { t in
                    Button { player.play(tracks, startAt: tracks.firstIndex(of: t) ?? 0, shuffle: false) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ArtworkImage(trackId: t.id, size: 120, corner: 8)
                            Text(t.title).font(.caption).lineLimit(1).frame(width: 120, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenu(track: t) }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    /// "Your Morning Music" etc.: what this time of day usually sounds like (once there is enough history).
    /// The sections are worked out off the main thread when the history changes; only the pick by hour happens here.
    private var habitSection: (title: String, subtitle: String, tracks: [Track])? {
        let part = "part:" + DayPart.of(hour: Calendar.current.component(.hour, from: Date())).rawValue
        guard let s = habits.sections.first(where: { $0.key == part }) else { return nil }
        let tracks = s.trackIds.compactMap { library.track($0) }
        return tracks.count >= 3 ? (s.title, s.subtitle, tracks) : nil
    }

    /// Albums by when one of their songs was last played (real play dates only).
    private var recentlyPlayedAlbums: [AlbumSummary] { habits.recentAlbums(library.index) }
}

/// A Home section title; with a destination it becomes a link with a chevron.
struct HomeSectionTitle<Destination: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let title: String
    var subtitle: String? = nil
    let destination: (() -> Destination)?

    init(title: String, subtitle: String? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title; self.subtitle = subtitle; self.destination = destination
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let destination {
                NavigationLink { destination() } label: {
                    HStack(spacing: 4) {
                        Text(title).font(.title2.weight(.bold))
                        Image(systemName: "chevron.right").font(.headline.weight(.bold)).foregroundStyle(Theme.secondaryText)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
            } else {
                Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            }
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 26).padding(.bottom, 10)
    }
}

extension HomeSectionTitle where Destination == EmptyView {
    init(title: String, subtitle: String? = nil) { self.title = title; self.subtitle = subtitle; self.destination = nil }
}

/// Home's listening-habit sections, worked out on a background queue once per change of the history
/// (and once a day), and its Recently Played albums, sorted once per library index. Home used to run
/// the pattern analysis over the whole history inside its body, several times at every song change.
final class HabitShelfModel: ObservableObject {
    @Published private(set) var sections: [ContextualSection] = []
    private var key = "", generation = 0
    private var albumsGeneration = -1, albums: [AlbumSummary] = []

    func refresh(_ library: LibraryModel) {
        let day = Int(Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86_400
        let records = library.history.records
        let k = "\(day)|\(library.historyVersion)|\(records.count)"
        guard k != key else { return }
        key = k
        generation += 1
        let gen = generation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let entries = records.compactMap { r in
                r.localTrackId.map { HistoryEntry(trackId: $0, timestamp: r.startedAt, offsetSeconds: r.utcOffsetSeconds, listenedMs: r.listenedMs, completed: r.completed, skipped: r.skipped) }
            }
            let result = ListeningPatternAnalyzer().analyze(entries, now: Int64(Date().timeIntervalSince1970 * 1000))
            let found: [ContextualSection]
            if case .ready(let s) = result { found = s } else { found = [] }
            DispatchQueue.main.async { if let self, self.generation == gen, self.sections != found { self.sections = found } }
        }
    }

    /// Albums by when one of their songs was last played (real play dates only), newest first.
    func recentAlbums(_ index: LibraryIndex) -> [AlbumSummary] {
        if index.generation != albumsGeneration {
            albumsGeneration = index.generation
            let played = index.albums.values.filter { $0.lastPlayedAt != nil }
            albums = Array(played.sorted { $0.lastPlayedAt! > $1.lastPlayedAt! }.prefix(10))
        }
        return albums
    }
}

/// Computes the picks away from the main thread; the last request wins.
final class TopPicksModel: ObservableObject {
    @Published private(set) var picks: [TopPicks.Pick] = []
    private var generation = 0
    private var lastDay = -1, lastKey = ""

    func refresh(_ input: TopPicks.Input) {
        let day = Int(Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86_400
        // the same library, history and day give the same picks: nothing to do
        let key = "\(day)|\(input.albums.count)|\(input.artists.count)|\(input.history.count)|\(input.playlists.map { "\($0.id)\($0.trackIds.count)\($0.favorite)" })|\(input.mixes.map(\.id))"
        if key == lastKey { return }
        lastKey = key; lastDay = day
        generation += 1
        let gen = generation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = TopPicks.pick(input)
            DispatchQueue.main.async { if let self, self.generation == gen { self.picks = result } }
        }
    }
}

/// A large Top Picks card: the artwork on a colour taken from it, the reason, the name and what it is.
struct TopPickCard: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var mixes: MixService
    let pick: TopPicks.Pick
    @State private var palette: ArtworkPalette?
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let width: CGFloat = 250

    var body: some View {
        if let item = resolved {
            NavigationLink { item.destination } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        if let ids = item.mosaic { MixArtwork(trackIds: ids, size: Self.width - 28) }
                        else { ArtworkImage(trackId: item.artwork, size: Self.width - 28, corner: pick.kind == .artist ? (Self.width - 28) / 2 : 10) }
                    }
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                    .padding(14)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pick.reason).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        Text(item.title).font(.headline).foregroundStyle(.white).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        Text(item.subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                    }
                    .padding(.horizontal, 14).padding(.bottom, 16)
                    Spacer(minLength: 0)
                }
                .frame(width: Self.width)
                .frame(minHeight: Self.width + 92, alignment: .top)
                .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(item.title), \(item.subtitle). \(pick.reason)")
            .accessibilityIdentifier("topPick.\(pick.id)")
            .task(id: item.artwork) { loadPalette(item.artwork) }
        }
    }

    private var background: some ShapeStyle {
        let p = palette ?? .fallback
        let top = Color(red: p.primary.r, green: p.primary.g, blue: p.primary.b).mix(.black, 0.35)
        let bottom = Color(red: p.deep.r, green: p.deep.g, blue: p.deep.b)
        return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }

    private func loadPalette(_ id: UUID?) {
        guard let id, library.hasPicture(id) else { palette = .fallback; return }
        let key = "\(id.uuidString)#\(library.artworkStore.revision(id))"
        if let p = PaletteCache.shared.cached(key) { palette = p; return }
        library.artworkStore.load(id, maxPixel: 96) { img in palette = PaletteCache.shared.palette(for: img, key: key) }
    }

    private struct Resolved {
        let title: String, subtitle: String, artwork: UUID?, mosaic: [UUID]?
        let destination: AnyView
    }

    private var resolved: Resolved? {
        let index = library.index
        switch pick.kind {
        case .album:
            guard let a = index.albums[AlbumID(pick.itemId)] else { return nil }
            return Resolved(title: a.title, subtitle: ["Album", a.artist].joined(separator: " · "), artwork: a.artworkTrackId, mosaic: nil,
                            destination: AnyView(AlbumDetailView(albumId: a.id)))
        case .artist:
            guard let a = index.artists[ArtistID(pick.itemId)] else { return nil }
            return Resolved(title: a.name, subtitle: "Artist · \(a.trackIds.count) songs", artwork: a.artworkTrackId, mosaic: nil,
                            destination: AnyView(ArtistPage(artistId: a.id)))
        case .playlist:
            guard let p = library.playlists.first(where: { $0.id.uuidString == pick.itemId }) else { return nil }
            let arts = library.playlistArtwork(p)
            return Resolved(title: p.name, subtitle: "Playlist · \(PlaylistCard.count(p))", artwork: arts.first, mosaic: arts.count == 4 ? p.trackIds : nil,
                            destination: AnyView(PlaylistDetailView(playlistId: p.id)))
        case .mix:
            guard let m = mixes.feed.mixes.first(where: { $0.id == pick.itemId }) else { return nil }
            return Resolved(title: m.title, subtitle: m.subtitle.isEmpty ? "Mix" : m.subtitle, artwork: m.trackIds.first, mosaic: m.trackIds,
                            destination: AnyView(MixDetailView(mixId: m.id)))
        }
    }
}

extension View {
    /// Account and what it leads to, for each tab with the avatar.
    func accountDestinations() -> some View {
        navigationDestination(for: HomeRoute.self) { route in
            switch route {
            case .account: AccountView()
            case .recap: RecapView(embedded: true)
            case .milestones: MilestonesView()
            case .settings: SettingsView()
            case .loops: LoopsView()
            }
        }
    }
    /// iOS 17 and later: the large title on the same line as the avatar, as in the design.
    @ViewBuilder func homeTitleBesideAvatar() -> some View {
        if #available(iOS 17.0, *) { self.toolbarTitleDisplayMode(.inlineLarge) } else { self }
    }
}
