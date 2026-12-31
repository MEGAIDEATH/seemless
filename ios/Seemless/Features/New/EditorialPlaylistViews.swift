import SwiftUI
import SeemlessCore

/// Apple's own playlists, their contents and their moving covers.
@MainActor final class EditorialPlaylists: ObservableObject {
    nonisolated static let service = EditorialPlaylistService(Catalogue.shared)
    @Published private(set) var contents: EditorialPlaylistService.Contents?
    @Published private(set) var clip: URL?
    @Published private(set) var problem: String?
    @Published private(set) var loading = false
    private static var kept: [String: (Date, EditorialPlaylistService.Contents)] = [:]

    /// Clips can be fetched again, so they are in the caches, where iOS may delete them.
    private nonisolated static func file(_ id: String) -> URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PlaylistClips", isDirectory: true).appendingPathComponent(id + ".mp4") }
    nonisolated static func savedClip(_ id: String) -> URL? { let f = file(id); return FileManager.default.fileExists(atPath: f.path) ? f : nil }

    private static func contents(_ p: EditorialPlaylist) async throws -> EditorialPlaylistService.Contents {
        if let k = kept[p.id], Date().timeIntervalSince(k.0) < 6 * 3_600 { return k.1 }
        let c = try await service.contents(p); kept[p.id] = (Date(), c); return c
    }

    func load(_ p: EditorialPlaylist) async {
        if loading { return }
        loading = true; problem = nil
        defer { loading = false }
        clip = Self.savedClip(p.id)
        do { contents = try await Self.contents(p) }
        catch { if !Task.isCancelled { problem = "The playlist could not be loaded. " + error.localizedDescription }; return }
        loading = false
        if clip == nil { clip = await Self.fetchClip(p) }
    }

    /// Saves the moving cover, one at a time. Follows the rules of Animated Artwork: over Wi-Fi unless the user allows mobile data, not with Battery Saver.
    private static var busy = false
    static func fetchClip(_ p: EditorialPlaylist) async -> URL? {
        if let u = savedClip(p.id) { return u }
        guard !BatterySaver.isOn, !MotionEnvironment.shared.lowPower else { return nil }
        while busy { try? await Task.sleep(nanoseconds: 300_000_000); if Task.isCancelled { return nil } }
        busy = true; defer { busy = false }
        guard let m = try? await contents(p).motion, let d = try? await MotionArtwork(http: UITestCatalogue.isActive ? UITestCatalogue.http : MotionFetcher(), interval: 0).clip(m, pixels: 720) else { return nil }
        let f = file(p.id)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        makeRoom(in: f.deletingLastPathComponent())
        return (try? d.write(to: f, options: .atomic)) == nil ? nil : f
    }

    /// The oldest go when there are more than twenty.
    private nonisolated static func makeRoom(in folder: URL) {
        let fm = FileManager.default
        guard let l = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]), l.count >= 20 else { return }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for u in l.sorted(by: { date($0) < date($1) }).prefix(l.count - 19) { try? fm.removeItem(at: u) }
    }
}

/// Apple's playlists as large cards, whose covers move once they are fetched.
struct EditorialShelf: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let playlists: [EditorialPlaylist]
    private let size: CGFloat = 280

    var body: some View {
        HomeSectionTitle(title: "Playlists by Apple Music", subtitle: "Made by Apple’s editors, not from your listening") { EditorialList(playlists: playlists) }
            .accessibilityIdentifier("new.playlists")
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) { ForEach(playlists.prefix(20)) { EditorialCard(playlist: $0, size: size) } }.padding(.horizontal, 16)
        }
        .frame(height: size + 32)
    }
}

struct EditorialCard: View {
    let playlist: EditorialPlaylist
    let size: CGFloat
    @State private var clip: URL?
    var body: some View {
        ZoomLink { EditorialPlaylistView(playlist: playlist) } label: {
            VStack(alignment: .leading, spacing: 6) {
                RemoteArtwork(url: playlist.artwork(pixels: 800), size: size, corner: 16)
                    .overlay { MotionVideo(url: clip).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)) }
                    .zoomCover(16)
                Text(playlist.name).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .frame(width: size, alignment: .leading).contentShape(Rectangle())
            .accessibilityElement(children: .ignore).accessibilityLabel("\(playlist.name), playlist by Apple Music").accessibilityAddTraits(.isButton)
        }
        .buttonStyle(.plain).accessibilityIdentifier("applePlaylist.\(playlist.name)")
        .task {
            clip = EditorialPlaylists.savedClip(playlist.id)
            // only for a card that stays on screen
            if clip == nil, (try? await Task.sleep(nanoseconds: 1_200_000_000)) != nil { clip = await EditorialPlaylists.fetchClip(playlist) }
        }
    }
}

private struct EditorialList: View {
    let playlists: [EditorialPlaylist]
    var body: some View {
        GeometryReader { g in
            ScrollView {
                LazyVStack(spacing: 22) { ForEach(playlists) { EditorialCard(playlist: $0, size: min(g.size.width - 32, 480)) } }.padding(.vertical, 12).frame(maxWidth: .infinity)
            }
        }
        .themedBackground().navigationTitle("By Apple Music").navigationBarTitleDisplayMode(.inline)
    }
}

/// One of Apple's playlists. Songs of the library play; the others play Apple's 30-second preview and have their Apple Music link in the menu.
struct EditorialPlaylistView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var preview = PreviewPlayer.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var news: NewMusicService
    let playlist: EditorialPlaylist
    @StateObject private var model = EditorialPlaylists()
    @State private var shown: CatalogueItem?
    @State private var color: UIColor?

    var body: some View {
        let songs = model.contents?.songs ?? [], owned = news.owned
        let mine = songs.compactMap { owned.song($0).flatMap { library.track($0) } }
        let page = color.map { Color(AccentExtraction.page($0, dark: Theme.isDark)) } ?? Theme.background
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                MeltHeader(picture: .remote(playlist.artwork(pixels: 1200)), clip: model.clip, aspect: 1, page: page) {
                    VStack(spacing: 10) {
                        Text(playlist.name).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                        Text("Playlist by Apple Music").font(.subheadline).foregroundStyle(Theme.secondaryText)
                        if !mine.isEmpty {
                            PlayShuffleButtons(play: { player.play(mine, startAt: 0, shuffle: false) }, shuffle: { player.play(mine, startAt: Int.random(in: 0..<mine.count), shuffle: true) })
                        }
                        if let a = model.contents?.about { Text(a).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).lineLimit(4) }
                        if !songs.isEmpty { Text("\(songs.count) songs, \(mine.count) in your library").font(.caption).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("applePlaylist.count") }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
                if model.loading && songs.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(24) }
                if let p = model.problem {
                    VStack(spacing: 8) {
                        Text(p).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        Button("Try Again") { Task { await model.load(playlist) } }
                    }
                    .frame(maxWidth: .infinity).padding(24)
                }
                ForEach(songs) { s in
                    Group {
                        if let t = owned.song(s).flatMap({ library.track($0) }) {
                            Button { player.play(mine, startAt: mine.firstIndex(of: t) ?? 0, shuffle: false) } label: { TrackRow(track: t) }.buttonStyle(.plain).contextMenu { TrackMenu(track: t) }
                        } else { MissingSongRow(item: s, line: s.album ?? "") { shown = s } }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    Divider().padding(.leading, 76)
                }
            }
            .padding(.bottom, 24)
        }
        .pictureOnTop(page)
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    if let u = URL(string: playlist.url) { ShareLink(item: u) { Label("Share Apple Music Link", systemImage: "square.and.arrow.up") } }
                    if !songs.isEmpty { Button { AppleMusicLinks.copy(AppleMusicLinkList.text(songs)) } label: { Label("Copy Links of All Songs", systemImage: "link") } }
                } label: { BarCircle() }.accessibilityLabel("Playlist actions")
            }
        }
        .task { await model.load(playlist) }
        .task {
            guard let u = playlist.artwork(pixels: 100).flatMap(URL.init(string:)), let i = await RemoteImages.shared.image(u, maxPixel: 64) else { return }
            color = AccentExtraction.representative(i)
        }
        .sheet(item: $shown) { CatalogueDetailSheet(item: $0) }
        .previewProblems()
        .onDisappear { preview.end(resume: true) }
    }
}
