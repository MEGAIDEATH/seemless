import SwiftUI
import SeemlessCore

/// Music that is there to be downloaded: songs verified artists on Audius offer, and Creative Commons releases
/// from the Internet Archive's music collections. Nothing has to be matched first, so everything listed can be got.
@MainActor final class FreeMusicModel: ObservableObject {
    @Published private(set) var songs: [FreeMusicService.Song] = []
    @Published private(set) var releases: [FreeMusicService.Release] = []
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    /// The term the lists answer; nil before the first answer.
    @Published private(set) var answered: String?
    private var task: Task<Void, Never>?

    static let service: FreeMusicService = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/FreeMusic", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 20_000_000) }
        return FreeMusicService(http: UITestDownloads.isActive ? UITestDownloads.http : URLSessionFetcher(), cache: cache, version: OnlineSources.version)
    }()

    func search(_ term: String, pause: Bool = false) {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t != answered || problem != nil else { return }
        task?.cancel()
        loading = true; problem = nil
        task = Task { [weak self] in
            if pause { try? await Task.sleep(nanoseconds: 600_000_000) }
            if Task.isCancelled { return }
            let s = Self.service
            async let a = Self.attempt { t.isEmpty ? try await s.popularSongs() : try await s.searchSongs(t) }
            async let b = Self.attempt { try await s.releases(matching: t) }
            let (songs, releases) = await (a, b)
            guard let self, !Task.isCancelled else { return }
            self.songs = songs ?? []; self.releases = releases ?? []
            if songs == nil && releases == nil { self.problem = "Audius and the Internet Archive could not be reached. Check your connection and try again." }
            self.answered = t; self.loading = false
        }
    }
    private static func attempt<T: Sendable>(_ f: @Sendable () async throws -> T) async -> T? { try? await f() }
}

struct FreeMusicView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var downloads: DownloadQueueManager
    @StateObject private var model = FreeMusicModel()
    @State private var term = ""
    private let styles = ["Electronic", "Hip-Hop", "Ambient", "House", "Techno", "Jazz", "Rock", "Folk", "Classical"]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Everything here downloads in full and becomes an AAC file in your library. The artists offer it themselves or publish it under a Creative Commons licence.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 16).padding(.top, 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(styles, id: \.self) { s in
                            let on = TextKey.fold(term) == TextKey.fold(s)
                            Button { term = on ? "" : s } label: {
                                Text(s).font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(minHeight: 36)
                                    .foregroundStyle(on ? Color.white : Color.primary).background(Capsule().fill(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card)))
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.vertical, 12)
                if model.loading { ProgressView().frame(maxWidth: .infinity).padding(20) }
                if let p = model.problem {
                    VStack(spacing: 8) {
                        Text(p).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        Button("Try Again") { model.search(term) }
                    }
                    .frame(maxWidth: .infinity).padding(24)
                } else if model.answered != nil, !model.loading, model.songs.isEmpty, model.releases.isEmpty {
                    NewNote(text: "Nothing free to download was found for “\(term)”.")
                }
                if !model.songs.isEmpty {
                    HomeSectionTitle(title: "Songs", subtitle: "Offered by their artists on Audius")
                    RowColumns(items: model.songs) { FreeSongRow(song: $0) }
                }
                if !model.releases.isEmpty {
                    HomeSectionTitle(title: "Releases", subtitle: "From the Internet Archive")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                        ForEach(model.releases) { r in
                            NavigationLink { FreeReleaseView(release: r) } label: { cell(r) }.buttonStyle(.plain).accessibilityIdentifier("free.release.\(r.title)")
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 4)
                }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle("Ready to Download")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artist, title or style")
        .autocorrectionDisabled()
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { DownloadsLink() } }
        .onChange(of: term) { model.search($0, pause: true) }
        .onAppear { model.search(term) }
    }

    private func cell(_ r: FreeMusicService.Release) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            GeometryReader { g in RemoteArtwork(url: r.artworkURL, size: g.size.width, corner: 10) }.aspectRatio(1, contentMode: .fit)
            Text(r.title).font(.subheadline.weight(.medium)).lineLimit(1).padding(.top, 4)
            Text(r.artist).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            Text([r.genres.first, r.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A song with its file: one tap puts it into the download queue.
struct FreeSongRow: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var downloads: DownloadQueueManager
    @EnvironmentObject var news: NewMusicService
    let song: FreeMusicService.Song
    var number = false

    var body: some View {
        let i = song.item, state = downloads.queue.items.first { $0.item.id == i.id && $0.item.name == i.name }, local = news.owned.song(i).flatMap { library.track($0) }
        HStack(spacing: 12) {
            if number { Text(i.trackNumber.map(String.init) ?? "–").font(.body.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 28) }
            else { RemoteArtwork(url: i.artwork(pixels: 200), size: 50, corner: 6) }
            VStack(alignment: .leading, spacing: 2) {
                Text(i.name).font(.body).lineLimit(1)
                Text(line(state)).font(.footnote).foregroundStyle(state?.state == .failed ? Color.orange : Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let ms = i.durationMs { Text(formatTime(ms)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondaryText) }
            Group {
                if let local {
                    Button { player.play([local], startAt: 0, shuffle: false) } label: { Image(systemName: "play.circle.fill").font(.title3) }.accessibilityLabel("Play \(i.name)")
                } else if let state, state.state != .failed, state.state != .completed {
                    ProgressView().accessibilityLabel("\(i.name) is being downloaded")
                } else {
                    Button {
                        if let state, state.state == .failed { downloads.retry(state.id); return }
                        if let state { downloads.remove(state.id) }   // downloaded once and deleted since
                        downloads.add([song.entry])
                    } label: { Image(systemName: state?.state == .failed ? "arrow.clockwise.circle.fill" : "arrow.down.circle.fill").font(.title3) }
                        .accessibilityLabel("Download \(i.name)")
                }
            }
            .buttonStyle(.borderless).foregroundStyle(Theme.accent).frame(width: 44, height: 44)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("free.song.\(i.name)")
    }

    private func line(_ d: DownloadItem?) -> String {
        if d?.state == .failed { return d?.failure?.message ?? "The download did not work." }
        return [number && song.item.artist == song.item.albumArtist ? nil : song.item.artist, song.candidate.license].compactMap { $0 }.joined(separator: " · ")
    }
}

struct FreeReleaseView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var downloads: DownloadQueueManager
    @EnvironmentObject var news: NewMusicService
    @Environment(\.openURL) private var openURL
    let release: FreeMusicService.Release
    @State private var songs: [FreeMusicService.Song] = []
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        let queued = Set(downloads.queue.items.map(\.item.id))
        let left = songs.filter { news.owned.song($0.item) == nil && !queued.contains($0.item.id) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 8) {
                    RemoteArtwork(url: release.artworkURL, size: 230, corner: 12).shadow(color: .black.opacity(0.25), radius: 14, y: 7)
                    Text(release.title).font(.title2.weight(.bold)).multilineTextAlignment(.center).padding(.top, 6).accessibilityAddTraits(.isHeader)
                    Text(release.artist).font(.title3).foregroundStyle(Theme.secondaryText)
                    Text((release.genres + [release.year.map(String.init), release.license].compactMap { $0 }).joined(separator: " · ")).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    if !songs.isEmpty {
                        Button { downloads.add(left.map(\.entry)) } label: { Label(left.isEmpty ? "All Songs Added" : left.count == songs.count ? "Download All" : "Download \(left.count) More", systemImage: left.isEmpty ? "checkmark" : "arrow.down").frame(minWidth: 180) }
                            .buttonStyle(.borderedProminent).controlSize(.large).disabled(left.isEmpty).padding(.top, 6)
                            .accessibilityIdentifier("free.downloadAll")
                    }
                }
                .frame(maxWidth: .infinity).padding(16)
                if loading { ProgressView().frame(maxWidth: .infinity).padding(24) }
                if let problem {
                    VStack(spacing: 8) { Text(problem).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center); Button("Try Again") { Task { await load() } } }
                        .frame(maxWidth: .infinity).padding(24)
                }
                ForEach(songs) { s in
                    FreeSongRow(song: s, number: true).padding(.horizontal, 16)
                    Divider().padding(.leading, 56)
                }
                if let u = URL(string: release.pageURL) { Button("Open at the Internet Archive") { openURL(u) }.font(.footnote).padding(16) }
            }
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(release.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { DownloadsLink() } }
        .task { await load() }
    }

    private func load() async {
        guard songs.isEmpty, !loading else { return }
        loading = true; problem = nil
        defer { loading = false }
        do {
            songs = try await FreeMusicModel.service.songs(of: release)
            if songs.isEmpty { problem = "This release has no files Seemless can use." }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}

/// The way to it, from New, Downloads and the download sheet.
struct FreeMusicLink: View {
    @ObservedObject var themeObserver = ThemeState.shared
    var body: some View {
        NavigationLink { FreeMusicView() } label: {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.circle.fill").font(.title).foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready to Download").font(.headline).foregroundStyle(.white)
                    Text("Songs and albums you can get as full files").font(.subheadline).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(LinearGradient(colors: [Color(red: 0.12, green: 0.42, blue: 0.36), Color(red: 0.07, green: 0.2, blue: 0.3)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("free.open")
    }
}
