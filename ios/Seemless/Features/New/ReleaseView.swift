import SwiftUI
import SeemlessCore

/// The complete page of a release in the catalogue: its songs in order, those in the library playable,
/// the others marked and downloadable.
struct ReleaseView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var pages: ArtistPageService
    @EnvironmentObject var news: NewMusicService
    @EnvironmentObject var availability: DownloadAvailability
    @EnvironmentObject var access: AppleMusicAccess
    @Environment(\.openURL) private var openURL
    let release: CatalogueItem
    @State private var songs: [CatalogueItem] = []
    @State private var problem: String?
    @State private var loading = false
    @State private var shown: CatalogueItem?

    var body: some View {
        let mine = songs.compactMap { news.owned.song($0) }.compactMap { library.track($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header(mine)
                list(mine)
                footer
            }
            .padding(.bottom, 28)
        }
        .themedBackground()
        .navigationTitle(release.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu { CatalogueMenu(item: release) } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Release actions")
            }
        }
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        .task { await load() }
    }

    private func load() async {
        guard songs.isEmpty, !loading, let id = release.albumId else { return }
        guard library.settings.onlineDiscovery else { problem = "Turn on Online Discovery in New to see the songs."; return }
        loading = true; problem = nil
        defer { loading = false }
        do {
            songs = try await pages.songs(ofAlbum: id).sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
            if songs.isEmpty { problem = "Apple’s catalogue does not list the songs of this release." }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func header(_ mine: [Track]) -> some View {
        VStack(spacing: 8) {
            RemoteArtwork(url: release.artwork(pixels: 600), size: 250, corner: 12).shadow(color: .black.opacity(0.25), radius: 16, y: 8)
            Text(release.name).font(.title2.weight(.bold)).multilineTextAlignment(.center).padding(.top, 8)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("release.title")
            if let a = release.artist {
                ArtistLink(artist: OnlineArtist(name: PrimaryArtist.withoutFeaturing(a), catalogueId: release.artistId)) { Text(a).font(.title3).foregroundStyle(Theme.accent) }
            }
            Text([release.releaseFormat, release.genre, release.released].compactMap { $0 }.joined(separator: " · "))
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 14) {
                if !mine.isEmpty {
                    Button { player.play(mine, startAt: 0, shuffle: false) } label: { pill("Play", "play.fill", filled: true) }
                        .accessibilityLabel(mine.count == songs.count ? "Play" : "Play the \(mine.count) songs in your library")
                }
                if mine.count < max(songs.count, 1) {
                    Button { library.pendingDownload = DownloadRequest(release) } label: { pill("Download", "arrow.down", filled: mine.isEmpty) }
                        .accessibilityIdentifier("release.download")
                }
            }
            .padding(.top, 6)
            if let t = offer(mine) { Text(t).font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).accessibilityIdentifier("release.offer") }
            if let u = release.appleMusicURL { Button { openURL(u) } label: { Label("Play in Apple Music", systemImage: "arrow.up.forward.app").font(.subheadline) } }
            if access.ready { AddToAppleMusicButton(item: release).font(.subheadline) }
            if let a = release.artist { FollowButton(name: PrimaryArtist.withoutFeaturing(a), catalogueId: release.artistId, compact: false) }
            if let id = news.owned.album(release) {
                NavigationLink { AlbumDetailView(albumId: id) } label: { Label("Show in Your Library", systemImage: "music.note.house").font(.subheadline) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.vertical, 16)
    }

    /// Says before the tap how much of the release can be downloaded, once every song has been looked up.
    private func offer(_ mine: [Track]) -> String? {
        let open = songs.filter { news.owned.song($0) == nil }, states = open.map { availability[$0] }
        guard !open.isEmpty, !states.contains(where: { $0 == nil }) else { return nil }
        let n = states.filter { $0 == .available }.count
        return n == 0 ? "Not offered as a download. You can play it in Apple Music." : n == open.count ? "Every song is ready to download." : "\(n) of \(open.count) songs are ready to download."
    }

    private func pill(_ text: String, _ symbol: String, filled: Bool) -> some View {
        Label(text, systemImage: symbol).font(.headline)
            .foregroundStyle(filled ? (Theme.isDark ? Color.black : Color.white) : Theme.accent)
            .padding(.horizontal, 22).frame(minHeight: 46)
            .background(Capsule().fill(filled ? (Theme.isDark ? Color.white : Theme.accent) : Theme.surface.opacity(1.6)))
    }

    @ViewBuilder private func list(_ mine: [Track]) -> some View {
        let discs = Array(Set(songs.map { $0.discNumber ?? 1 })).sorted()
        if loading { ProgressView().frame(maxWidth: .infinity).padding(24) }
        if let problem {
            VStack(spacing: 10) {
                Text(problem).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                if library.settings.onlineDiscovery { Button("Try Again") { Task { await load() } } }
            }
            .frame(maxWidth: .infinity).padding(24)
        }
        ForEach(discs, id: \.self) { disc in
            if discs.count > 1 {
                Text("Disc \(disc)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.top, 14)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(songs.filter { ($0.discNumber ?? 1) == disc }) { s in
                row(s, mine)
                Divider().padding(.leading, 52)
            }
        }
    }

    private func row(_ s: CatalogueItem, _ mine: [Track]) -> some View {
        let local = news.owned.song(s)
        return HStack(spacing: 6) {
            Button {
                if let local, let i = mine.firstIndex(where: { $0.id == local }) { player.play(mine, startAt: i, shuffle: false) } else { shown = s }
            } label: {
                HStack(spacing: 12) {
                    Text(s.trackNumber.map(String.init) ?? "–").font(.body.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).lineLimit(1)
                        if let a = s.artist, a != release.artist { Text(a).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    if let ms = s.durationMs { Text(formatTime(ms)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondaryText) }
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityHint(local == nil ? "Not in your library. Shows the song." : "Plays the song")
            }
            .buttonStyle(.plain)
            if local != nil {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).frame(width: 44, height: 44).accessibilityLabel("In your library")
            } else { GetSongButton(item: s) }
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .contextMenu { if local == nil { CatalogueMenu(item: s) } }
    }

    private var footer: some View {
        let ms = songs.compactMap(\.durationMs).reduce(0, +)
        return VStack(alignment: .leading, spacing: 4) {
            if let d = NewMusic.date(release.releaseDate) { Text(d.formatted(date: .long, time: .omitted)) }
            if !songs.isEmpty { Text(AlbumFacts.length(count: songs.count, durationMs: ms)) }
            if let c = release.copyright { Text(c) }
            Text("From Apple’s iTunes catalogue")
        }
        .font(.footnote).foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 16).padding(.top, 18)
    }
}
