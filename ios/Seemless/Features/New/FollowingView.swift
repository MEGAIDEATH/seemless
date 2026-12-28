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
                people(followed, feed)
                if !library.settings.onlineDiscovery { DiscoveryPermission() }
                else {
                    ReleaseMonitorStatus()
                    NewStatus()
                    let recent = feed.recent()
                    if let first = recent.first { hero(first) }
                    if recent.count > 1 {
                        HomeSectionTitle(title: "New Releases", subtitle: "From the artists you follow")
                        ReleaseShelf(items: recent.dropFirst().map { ($0.item, $0.isNew) })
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

    private func people(_ followed: [FollowedArtist], _ feed: FollowingFeed) -> some View {
        let fresh = Set(feed.updates.filter(\.hasNew).map(\.artist.key))
        let order = feed.updates.map(\.artist) + feed.quiet
        let list = order + followed.filter { f in !order.contains { $0.key == f.key } }
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(list) { f in
                    ArtistLink(artist: OnlineArtist(name: f.name, catalogueId: f.catalogueId)) {
                        VStack(spacing: 6) {
                            ArtistAvatar(name: f.name, catalogueId: f.catalogueId, size: 72)
                                .padding(4)
                                .overlay { if fresh.contains(f.key) { Circle().strokeBorder(Theme.accent, lineWidth: 2.5) } }
                            Text(f.name).font(.caption).lineLimit(1).frame(width: 84)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(fresh.contains(f.key) ? "\(f.name), new releases" : f.name)
                    }
                    .accessibilityIdentifier("following.artist.\(f.name)")
                    .contextMenu { Button { library.setFollowing(f.name, false) } label: { Label("Unfollow", systemImage: "star.slash") } }
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(minHeight: 108)
        .padding(.top, 6)
    }

    private func hero(_ r: FollowingFeed.Release) -> some View {
        NavigationLink { ReleaseView(release: r.item) } label: {
            HStack(spacing: 16) {
                RemoteArtwork(url: r.item.artwork(pixels: 600), size: 150, corner: 12)
                VStack(alignment: .leading, spacing: 5) {
                    if r.isNew { NewMark() }
                    Text("LATEST \(r.format.uppercased())").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                    Text(r.item.name).font(.title3.weight(.bold)).lineLimit(3).multilineTextAlignment(.leading)
                    Text(r.item.artist ?? "").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    Text(r.date.formatted(date: .long, time: .omitted)).font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.surface))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("following.latest")
        .padding(.horizontal, 16).padding(.top, 14)
    }

    private func section(_ u: FollowingFeed.Update) -> some View {
        let artist = OnlineArtist(name: u.artist.name, catalogueId: u.artist.catalogueId ?? u.releases.first?.item.artistId)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ArtistLink(artist: artist) {
                    HStack(spacing: 12) {
                        ArtistAvatar(name: u.artist.name, catalogueId: artist.catalogueId, size: 44)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.artist.name).font(.title3.weight(.bold)).lineLimit(1)
                            if let d = u.newest { Text("Last release \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.secondaryText) }
                        }
                    }
                }
                Spacer(minLength: 4)
                FollowButton(name: u.artist.name)
            }
            .padding(.horizontal, 16)
            ReleaseShelf(items: u.releases.map { ($0.item, $0.isNew) }, artist: false, size: 130)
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
        .padding(.top, 26)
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
