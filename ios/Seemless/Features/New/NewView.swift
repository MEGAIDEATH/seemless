import SwiftUI
import SeemlessCore

/// Follow / Following for an artist (stored in the library; New gives followed artists more weight).
struct FollowButton: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let name: String
    var catalogueId: Int? = nil
    var compact = true

    var body: some View {
        let on = library.isFollowing(name)
        Button { library.setFollowing(name, !on, catalogueId: catalogueId) } label: {
            if compact { Image(systemName: on ? "star.fill" : "star") }
            else { Label(on ? "Following" : "Follow", systemImage: on ? "checkmark" : "plus").font(.subheadline.weight(.semibold)) }
        }
        .buttonStyle(.borderless)
        .tint(Theme.accent)
        .accessibilityLabel(on ? "Unfollow \(name)" : "Follow \(name)")
        .accessibilityIdentifier("follow.\(name)")
    }
}

/// New: music you do not have yet. Releases from artists in your library and songs ranked from your
/// listening, looked up in Apple's catalogue (artist names only). Nothing here plays: each item opens
/// in Apple Music, where it can be found or bought.
struct NewView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var service: NewMusicService
    @Binding var path: NavigationPath
    @State private var shown: CatalogueItem?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !library.settings.onlineDiscovery { permission }
                else if library.tracks.isEmpty && library.store.followedArtists.isEmpty { note("Import music or follow artists to get recommendations.") }
                else { content }
            }
            .pageDestinations()
            .navigationTitle("New")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { DownloadsLink() }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink { FollowedArtistsView() } label: { Image(systemName: "star.circle") }
                        .accessibilityLabel("Followed Artists")
                }
            }
            .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        }
        .onAppear { service.refresh() }
        .onChange(of: library.settings.onlineDiscovery) { on in if on { service.refresh(force: true) } else { service.cancel() } }
    }

    private var permission: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 48)).foregroundStyle(Theme.accent)
            Text("Discover New Music").font(.title3.weight(.semibold))
            Text("Seemless works out on this iPhone which artists you listen to, then looks up their releases and songs in Apple’s iTunes catalogue. Only artist names are sent: never your history, files or lyrics.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 28)
            Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("new.enable")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedBackground()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity).themedBackground()
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                status
                if !service.newReleases.isEmpty {
                    HomeSectionTitle(title: "New Releases", subtitle: "From artists in your library, out in the last four months")
                    releaseShelf(service.newReleases)
                }
                if !service.songs.isEmpty {
                    HomeSectionTitle(title: "Songs You Might Like", subtitle: "Not in your library")
                    LazyVStack(spacing: 0) {
                        ForEach(service.songs) { p in
                            HStack(spacing: 4) {
                                Button { shown = p.song } label: { CatalogueRow(item: p.song, reason: p.reason) }.buttonStyle(.plain)
                                DownloadButton(what: p.song.name) { DownloadRequest(p.song) }
                            }
                            Divider().padding(.leading, 84)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if !service.earlierReleases.isEmpty {
                    HomeSectionTitle(title: "Earlier This Year", subtitle: "Released four to twelve months ago")
                    releaseShelf(service.earlierReleases)
                }
                if case .ready = service.phase, service.newReleases.isEmpty, service.songs.isEmpty, service.earlierReleases.isEmpty {
                    note("Nothing new was found for your artists. Listen more, or follow artists, and check again later.")
                }
                if let u = service.updatedAt {
                    Text("Updated \(u.formatted(.relative(presentation: .named))) · from Apple’s iTunes catalogue")
                        .font(.caption).foregroundStyle(Theme.secondaryText).padding(16)
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable { service.refresh(force: true) }
        .themedBackground()
    }

    @ViewBuilder private var status: some View {
        switch service.phase {
        case .working(let d, let t):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(d), total: Double(max(t, 1)))
                Text("Looking up \(t) artists…").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .padding(16)
            .accessibilityElement(children: .combine)
        case .failed(let m):
            Label(m, systemImage: "wifi.exclamationmark").font(.subheadline).foregroundStyle(Theme.secondaryText).padding(16)
        default: EmptyView()
        }
    }

    private func releaseShelf(_ list: [NewMusic.Release]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(list) { r in
                    Button { shown = r.album } label: { ReleaseCell(release: r) }.buttonStyle(.plain)
                        .overlay(alignment: .topTrailing) { DownloadButton(what: r.album.name, onArtwork: true) { DownloadRequest(r.album) } }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

private struct ReleaseCell: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let release: NewMusic.Release
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RemoteArtwork(url: release.album.artwork(pixels: 400), size: 160)
            Text(release.album.name).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(release.album.artist ?? "").font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            Text([release.format, release.date?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(width: 160, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct CatalogueRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let item: CatalogueItem
    var reason: String? = nil
    var body: some View {
        HStack(spacing: 12) {
            RemoteArtwork(url: item.artwork(pixels: 200), size: 56, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text([item.artist, item.album].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
                if let reason { Text(reason).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Everything the catalogue says about a song or album, with Open in Apple Music and Follow.
struct CatalogueDetailSheet: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    let item: CatalogueItem
    @State private var download: DownloadRequest?

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                Section {
                    HStack(spacing: 14) {
                        RemoteArtwork(url: item.artwork(pixels: 600), size: 110, corner: 10)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.headline)
                            if let a = item.artist { Text(a).foregroundStyle(Theme.secondaryText) }
                            if item.kind == .track, let al = item.album { Text(al).font(.subheadline).foregroundStyle(Theme.secondaryText) }
                        }
                    }
                    Label("Not in your library", systemImage: "icloud").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Section("Details") {
                    if let d = NewMusic.date(item.releaseDate) { LabeledContent("Released", value: d.formatted(date: .long, time: .omitted)) }
                    if let g = item.genre { LabeledContent("Genre", value: g) }
                    if let n = item.trackNumber { LabeledContent("Track", value: item.trackCount.map { "\(n) of \($0)" } ?? "\(n)") }
                    if item.kind == .album, let n = item.trackCount { LabeledContent("Songs", value: "\(n)") }
                    if let ms = item.durationMs { LabeledContent("Length", value: formatTime(ms)) }
                    if let e = item.explicit { LabeledContent("Explicit", value: e ? "Yes" : "No") }
                }
                Section {
                    Button { download = DownloadRequest(item) } label: { Label("Download…", systemImage: "arrow.down.circle") }
                        .accessibilityIdentifier("catalogue.download")
                    if let u = (item.albumURL ?? item.trackURL).flatMap(URL.init(string:)) {
                        Button { openURL(u) } label: { Label(item.albumURL != nil ? "Open Album in Apple Music" : "Open in Apple Music", systemImage: "arrow.up.forward.app") }
                    }
                    if let a = item.artist { FollowButton(name: a, catalogueId: item.artistId, compact: false) }
                }
            }
            .sheet(item: $download) { DownloadSheet(request: $0) }
            .navigationTitle(item.kind == .album ? "Release" : "Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The artists you follow, with Unfollow.
struct FollowedArtistsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        let list = library.store.followedArtists.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        ThemedList(grouped: true) {
            if list.isEmpty {
                Text("Follow artists from their page or from New. Followed artists count more in your recommendations.").foregroundStyle(Theme.secondaryText)
            }
            ForEach(list) { f in
                HStack {
                    Text(f.name)
                    Spacer()
                    DownloadButton(what: f.name) { DownloadRequest(artist: f.name, catalogueId: f.catalogueId) }
                    FollowButton(name: f.name, compact: false)
                }
            }
            .onDelete { for i in $0 { library.setFollowing(list[i].name, false) } }
        }
        .navigationTitle("Followed Artists")
    }
}
