import SwiftUI
import SeemlessCore

struct RootView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var listening: ListeningService
    @State private var showNowPlaying = false

    var body: some View {
        TabView {
            LibraryView()
                .safeAreaInset(edge: .bottom) { mini }
                .tabItem { Label("Library", systemImage: "music.note.house") }
            SearchView()
                .safeAreaInset(edge: .bottom) { mini }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            RecapView()
                .safeAreaInset(edge: .bottom) { mini }
                .tabItem { Label("Recap", systemImage: "chart.bar") }
            SavedLoopsView()
                .safeAreaInset(edge: .bottom) { mini }
                .tabItem { Label("Saved Loops", systemImage: "infinity") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .sheet(isPresented: $showNowPlaying) { NowPlayingView() }
        .overlay(alignment: .top) {
            if let a = listening.newUnlocks.first {
                Toast(icon: "rosette", title: "Achievement unlocked: \(a.def.title)", subtitle: a.def.description)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task { try? await Task.sleep(nanoseconds: 3_500_000_000); withAnimation { listening.newUnlocks.removeAll() } }
            }
        }
        .animation(.spring(), value: listening.newUnlocks.map(\.def.id))
        .alert("Seemless", isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "")
        }
    }

    @ViewBuilder private var mini: some View {
        if player.current != nil {
            MiniPlayer { showNowPlaying = true }
        }
    }
}

/// The bar above the tab bar while something is loaded.
struct MiniPlayer: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let open: () -> Void

    var body: some View {
        if let t = player.current {
            HStack(spacing: 12) {
                ArtworkView(image: library.artwork(for: t), size: 40, corner: 5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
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
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 8).padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens Now Playing")
        }
    }
}
