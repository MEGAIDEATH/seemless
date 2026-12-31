import SwiftUI
import SeemlessCore

/// Following: only what followed artists have released. What came out since the last visit is marked NEW
/// and comes first. Everything shown is in Apple's catalogue; nothing is made up for artists without news.
struct FollowingView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var service: NewMusicService
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var releases: ReleaseMonitorService
    @Binding var shown: CatalogueItem?

    var body: some View {
        let followed = library.store.followedArtists
        let feed = service.following
        VStack(alignment: .leading, spacing: 0) {
            if followed.isEmpty { FollowSuggestions() }
            else {
                let recent = feed.recent()
                FollowingOrbit(artists: ordered(followed, feed), fresh: Set(feed.updates.filter(\.hasNew).map(\.artist.key)), latest: library.settings.onlineDiscovery ? recent.first : nil)
                if !library.settings.onlineDiscovery { DiscoveryPermission() }
                else {
                    ReleaseMonitorStatus()
                    NewStatus()
                    if recent.count > 1 {
                        HomeSectionTitle(title: "Release River", subtitle: "Everything your artists put out lately, newest first")
                        ReleaseRiver(items: recent)
                    }
                    ForEach(feed.updates) { section($0) }
                    if case .ready = service.phase, !feed.quiet.isEmpty {
                        Text("No releases found for \(ListFormatter.localizedString(byJoining: feed.quiet.map(\.name))).")
                            .font(.footnote).foregroundStyle(Theme.secondaryText).padding(16)
                    }
                }
            }
        }
        .animation(.default, value: followed.map(\.key))
    }

    /// Those with something new first.
    private func ordered(_ followed: [FollowedArtist], _ feed: FollowingFeed) -> [FollowedArtist] {
        let order = feed.updates.map(\.artist) + feed.quiet
        return order + followed.filter { f in !order.contains { $0.key == f.key } }
    }

    /// An artist's stage: their picture as light behind their name, releases and songs.
    private func section(_ u: FollowingFeed.Update) -> some View {
        let artist = OnlineArtist(name: u.artist.name, catalogueId: u.artist.catalogueId ?? u.releases.first?.item.artistId)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ArtistLink(artist: artist) {
                    HStack(spacing: 14) {
                        ArtistAvatar(name: u.artist.name, catalogueId: artist.catalogueId, size: 64)
                            .overlay { Circle().strokeBorder(u.hasNew ? Theme.accent : .white.opacity(0.35), lineWidth: 2) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.artist.name).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                            if let d = u.newest { Text("Last release \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.secondaryText) }
                        }
                    }
                }
                Spacer(minLength: 4)
                FollowButton(name: u.artist.name)
            }
            .padding(.horizontal, 16)
            ReleaseShelf(items: u.releases.map { ($0.item, $0.isNew) }, artist: false, size: 130)
                .mask(Rectangle().padding(.horizontal, 8))
            if !u.songs.isEmpty {
                VStack(spacing: 0) {
                    ForEach(u.songs) { s in
                        SongEntryRow(entry: SongEntry(id: s.id, title: s.name, subtitle: [s.album, s.released].compactMap { $0 }.joined(separator: " · "), local: service.owned.song(s), item: s),
                                     play: { player.play([$0], startAt: 0, shuffle: false) }, open: { shown = $0 })
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 16)
        .background {
            GeometryReader { g in
                SoftLight(size: g.size) { ArtistAvatar(name: u.artist.name, catalogueId: artist.catalogueId, size: $0, corner: 0) }.opacity(0.38)
                    .overlay(LinearGradient(colors: [.clear, themeObserver.palette.background.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 8)
            .accessibilityHidden(true)
        }
        .padding(.top, 22)
    }
}

/// A picture as light: blurred while it is small and then enlarged, which costs the graphics chip a fraction of blurring
/// it at full size and looks the same.
private struct SoftLight<Picture: View>: View {
    let size: CGSize
    @ViewBuilder let picture: (CGFloat) -> Picture
    private let small: CGFloat = 48
    init(size: CGSize, @ViewBuilder picture: @escaping (CGFloat) -> Picture) { self.size = size; self.picture = picture }
    var body: some View {
        picture(small).frame(width: small, height: small).blur(radius: 6, opaque: true).drawingGroup(opaque: true)
            .scaleEffect(max(size.width, size.height) / small)
            .frame(width: size.width, height: size.height).clipped()
    }
}

/// The followed artists circling the newest release, in its light. Those with something new glow. The circle turns
/// slowly; with Reduce Motion, Low Power Mode or Battery Saver it stands still.
private struct FollowingOrbit: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var motion = MotionEnvironment.shared
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let artists: [FollowedArtist]
    let fresh: Set<String>
    let latest: FollowingFeed.Release?
    @State private var visible = false
    @State private var width: CGFloat = 0
    @State private var arrived = false
    private static let seats = 8, height: CGFloat = 372, turn = 150.0

    var body: some View {
        let around = Array(artists.prefix(Self.seats)), rest = Array(artists.dropFirst(Self.seats))
        let policy = motion.policy(reduceMotion: reduceMotion, visible: visible)
        VStack(spacing: 6) {
            ZStack {
                orbitLines
                TimelineView(.animation(minimumInterval: policy.frameInterval(preferred: 20), paused: !policy.allowsContinuous)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    ZStack {
                        centre
                        ForEach(Array(around.enumerated()), id: \.element.key) { i, f in seat(f, i, of: around.count, t: policy.allowsContinuous ? t : 0) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: Self.height)
            if let latest { caption(latest) }
            if !rest.isEmpty { row(rest) }
        }
        .padding(.bottom, 10)
        .background(alignment: .top) { light }
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $0 } })
        .onAppear { visible = true; withAnimation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.72)) { arrived = true } }
        .onDisappear { visible = false }
    }

    private var radii: CGSize { CGSize(width: max(110, min(width / 2 - 46, 210)), height: 132) }

    /// The colours of the newest release, fading into the page.
    private var light: some View {
        ZStack {
            if let u = latest?.item.artwork(pixels: 600) { SoftLight(size: CGSize(width: max(width, 1), height: Self.height + 110)) { RemoteArtwork(url: u, size: $0, corner: 0) }.opacity(0.7) }
            else { RadialGradient(colors: [Theme.accent.opacity(0.45), .clear], center: .center, startRadius: 0, endRadius: 240) }
        }
        .frame(width: max(width, 1), height: Self.height + 110).clipped()
        .mask(LinearGradient(colors: [.black, .black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }

    private var orbitLines: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Ellipse().strokeBorder(.primary.opacity(0.16 - Double(i) * 0.05), style: StrokeStyle(lineWidth: 1, dash: i == 0 ? [] : [2, 7]))
                    .frame(width: 2 * radii.width + CGFloat(i) * 44, height: 2 * radii.height + CGFloat(i) * 44)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var centre: some View {
        if let latest {
            ZoomLink { ReleaseView(release: latest.item) } label: {
                RemoteArtwork(url: latest.item.artwork(pixels: 600), size: 148, corner: 20).zoomCover(20)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                    .scaleEffect(arrived ? 1 : 0.7)
                    .accessibilityLabel("Latest: \(latest.item.name), \(latest.item.artist ?? "")")
            }
            .buttonStyle(.plain).accessibilityIdentifier("following.latest").zIndex(1)
        } else {
            VStack(spacing: 4) {
                Image(systemName: "star.fill").font(.title).foregroundStyle(Theme.accent)
                Text("\(artists.count)").font(.largeTitle.weight(.bold))
                Text(artists.count == 1 ? "artist" : "artists").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func seat(_ f: FollowedArtist, _ i: Int, of n: Int, t: Double) -> some View {
        let angle = 2 * Double.pi * (Double(i) / Double(max(n, 1)) + (t / Self.turn).truncatingRemainder(dividingBy: 1)) - Double.pi / 2
        // the lower half of the circle is nearer
        let near = (sin(angle) + 1) / 2, out: CGFloat = arrived ? 1 : 0.35
        return person(f, size: 58)
            .scaleEffect(0.84 + 0.22 * near)
            .opacity(arrived ? 1 : 0)
            .offset(x: CGFloat(cos(angle)) * radii.width * out, y: CGFloat(sin(angle)) * radii.height * out)
            .zIndex(near > 0.5 ? 2 : 0)
    }

    private func person(_ f: FollowedArtist, size: CGFloat) -> some View {
        let new = fresh.contains(f.key)
        return ArtistLink(artist: OnlineArtist(name: f.name, catalogueId: f.catalogueId)) {
            VStack(spacing: 4) {
                ArtistAvatar(name: f.name, catalogueId: f.catalogueId, size: size)
                    .overlay { Circle().strokeBorder(new ? Theme.accent : .white.opacity(0.4), lineWidth: new ? 3 : 1) }
                    .shadow(color: new ? Theme.accent.opacity(0.9) : .black.opacity(0.25), radius: new ? 10 : 5)
                Text(f.name).font(.caption2.weight(.semibold)).lineLimit(1).frame(maxWidth: 84)
                    .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(themeObserver.palette.background.opacity(0.55)))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(new ? "\(f.name), new releases" : f.name)
        }
        .accessibilityIdentifier("following.artist.\(f.name)")
        .contextMenu { Button { library.setFollowing(f.name, false) } label: { Label("Unfollow", systemImage: "star.slash") } }
    }

    private func caption(_ r: FollowingFeed.Release) -> some View {
        NavigationLink { ReleaseView(release: r.item) } label: {
            VStack(spacing: 3) {
                HStack(spacing: 6) { if r.isNew { NewMark() }; Text("LATEST \(r.format.uppercased())").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent) }
                Text(r.item.name).font(.title2.weight(.bold)).lineLimit(2).multilineTextAlignment(.center)
                Text([r.item.artist, r.date.formatted(date: .long, time: .omitted)].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            .padding(.horizontal, 24).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }

    private func row(_ l: [FollowedArtist]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) { ForEach(l) { person($0, size: 58) } }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(minHeight: 104)
    }
}

/// Recent releases on a line of time: albums are large, singles small, and what is new since the last visit glows.
private struct ReleaseRiver: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let items: [FollowingFeed.Release]

    var body: some View {
        let l = items.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(l) { r in
                    ZoomLink { ReleaseView(release: r.item) } label: { stop(r) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("release.\(r.item.name)")
                        .contextMenu { CatalogueMenu(item: r.item) }
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func stop(_ r: FollowingFeed.Release) -> some View {
        let size: CGFloat = r.format == "Single" ? 108 : r.format == "EP" ? 128 : 152
        return VStack(spacing: 8) {
            RemoteArtwork(url: r.item.artwork(pixels: 600), size: size, corner: 12).zoomCover(12)
                .shadow(color: r.isNew ? Theme.accent.opacity(0.7) : .black.opacity(0.25), radius: r.isNew ? 12 : 7, y: 4)
                .overlay(alignment: .topLeading) { if r.isNew { NewMark().padding(8) } }
                .frame(height: 160, alignment: .bottom)
            ZStack {
                Rectangle().fill(LinearGradient(colors: [Theme.accent.opacity(0.7), Theme.accent.opacity(0.25)], startPoint: .leading, endPoint: .trailing)).frame(height: 2)
                Circle().fill(r.isNew ? Theme.accent : themeObserver.palette.background).frame(width: 12, height: 12).overlay(Circle().strokeBorder(Theme.accent, lineWidth: 2))
            }
            VStack(spacing: 2) {
                Text(r.date.formatted(.dateTime.day().month(.abbreviated))).font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                Text(r.item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(r.item.artist ?? "").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                Text(r.format).font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 8)
        }
        .frame(width: 168)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Nobody is followed yet: the artists played most, each a tap away from being followed.
private struct FollowSuggestions: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        let top = library.index.artists.values.filter { $0.id.raw != "unknown-artist" && !PrimaryArtist.isCompilation($0.name) }
            .sorted { ($0.playCount, $0.favoriteCount, $1.name) > ($1.playCount, $1.favoriteCount, $0.name) }.prefix(9)
        VStack(spacing: 14) {
            Image(systemName: "person.2.crop.square.stack").font(.system(size: 46)).foregroundStyle(Theme.accent)
            Text("Follow Your Artists").font(.title2.weight(.bold))
            Text("Follow the artists you care about, and their new albums, singles and songs appear here.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 28)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 14)], spacing: 20) {
                ForEach(Array(top)) { a in
                    VStack(spacing: 8) {
                        ArtistLink(artist: OnlineArtist(name: a.name)) {
                            VStack(spacing: 6) {
                                ArtistAvatar(name: a.name, size: 88)
                                Text(a.name).font(.subheadline).lineLimit(1)
                            }
                        }
                        FollowButton(name: a.name, compact: false)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
        .accessibilityIdentifier("following.empty")
    }
}
