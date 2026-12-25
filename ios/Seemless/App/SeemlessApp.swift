import SwiftUI
import Combine
import SeemlessCore

@main
struct SeemlessApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var theme = ThemeState.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if let failure = app.startupError {
                    StartupErrorView(message: failure)
                } else {
                    RootView()
                        .environmentObject(app.library!)
                        .environmentObject(app.analysis!)
                        .environmentObject(app.player!)
                        .environmentObject(app.listening!)
                        .environmentObject(app.scrobbles!)
                        .id(theme.structuralKey)
                }
            }
            .preferredColorScheme(theme.palette.dark ? .dark : .light)
            .tint(theme.palette.accent)
            .background(theme.palette.background.ignoresSafeArea())
            .onOpenURL { url in app.library?.importFiles([url]) }
            .onAppear { app.applyTheme(systemDark: UIScreen.main.traitCollection.userInterfaceStyle == .dark) }
        }
        .onChange(of: phase) { p in
            if p != .active { app.player?.saveQueue(); app.library?.saveNow() }
            if p == .active {
                app.scrobbles?.flush()
                app.applyTheme(systemDark: UIScreen.main.traitCollection.userInterfaceStyle == .dark)
            }
        }
    }
}


/// Owns the long-lived objects. If storage cannot be opened the app says so instead of crashing.
final class AppModel: ObservableObject {
    let library: LibraryModel?
    let analysis: AnalysisService?
    let player: PlayerController?
    let listening: ListeningService?
    let scrobbles: ScrobbleController?
    let startupError: String?
    private var bag: Set<AnyCancellable> = []
    private var systemDark = true

    init() {
        do {
            let lib = try LibraryModel(directory: LibraryModel.defaultDirectory())
            let an = AnalysisService(library: lib)
            let ls = ListeningService(library: lib)
            library = lib
            analysis = an
            listening = ls
            scrobbles = ScrobbleController(library: lib)
            player = PlayerController(library: lib, analysis: an, listening: ls)
            startupError = nil
            lib.$settings.sink { [weak self] s in self?.applyTheme(s) }.store(in: &bag)
            player?.$current.removeDuplicates { $0?.id == $1?.id }.sink { [weak self] t in
                self?.updateArtworkAccent(t)
                if let t { self?.scrobbles?.nowPlaying(t) }
            }.store(in: &bag)
            ls.onListen = { [weak self] _ in self?.scrobbles?.flush() }
        } catch {
            library = nil; analysis = nil; player = nil; listening = nil; scrobbles = nil
            startupError = "Seemless could not open its library storage: \(error.localizedDescription)"
        }
    }

    func applyTheme(systemDark: Bool) { self.systemDark = systemDark; if let s = library?.settings { applyTheme(s) } }
    private func applyTheme(_ s: PlayerSettings) { ThemeState.shared.update(s, systemDark: systemDark) }

    private func updateArtworkAccent(_ t: Track?) {
        guard let lib = library, lib.settings.accentFromArtwork else { return }
        ThemeState.shared.artworkAccent = t.flatMap { lib.artwork(for: $0) }.flatMap(ArtworkAccent.color)
        ThemeState.shared.refresh()
    }
}

struct StartupErrorView: View {
    let message: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text(message).multilineTextAlignment(.center)
        }
        .padding()
    }
}
