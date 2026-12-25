import SwiftUI
import SeemlessCore

@main
struct SeemlessApp: App {
    @StateObject private var app = AppModel()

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
                }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
            .onOpenURL { url in app.library?.importFiles([url]) }
        }
    }
}

/// Owns the long-lived objects. If storage cannot be opened the app says so instead of crashing.
final class AppModel: ObservableObject {
    let library: LibraryModel?
    let analysis: AnalysisService?
    let player: PlayerController?
    let startupError: String?

    init() {
        do {
            let lib = try LibraryModel(directory: LibraryModel.defaultDirectory())
            let an = AnalysisService(library: lib)
            library = lib
            analysis = an
            player = PlayerController(library: lib, analysis: an)
            startupError = nil
        } catch {
            library = nil; analysis = nil; player = nil
            startupError = "Seemless could not open its library storage: \(error.localizedDescription)"
        }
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
