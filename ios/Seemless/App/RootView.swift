import SwiftUI
import SeemlessCore

struct RootView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections
    @EnvironmentObject var mixes: MixService
    @State private var showNowPlaying = false

    /// The selected tab is kept here (and saved), so nothing — a theme change included — can send the
    /// user back to the first tab.
    @SceneStorage("selectedTab") private var tab = "home"
    /// Each tab's navigation, so a page can be opened on the tab the user is on.
    @State private var paths: [String: NavigationPath] = [:]
    private func path(_ tab: String) -> Binding<NavigationPath> {
        Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
    }

    var body: some View {
        tabs
            .background(RestoreHost(service: library.backup))
            .background(ArchiveImportHost(service: library.archives))
            .sheet(item: Binding(get: { library.pendingAlbumEdit.map(AlbumEditItem.init) }, set: { if $0 == nil { library.pendingAlbumEdit = nil } })) {
                AlbumEditorView(albumId: $0.id)
            }
            .sheet(item: $library.pendingFetch) { MetadataFetcherSheet(target: $0) }
            .sheet(item: $library.pendingDownload) { DownloadSheet(request: $0) }
            .sheet(item: $library.pendingShare) { ShareSheetView(subject: $0) }
            .sheet(item: Binding(get: { library.pendingPlaylistEdit.map(PlaylistEditItem.init) }, set: { if $0 == nil { library.pendingPlaylistEdit = nil } })) {
                PlaylistEditor(playlistId: $0.id, start: library.playlistEditFocus)
            }
            .sheet(item: Binding(get: { library.pendingShareImport.map(ShareItem.init) }, set: { if $0 == nil { library.pendingShareImport = nil } })) {
                if SongListImportView.reads($0.url) { SongListImportView(url: $0.url) } else { ShareImportView(url: $0.url) }
            }
            .sheet(item: Binding(get: { library.pendingFile.map(ShareItem.init) }, set: { if $0 == nil { library.pendingFile = nil } })) { ShareSheet(items: [$0.url]) }
            .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
            .onChange(of: library.pendingPage) { page in
                guard let page else { return }
                library.pendingPage = nil
                paths[tab, default: NavigationPath()].append(page)
            }
            .overlay(alignment: .top) {
                MilestoneNotice(collections: collections)
            }
            .onReceive(NotificationCenter.default.publisher(for: .seemlessDeepLink)) { n in if let u = n.object as? URL { handle(u) } }
            .background(EmptyView().alert("Seemless", isPresented: Binding(get: { library.notice != nil }, set: { if !$0 { library.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.notice ?? "") })
            .alert("Seemless", isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(player.errorMessage ?? "")
            }
    }

    /// One layout on every iOS version. The mini-player gets its own space: every tab's view
    /// controller is given an extra bottom safe-area inset of exactly the mini-player's height
    /// (`additionalSafeAreaInsets`, see `MiniPlayerSpace`). UIKit and SwiftUI scroll views — lists,
    /// grids, forms, pushed screens — then end above the mini-player, so their last item can always be
    /// scrolled into view and tapped. The mini-player itself sits in that reserved space, directly
    /// above the tab bar. (A SwiftUI `safeAreaInset` on each tab was tried first: the UI tests showed
    /// lists inside a NavigationStack did not take it into account, which is the reported bug.)
    @State private var miniHeight: CGFloat = 0
    @State private var tabBarTop: CGFloat?
    @State private var keyboardUp = false

    private var showsMini: Bool { player.current != nil && !keyboardUp }

    @ViewBuilder private var tabs: some View {
        TabView(selection: $tab) {
            HomeView(path: path("home"))
                .tabItem { Label("Home", systemImage: "house") }.tag("home")
            NewView(path: path("new"))
                .tabItem { Label("New", systemImage: "square.grid.2x2") }.tag("new")
            LibraryView(path: path("library"))
                .tabItem { Label("Library", systemImage: "music.note.house") }.tag("library")
            LoopsTabView(path: path("loops"))
                .tabItem { Label("Loops", systemImage: "infinity") }.tag("loops")
            SearchView(path: path("search"))
                .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag("search")
        }
        // tabs saved by an older version (Recap and Settings now live in Account, on Home)
        .onAppear { if !["home", "new", "library", "loops", "search"].contains(tab) { tab = "home" } }
        .background(MiniPlayerSpace(inset: showsMini ? miniHeight : 0, tabBarTop: $tabBarTop))
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                if showsMini, let top = tabBarTop {
                    let screen = geo.frame(in: .global)
                    MiniPlayer(style: .floating, open: openNowPlaying)
                        .background(GeometryReader { g in Color.clear.preference(key: MiniHeightKey.self, value: g.size.height) })
                        .frame(maxWidth: .infinity)
                        .position(x: geo.size.width / 2, y: top - screen.minY - miniHeight / 2)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .ignoresSafeArea()
        }
        .onPreferenceChange(MiniHeightKey.self) { h in if abs(h - miniHeight) > 0.5 { miniHeight = h } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }

    private func openNowPlaying() { showNowPlaying = true }

    /// seemless://identify | loops | nowplaying | track/<id> | playlist/<id> | mix/<id> | foryou
    /// (used by widgets, controls and Shortcuts). Playing needs the item to still be in the library.
    private func handle(_ url: URL) {
        let parts = ([url.host ?? ""] + url.pathComponents.filter { $0 != "/" }).filter { !$0.isEmpty }
        switch parts.first {
        case "identify":
            tab = "search"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NotificationCenter.default.post(name: .seemlessOpenRecognition, object: nil) }
        case "loops": tab = "loops"
        case "recap": tab = "home"; paths["home"] = NavigationPath([HomeRoute.account, .recap])
        case "milestones": tab = "home"; paths["home"] = NavigationPath([HomeRoute.account, .milestones])
        case "nowplaying": if player.current != nil { showNowPlaying = true }
        case "foryou": tab = "home"
        case "following": UserDefaults.standard.set(NewView.Page.following.rawValue, forKey: "new.page"); paths["new"] = NavigationPath(); tab = "new"
        case "library": tab = "library"
        case "track":
            if let id = parts.dropFirst().first.flatMap(UUID.init(uuidString:)), let t = library.track(id) { player.play([t], startAt: 0, shuffle: false); showNowPlaying = true }
        case "playlist":
            if let id = parts.dropFirst().first.flatMap(UUID.init(uuidString:)), let p = library.playlists.first(where: { $0.id == id }) {
                let ts = library.tracks(of: p); if !ts.isEmpty { player.play(ts, startAt: 0, shuffle: false) }
            }
        case "mix":
            if let id = parts.dropFirst().first?.removingPercentEncoding, let m = mixes.feed.mixes.first(where: { $0.id == id }) {
                let ts = m.trackIds.compactMap { library.track($0) }; if !ts.isEmpty { player.play(ts, startAt: 0, shuffle: false) }
            }
        default: break
        }
    }
}

private struct MiniHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Reserves the mini-player's space in every tab and reports where the tab bar starts (global
/// coordinates). Works on the UITabBarController that SwiftUI's TabView uses on every supported iOS.
struct MiniPlayerSpace: UIViewRepresentable {
    let inset: CGFloat
    @Binding var tabBarTop: CGFloat?

    final class Probe: UIView {
        var inset: CGFloat = 0
        var report: ((CGFloat) -> Void)?
        private var lastTop: CGFloat?
        override func didMoveToWindow() { super.didMoveToWindow(); DispatchQueue.main.async { self.apply() } }
        override func layoutSubviews() { super.layoutSubviews(); apply() }

        func apply() {
            guard let window else { return }
            guard let tbc = Self.tabBarController(in: window.rootViewController) else {
                // no tab bar controller found (unexpected): place the player above the usual tab bar height
                let top = window.bounds.height - window.safeAreaInsets.bottom - 49
                if lastTop == nil || abs(lastTop! - top) > 0.5 { lastTop = top; let r = report; DispatchQueue.main.async { r?(top) } }
                return
            }
            for vc in tbc.viewControllers ?? [] where abs(vc.additionalSafeAreaInsets.bottom - inset) > 0.5 {
                vc.additionalSafeAreaInsets.bottom = inset
            }
            let bar = tbc.tabBar
            let top = bar.isHidden || bar.window == nil ? window.bounds.height - window.safeAreaInsets.bottom : bar.convert(bar.bounds, to: nil).minY
            if lastTop == nil || abs(lastTop! - top) > 0.5 { lastTop = top; let r = report; DispatchQueue.main.async { r?(top) } }
        }

        static func tabBarController(in vc: UIViewController?) -> UITabBarController? {
            guard let vc else { return nil }
            if let t = vc as? UITabBarController { return t }
            for c in vc.children { if let t = tabBarController(in: c) { return t } }
            return nil
        }
    }

    func makeUIView(context: Context) -> Probe {
        let p = Probe(); p.isUserInteractionEnabled = false; p.isHidden = false; p.backgroundColor = .clear
        return p
    }
    func updateUIView(_ p: Probe, context: Context) {
        p.inset = inset
        p.report = { top in if tabBarTop.map({ abs($0 - top) > 0.5 }) ?? true { tabBarTop = top } }
        p.apply()
    }
}

/// The bar above the tab bar while something is loaded.
struct MiniPlayer: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    enum Style { case floating, accessory }
    var style: Style = .floating
    let open: () -> Void

    var body: some View {
        if let t = player.current {
            HStack(spacing: 12) {
                CurrentArtwork(loader: player.artwork, track: t, size: style == .accessory ? 32 : 40, corner: 5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.title")
                    HStack(spacing: 4) {
                        if player.isLooping { Image(systemName: "infinity").foregroundStyle(Theme.accent) }
                        if player.mixing { Image(systemName: "waveform.path").foregroundStyle(Theme.accent) }
                        Text(t.displayArtist).lineLimit(1)
                    }
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Next song")
            }
            .padding(.horizontal, style == .accessory ? 8 : 12).padding(.vertical, style == .accessory ? 0 : 8)
            .background {
                if style == .floating { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial) }
            }
            .padding(.horizontal, style == .floating ? 8 : 0).padding(.bottom, style == .floating ? 4 : 0)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens Now Playing")
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("miniPlayer")
        }
    }
}

struct PlaylistEditItem: Identifiable { let id: UUID }
