import SwiftUI
import UIKit
import SeemlessCore

/// Whose Apple Music links the user wants to see together.
struct LinkRequest: Identifiable {
    enum Subject { case artist(OnlineArtist), album(CatalogueItem) }
    let id = UUID()
    let subject: Subject
    var name: String { switch subject { case .artist(let a): return a.name; case .album(let i): return i.name } }
}

/// Copies Apple Music addresses. Where a song or album of the library has none yet, Apple's catalogue is asked.
@MainActor enum AppleMusicLinks {
    static func copy(_ s: String) {
        UIPasteboard.general.string = s
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func copy(_ i: CatalogueItem, library: LibraryModel) {
        if let u = i.appleMusicLink { copy(u); return }
        find(i.name, library) {
            switch i.kind {
            case .track: return try await Catalogue.shared.tracks.complete(i)?.appleMusicLink
            case .album: return try await Catalogue.shared.albums.find(title: i.name, artist: i.artist ?? "")?.appleMusicLink
            case .artist: return try await Catalogue.shared.artists.identifier(i.name).map { AppleMusicLinkList.address("artist", $0, Catalogue.shared.country) }
            }
        }
    }

    static func copy(_ t: Track, library: LibraryModel) {
        copy(item(t), library: library)
    }

    /// The catalogue's song, as far as the library's song knows it.
    static func item(_ t: Track) -> CatalogueItem {
        var i = CatalogueItem(kind: .track, name: t.title)
        i.artist = t.artist ?? t.albumArtist; i.album = t.album; i.durationMs = t.durationMs; i.trackNumber = t.trackNumber
        i.trackId = t.catalogue?.trackId; i.trackURL = t.catalogue?.trackURL; i.country = Catalogue.shared.country
        return i
    }

    static func copy(_ a: AlbumSummary, library: LibraryModel) { copy(item(a, library), library: library) }

    /// The catalogue's album, as far as the songs know it.
    static func item(_ a: AlbumSummary, _ library: LibraryModel) -> CatalogueItem {
        let known = library.index.tracks(a.trackIds).lazy.compactMap(\.catalogue)
        var i = CatalogueItem(kind: .album, name: a.title)
        i.artist = a.artist; i.albumId = known.compactMap(\.albumId).first; i.albumURL = known.compactMap(\.albumURL).first; i.country = Catalogue.shared.country
        return i
    }

    static func copy(_ a: OnlineArtist, library: LibraryModel) {
        var i = CatalogueItem(kind: .artist, name: a.name)
        i.artistId = a.catalogueId; i.country = Catalogue.shared.country
        copy(i, library: library)
    }

    private static func find(_ name: String, _ library: LibraryModel, _ ask: @escaping () async throws -> String?) {
        guard library.settings.onlineDiscovery else {
            library.notice = "Turn on Online Discovery in New, so that Seemless can look up the link of “\(name)” in Apple’s catalogue."; return
        }
        Task { @MainActor in
            do {
                if let u = try await ask() { copy(u) } else { library.notice = "Apple’s catalogue does not know “\(name)”." }
            } catch { library.notice = "The link of “\(name)” could not be looked up. \(error.localizedDescription)" }
        }
    }
}

/// "Copy Apple Music Link" for something of the catalogue.
struct CopyLinkButton: View {
    @EnvironmentObject var library: LibraryModel
    let item: CatalogueItem
    var title = "Copy Apple Music Link"
    var body: some View {
        Button { AppleMusicLinks.copy(item, library: library) } label: { Label(title, systemImage: "link") }.accessibilityIdentifier("link.copy")
    }
}

/// The link of an artist, and the links of their whole catalogue.
struct ArtistLinkButtons: View {
    @EnvironmentObject var library: LibraryModel
    let artist: OnlineArtist
    var body: some View {
        Button { AppleMusicLinks.copy(artist, library: library) } label: { Label("Copy Apple Music Link", systemImage: "link") }
        Button { library.pendingLinks = LinkRequest(subject: .artist(artist)) } label: { Label("Links of All Albums and Songs…", systemImage: "list.bullet") }
            .accessibilityIdentifier("artist.links")
    }
}

/// An artist's releases, or an album's songs, as Apple Music links: to copy, or as a CSV table for the computer.
/// It starts with what is not in the library. The table goes to iOS's share sheet; Seemless keeps no copy of it.
struct LinksView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var news: NewMusicService
    @Environment(\.dismiss) private var dismiss
    let request: LinkRequest
    @State private var all: [CatalogueItem] = []
    @State private var artistLink: String?
    @State private var cut = false
    @State private var left = Set<String>()
    @State private var missingOnly = true
    @State private var bySong = false
    @State private var problem: String?
    @State private var loading = false
    @State private var progress: Double?
    @State private var work: Task<Void, Never>?
    @State private var copied = false
    @State private var table: ShareItem?

    var body: some View {
        let rows = all.filter { !missingOnly || presence($0) != .whole }
        let chosen = rows.filter { !left.contains($0.id) }
        NavigationStack {
            ThemedList(grouped: true) {
                if !library.settings.onlineDiscovery {
                    Section { Button("Turn On Online Discovery") { library.settings.onlineDiscovery = true } } footer: { Text("The links are looked up in Apple’s catalogue. Only the names of the artist and the album are sent.") }
                } else {
                    options
                    list(rows, chosen)
                }
            }
            .navigationTitle(request.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) { if !all.isEmpty { buttons(chosen) } }
        }
        .task(id: library.settings.onlineDiscovery) { await load() }
        .onDisappear { work?.cancel() }
        .onChange(of: chosen.map(\.id)) { _ in copied = false }
        .onChange(of: bySong) { _ in copied = false }
        .sheet(item: $table) { ShareSheet(items: [$0.url]) }
    }

    private var isArtist: Bool { if case .artist = request.subject { return true }; return false }

    private var options: some View {
        Section {
            switch request.subject {
            case .artist: if let artistLink { Button { AppleMusicLinks.copy(artistLink) } label: { Label("Copy Artist Link", systemImage: "link") } }
            case .album(let i): CopyLinkButton(item: i, title: "Copy Album Link")
            }
            Toggle("Only What Is Not in My Library", isOn: $missingOnly).accessibilityIdentifier("links.missing")
            if isArtist { Toggle("One Link for Every Song", isOn: $bySong).accessibilityIdentifier("links.songs") }
        } footer: { if cut { Text("Apple’s catalogue lists only the newest releases of this artist.") } }
    }

    @ViewBuilder private func list(_ rows: [CatalogueItem], _ chosen: [CatalogueItem]) -> some View {
        if loading { HStack(spacing: 10) { ProgressView(); Text("Looking it up in Apple’s catalogue…").foregroundStyle(Theme.secondaryText) } }
        else if let problem, all.isEmpty { Text(problem).foregroundStyle(Theme.secondaryText); Button("Try Again") { Task { await load() } } }
        else if rows.isEmpty, !all.isEmpty { Text("Everything is in your library.").foregroundStyle(Theme.secondaryText) }
        else if !rows.isEmpty {
            Section {
                ForEach(rows) { i in row(i) }
            } header: {
                HStack {
                    Text("\(chosen.count) of \(rows.count) \(isArtist ? "releases" : "songs")")
                    Spacer()
                    Button(chosen.isEmpty ? "Select All" : "Select None") { left = chosen.isEmpty ? [] : Set(rows.map(\.id)) }.font(.footnote)
                }
            }
        }
    }

    private func row(_ i: CatalogueItem) -> some View {
        let on = !left.contains(i.id)
        return Button { if on { left.insert(i.id) } else { left.remove(i.id) } } label: {
            HStack(spacing: 12) {
                RemoteArtwork(url: i.artwork(pixels: 200), size: 44, corner: 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.name).lineLimit(1)
                    Text(line(i)).font(.footnote).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Theme.accent : Theme.secondaryText)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { CopyLinkButton(item: i) }
    }

    private func line(_ i: CatalogueItem) -> String {
        var parts = [i.kind == .track ? i.artist : i.releaseFormat, i.year.map(String.init)].compactMap { $0 }
        switch presence(i) {
        case .none: break
        case .part(let n): parts.append("\(n) of \(i.trackCount ?? n) songs in your library")
        case .whole: parts.append("in your library")
        }
        return parts.joined(separator: " · ")
    }

    private func buttons(_ chosen: [CatalogueItem]) -> some View {
        VStack(spacing: 8) {
            if let progress { ProgressView(value: progress) { Text("Reading the songs of \(chosen.count) release\(chosen.count == 1 ? "" : "s")…").font(.footnote) } }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
            HStack(spacing: 12) {
                Button { run(chosen) { AppleMusicLinks.copy(AppleMusicLinkList.text($0)); copied = true } } label: {
                    Label(copied ? "Copied" : "Copy Links", systemImage: copied ? "checkmark" : "link").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered).accessibilityIdentifier("links.copy")
                Button { run(chosen) { try export($0) } } label: { Label("Export CSV", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 36) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("links.export")
            }
            .font(.subheadline.weight(.semibold))
            .disabled(chosen.isEmpty || progress != nil)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: work

    private func presence(_ i: CatalogueItem) -> AppleMusicLinkList.Presence {
        i.kind == .track ? (news.owned.song(i) == nil ? .none : .whole) : .init(have: news.owned.songCount(i), total: i.trackCount)
    }

    private func load() async {
        guard library.settings.onlineDiscovery, all.isEmpty, !loading else { return }
        loading = true; problem = nil
        defer { loading = false }
        do {
            let c = Catalogue.shared
            switch request.subject {
            case .artist(let a):
                var id = a.catalogueId
                if id == nil { id = try await c.artists.identifier(a.name) }
                guard let id else { problem = "Apple’s catalogue does not know \(a.name)."; return }
                let d = try await c.discographies.discography(id, name: a.name)
                artistLink = d.releases.lazy.compactMap { AppleMusicLinkList.tidy($0.artistURL) }.first ?? AppleMusicLinkList.address("artist", id, c.country)
                all = d.releases; cut = !d.isComplete
            case .album(let i):
                var id = i.albumId
                if id == nil { id = try await c.albums.find(title: i.name, artist: i.artist ?? "")?.albumId }
                if let id { all = try await c.albums.songs(id) }
            }
            if all.isEmpty { problem = "Apple’s catalogue lists nothing for “\(request.name)”." }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    /// Hands over the chosen entries, or first reads the songs of the chosen releases.
    private func run(_ chosen: [CatalogueItem], _ done: @escaping @MainActor ([CatalogueItem]) throws -> Void) {
        problem = nil
        work?.cancel()
        work = Task { @MainActor in
            defer { progress = nil }
            do {
                var l = chosen
                if isArtist, bySong {
                    progress = 0
                    l = try await Catalogue.shared.albums.songs(of: chosen) { n in Task { @MainActor in if progress != nil { progress = n } } }
                    if missingOnly { l = l.filter { presence($0) == .none } }
                    try Task.checkCancellation()
                }
                guard !l.isEmpty else { problem = "All of these songs are in your library."; return }
                try done(l)
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func export(_ l: [CatalogueItem]) throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(FilesExporter.safe("\(request.name) - Apple Music links") + ".csv")
        try AppleMusicLinkList.csv(l, presence: presence).write(to: u, options: .atomic)
        table = ShareItem(url: u)
    }
}
