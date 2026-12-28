import SwiftUI
import Combine
import SeemlessCore

@main
struct SeemlessApp: App {
    @UIApplicationDelegateAdaptor(SeemlessAppDelegate.self) private var delegate
    @StateObject private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var theme = ThemeState.shared

    init() {
        // one tab bar look on every tab: by default the bar turns transparent wherever a screen's content
        // ends above it (Search with a short list), so it looked different from tab to tab
        let bar = UITabBarAppearance()
        bar.configureWithDefaultBackground()
        UITabBar.appearance().standardAppearance = bar
        UITabBar.appearance().scrollEdgeAppearance = bar
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let failure = app.startupError {
                    StartupErrorView(message: failure)
                } else {
                    // No `.id(...)` here: giving the root a new identity on a theme change is what
                    // used to throw the user back to the first tab.
                    RootView()
                        .environmentObject(app.library!)
                        .environmentObject(app.analysis!)
                        .environmentObject(app.player!)
                        .environmentObject(app.listening!)
                        .environmentObject(app.scrobbles!)
                        .environmentObject(app.artistInfo!)
                        .environmentObject(app.mixes!)
                        .environmentObject(app.recognition!)
                        .environmentObject(app.fetcher!)
                        .environmentObject(app.newMusic!)
                        .environmentObject(app.downloads!)
                        .environmentObject(app.artistPages!)
                        .environmentObject(app.appleMusic)
                        .environmentObject(app.releases!)
                        .environmentObject(app.suggestions!)
                        .environmentObject(DownloadAvailability.shared)
                        .environmentObject(app.collections!)
                        .environmentObject(app.sync!)
                }
            }
            .preferredColorScheme(theme.palette.dark ? .dark : .light)
            .tint(theme.palette.accent)
            .accentColor(theme.palette.accent) // menu-style pickers still read the older accent colour
            .onOpenURL { url in
                guard let lib = app.library else { return }
                if url.scheme == "seemless" { NotificationCenter.default.post(name: .seemlessDeepLink, object: url); return }
                if SharePackageType.isShare(url) { lib.pendingShareImport = url; return }
                if ["zip", ProtectedFile.fileExtension].contains(url.pathExtension.lowercased()) {
                    lib.backup.inspect(url) { r in
                        switch r {
                        case .success(let i): lib.backup.pendingInspection = i
                        case .failure(let e): lib.importMessages.append(e.localizedDescription + " (To import saved loops, use Settings › Import Loops.)")
                        }
                    }
                } else {
                    lib.importFiles([url])
                }
            }
            .onAppear { app.applyTheme(systemDark: Self.systemDark); ThemeState.shared.applyToWindows() }
        }
        .onChange(of: phase) { p in
            if p != .active {
                app.player?.saveQueue(); app.library?.saveNow()
                // the widgets' data is written in the background: ask iOS for the time to finish it
                let task = UIApplication.shared.beginBackgroundTask(withName: "Widgets")
                if let w = app.widgets { w.update { UIApplication.shared.endBackgroundTask(task) } } else { UIApplication.shared.endBackgroundTask(task) }
            }
            if p == .background { app.releases?.schedule() }
            if p == .background, let s = app.sync, s.isOn {
                let task = UIApplication.shared.beginBackgroundTask(withName: "Sync")
                s.sync { UIApplication.shared.endBackgroundTask(task) }
            }
            if p == .active {
                app.sync?.sync()
                app.scrobbles?.flush()
                app.releases?.becameActive()
                app.applyTheme(systemDark: Self.systemDark)
            }
        }
    }

    /// The system appearance (not the one Seemless forces on its windows).
    static var systemDark: Bool { UIScreen.main.traitCollection.userInterfaceStyle == .dark }
}

/// Owns the long-lived objects. If storage cannot be opened the app says so instead of crashing.
final class AppModel: ObservableObject {
    /// Also needed when iOS starts the app in the background, where no view asks for it.
    static let shared = AppModel()
    let library: LibraryModel?
    let analysis: AnalysisService?
    let player: PlayerController?
    let listening: ListeningService?
    let scrobbles: ScrobbleController?
    let artistInfo: ArtistInfoService?
    let mixes: MixService?
    let recognition: RecognitionService?
    let fetcher: MetadataFetcherService?
    let newMusic: NewMusicService?
    let downloads: DownloadQueueManager?
    let artistPages: ArtistPageService?
    let appleMusic = AppleMusicAccess()
    let releases: ReleaseMonitorService?
    let suggestions: PlaylistSuggestionService?
    let collections: PersonalCollections?
    let sync: SyncService?
    private let tagRefresh: TagRefreshService?
    let widgets: WidgetBridge?
    let startupError: String?
    private var bag: Set<AnyCancellable> = []
    private var systemDark = true

    init() {
        do {
            let dir = LibraryModel.defaultDirectory()
            UITestSeed.prepareIfRequested(directory: dir)
            let lib = try LibraryModel(directory: dir)
            ProfileStore.shared.configure(directory: dir)
            let an = AnalysisService(library: lib)
            let ls = ListeningService(library: lib)
            library = lib
            analysis = an
            listening = ls
            scrobbles = ScrobbleController(library: lib)
            let pl = PlayerController(library: lib, analysis: an, listening: ls)
            player = pl
            let mf = MetadataFetcherService(library: lib)
            fetcher = mf
            let info = ArtistInfoService(library: lib, catalogue: { [weak mf] name in await mf?.confidentArtist(name) })
            artistInfo = info
            let mx = MixService(library: lib, artistInfo: info)
            mixes = mx
            recognition = RecognitionService(library: lib, player: pl, fetcher: mf)
            let news = NewMusicService(library: lib)
            newMusic = news
            let pages = ArtistPageService(library: lib, access: appleMusic, info: info)
            artistPages = pages
            suggestions = PlaylistSuggestionService(library: lib, pages: pages, info: info)
            let mine = PersonalCollections(library: lib, artistInfo: info)
            collections = mine
            let sy = SyncService(library: lib)
            sy.settingsArrived = { [weak pl] in pl?.applyLoop(); pl?.applySoundSettings() }
            sync = sy
            tagRefresh = TagRefreshService(library: lib)
            let dl = DownloadQueueManager(library: lib, configuration: UITestDownloads.isActive ? UITestDownloads.configuration : nil,
                                             credits: { DownloadServices.shared.waitForCredits($0) })
            downloads = dl
            let monitor = ReleaseMonitorService(library: lib, access: appleMusic, downloads: dl)
            releases = monitor
            widgets = WidgetBridge(library: lib, player: pl, mixes: mx)
            startupError = nil
            // what monitoring finds is in Following at once
            monitor.$monitor.map(\.found).removeDuplicates().receive(on: DispatchQueue.main).sink { [weak news] l in Task { @MainActor in news?.found(l) } }.store(in: &bag)
            Diagnostics.shared.start { [weak pl] in pl?.diagnosticState ?? DiagnosticState(at: Date()) }
            // For You follows the library soon after a change, and listening at most once a minute: it is
            // computed (off the main thread) from every song and every listen
            let listened = lib.$historyVersion.dropFirst().map { _ in () }.throttle(for: .seconds(60), scheduler: DispatchQueue.main, latest: true)
            lib.contentChanged.merge(with: listened, Just(())).debounce(for: .seconds(2), scheduler: DispatchQueue.main)
                .sink { _ in mx.refreshWhenCool() }.store(in: &bag)
            ResourceGovernor.shared.memoryWarning.sink { [weak lib] in lib?.artworkStore.releaseMemory(); PaletteCache.shared.clear(); RemoteImages.shared.releaseMemory() }.store(in: &bag)
            DispatchQueue.main.async { info.startAutomaticDownloads() }
            lib.$settings.removeDuplicates().sink { [weak self] s in self?.applyTheme(s) }.store(in: &bag)
            player?.$current.removeDuplicates { $0?.id == $1?.id }.sink { [weak self] t in
                self?.updateArtworkAccent(t)
                if let t { self?.scrobbles?.nowPlaying(t) }
            }.store(in: &bag)
            ls.onListen = { [weak self] _ in self?.scrobbles?.flush(); mine.checkMilestones() }
        } catch {
            library = nil; analysis = nil; player = nil; listening = nil; scrobbles = nil; artistInfo = nil; mixes = nil; recognition = nil; fetcher = nil; newMusic = nil; downloads = nil; artistPages = nil; releases = nil; suggestions = nil; collections = nil; sync = nil; tagRefresh = nil; widgets = nil
            startupError = "Seemless could not open its library storage: \(error.localizedDescription)"
        }
    }

    func applyTheme(systemDark: Bool) { self.systemDark = systemDark; if let s = library?.settings { applyTheme(s) } }
    private func applyTheme(_ s: PlayerSettings) { ThemeState.shared.update(s, systemDark: systemDark) }

    /// The playing song's artwork colour, computed off the main thread; applied only in that accent mode.
    private func updateArtworkAccent(_ t: Track?) {
        guard let lib = library else { return }
        guard let t, t.hasArtwork else { ThemeState.shared.setNowPlayingArtwork(nil); return }
        let store = lib.artworkStore, id = t.id
        DispatchQueue.global(qos: .userInitiated).async {
            let c = store.accent(id)
            DispatchQueue.main.async { ThemeState.shared.setNowPlayingArtwork(c) }
        }
    }
}

struct StartupErrorView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let message: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text(message).multilineTextAlignment(.center)
        }
        .padding()
    }
}
