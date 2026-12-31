import SwiftUI
import SeemlessCore

struct RootView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var collections: PersonalCollections
    @State private var showNowPlaying = false
    /// The mini player grows into the player.
    @Namespace private var playerSpace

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
            .sheet(item: $library.pendingTags) { TagEditorView(trackId: $0.id) }
            .sheet(item: $library.pendingInfo) { TrackInfoView(trackId: $0.id) }
            .sheet(item: $library.pendingLinks) { LinksView(request: $0) }
            .sheet(item: $library.pendingShare) { ShareSheetView(subject: $0) }
            .sheet(item: Binding(get: { library.pendingPlaylistEdit.map(PlaylistEditItem.init) }, set: { if $0 == nil { library.pendingPlaylistEdit = nil } })) {
                PlaylistEditor(playlistId: $0.id, start: library.playlistEditFocus)
            }
            .sheet(item: Binding(get: { library.pendingShareImport.map(ShareItem.init) }, set: { if $0 == nil { library.pendingShareImport = nil } })) {
                if SongListImportView.reads($0.url) { SongListImportView(url: $0.url) } else { ShareImportView(url: $0.url) }
            }
            .sheet(item: Binding(get: { library.pendingFile.map(ShareItem.init) }, set: { if $0 == nil { library.pendingFile = nil } })) { ShareSheet(items: [$0.url]) }
            .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView().zoomed(in: playerSpace) }
            .onChange(of: library.pendingPage) { page in
                guard let page else { return }
                library.pendingPage = nil
                paths[tab, default: NavigationPath()].append(page)
            }
            .overlay(alignment: .topLeading) { if UITestSeed.isActive, Stalls.shared.counts { StallsNote() } }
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
    /// Where the keyboard begins on the screen, while it is open.
    @State private var keyboardTop: CGFloat?
    /// The tab Search was opened from.
    @SceneStorage("tabBeforeSearch") private var before = "library"

    /// The tabs fold into the search bar's round button and unfold again.
    @State private var searchOpen = false
    @State private var searchShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsMini: Bool { player.current != nil && !keyboardUp }
    private var searching: Bool { tab == "search" }
    private static let names: [String: (title: String, icon: String)] = ["home": ("Home", "house"), "new": ("New", "square.grid.2x2"), "library": ("Library", "music.note.house")]

    /// The search bar covers the place of the tab bar, a little above it; with the keyboard open it stands on that.
    private func searchBar(_ top: CGFloat, _ screen: CGRect) -> some View {
        let from = Self.names[before] ?? ("Library", "music.note.house")
        let low = screen.maxY - top > 60 // no home button: there is room below
        let y: CGFloat = keyboardTop.map { $0 - 8 - SearchBar.height / 2 } ?? (top + (low ? 30 : 22))
        return SearchBar(open: searchOpen, width: screen.width, backTitle: from.title, backIcon: from.icon, back: { tab = Self.names[before] == nil ? "library" : before },
                         typed: { if !(paths["search"]?.isEmpty ?? true) { paths["search"] = NavigationPath() } })
            .position(x: screen.width / 2, y: y - screen.minY)
    }

    @ViewBuilder private var tabs: some View {
        TabView(selection: $tab) {
            HomeView(path: path("home"))
                .tabItem { Label("Home", systemImage: "house") }.tag("home")
            NewView(path: path("new"))
                .tabItem { Label("New", systemImage: "square.grid.2x2") }.tag("new")
            LibraryView(path: path("library"))
                .tabItem { Label("Library", systemImage: "music.note.house") }.tag("library")
            SearchView(path: path("search"))
                .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag("search")
        }
        // tabs saved by an older version (Recap, Settings and Loops now live in Account, on Home)
        .onAppear {
            if !["home", "new", "library", "search"].contains(tab) { tab = "home" }
            searchShown = searching; searchOpen = searching
        }
        .background(MiniPlayerSpace(inset: showsMini ? miniHeight : 0, searching: searching, tabBarTop: $tabBarTop))
        .onChange(of: tab) { [tab] new in
            if new == "search", tab != "search" { before = tab }
            fold(new == "search")
            MiniPlayerSpace.Probe.move(from: tab, to: new, slides: !reduceMotion)
        }
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                if searchShown, let top = tabBarTop { searchBar(top, geo.frame(in: .global)).transition(.opacity).allowsHitTesting(searching).accessibilityHidden(!searching) }
                if showsMini, let top = tabBarTop {
                    let screen = geo.frame(in: .global)
                    MiniPlayer(style: .floating, open: openNowPlaying).zoomSpace(playerSpace)
                        .background(GeometryReader { g in Color.clear.preference(key: MiniHeightKey.self, value: g.size.height) })
                        .frame(maxWidth: .infinity)
                        .position(x: geo.size.width / 2, y: top - screen.minY - miniHeight / 2 - (searching ? MiniPlayerSpace.searchGap : 0))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .ignoresSafeArea()
        }
        .onPreferenceChange(MiniHeightKey.self) { h in if abs(h - miniHeight) > 0.5 { miniHeight = h } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            guard let f = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            withAnimation(.easeOut(duration: 0.25)) { keyboardTop = f.height > 0 && f.minY < UIScreen.main.bounds.height - 1 ? f.minY : nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
            withAnimation(.easeOut(duration: 0.25)) { keyboardTop = nil }
        }
    }

    /// The bar is there at once in the shape of the tabs and takes its own from there; the same way back, then it is gone.
    private func fold(_ on: Bool) {
        guard on != searchOpen || on != searchShown else { return }
        if reduceMotion {
            searchOpen = on
            withAnimation(.easeInOut(duration: 0.25)) { searchShown = on }
            return
        }
        if on { searchShown = true }
        DispatchQueue.main.async { withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { searchOpen = searching } }
        if !on {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if !searching { withAnimation(.easeOut(duration: 0.15)) { searchShown = false } } }
        }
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
        case "loops": tab = "home"; paths["home"] = NavigationPath([HomeRoute.account, .loops])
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
        case "cover":   // the Artwork widget opens what it shows
            guard let id = parts.dropFirst().first.flatMap(WidgetCover.id(fromHex:)) else { break }
            let page: PageRoute
            if id.hasPrefix("a:"), library.index.albums[AlbumID(String(id.dropFirst(2)))] != nil { page = .album(AlbumID(String(id.dropFirst(2)))) }
            else if id.hasPrefix("p:"), let p = UUID(uuidString: String(id.dropFirst(2))), library.playlists.contains(where: { $0.id == p }) { page = .playlist(p) }
            else { break }
            showNowPlaying = false; tab = "library"; paths["library"] = NavigationPath([page])
        case "mix":
            if let id = parts.dropFirst().first?.removingPercentEncoding, let m = collections.mix(id) {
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
    /// The search bar has the tab bar's place. The tab bar keeps its space and is only not seen, so nothing jumps.
    var searching = false
    static let searchGap: CGFloat = 8
    @Binding var tabBarTop: CGFloat?

    final class Probe: UIView {
        var inset: CGFloat = 0
        var searching = false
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
            // Search is the last tab
            for (i, vc) in (tbc.viewControllers ?? []).enumerated() {
                let own = inset + (i == 3 ? MiniPlayerSpace.searchGap : 0)
                if abs(vc.additionalSafeAreaInsets.bottom - own) > 0.5 { vc.additionalSafeAreaInsets.bottom = own }
            }
            let bar = tbc.tabBar
            if (bar.alpha < 0.5) != searching {
                bar.isUserInteractionEnabled = !searching
                UIView.animate(withDuration: 0.2, delay: searching ? 0 : 0.18) { bar.alpha = self.searching ? 0 : 1 }
            }
            bar.accessibilityElementsHidden = searching
            let top = bar.isHidden || bar.window == nil ? window.bounds.height - window.safeAreaInsets.bottom : bar.convert(bar.bounds, to: nil).minY
            if lastTop == nil || abs(lastTop! - top) > 0.5 { lastTop = top; let r = report; DispatchQueue.main.async { r?(top) } }
        }

        /// The page of the new tab fades in over the old one and settles a little from its side.
        static func move(from old: String, to new: String, slides: Bool) {
            let order = ["home", "new", "library", "search"]
            guard old != new, let a = order.firstIndex(of: old), let b = order.firstIndex(of: new) else { return }
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow) }.first
            guard let page = tabBarController(in: window?.rootViewController)?.selectedViewController?.view, let pages = page.superview else { return }
            let fade = CATransition()
            fade.type = .fade; fade.duration = 0.25
            pages.layer.add(fade, forKey: "tabs")
            guard slides else { return }
            let side = CABasicAnimation(keyPath: "transform.translation.x")
            side.fromValue = b > a ? 22 : -22; side.toValue = 0
            side.duration = 0.32; side.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            pages.layer.add(side, forKey: "tabs.side")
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
        p.searching = searching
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
                    MarqueeText(text: t.title, style: .subheadline, weight: .semibold)
                        .accessibilityIdentifier("miniPlayer.title")
                    HStack(spacing: 4) {
                        if player.isLooping { Image(systemName: "infinity").foregroundStyle(Theme.accent) }
                        if player.mixing { Image(systemName: "waveform.path").foregroundStyle(Theme.accent) }
                        MarqueeText(text: t.displayArtist, style: .caption1, color: Theme.secondaryText)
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
            .zoomCover(14)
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

/// For the UI test with a large library: how long the app did not answer. A tap forgets it.
private struct StallsNote: View {
    @ObservedObject private var stalls = Stalls.shared
    var body: some View {
        let text = stalls.seen.map(String.init).joined(separator: " ")
        Button { stalls.forget() } label: { Text(text.isEmpty ? "none" : text).font(.system(size: 9)).lineLimit(1).padding(4).background(.black).foregroundStyle(.white) }
            .buttonStyle(.plain).accessibilityIdentifier("stalls").accessibilityLabel(text.isEmpty ? "none" : text)
    }
}
