import SwiftUI
import SeemlessCore

struct RootView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var listening: ListeningService
    @State private var showNowPlaying = false

    /// The selected tab is kept here (and saved), so nothing — a theme change included — can send the
    /// user back to the first tab.
    @SceneStorage("selectedTab") private var tab = "library"

    var body: some View {
        tabs
            .background(RestoreHost(service: library.backup))
            .sheet(item: Binding(get: { library.pendingAlbumEdit.map(AlbumEditItem.init) }, set: { if $0 == nil { library.pendingAlbumEdit = nil } })) {
                AlbumEditorView(albumId: $0.id)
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

    /// On iOS 26.1 and later the mini-player is the tab view's bottom accessory: the system places it
    /// above the (floating) tab bar, so it never covers a tab button. Earlier versions put it in each
    /// tab's bottom safe-area inset, which sits above the classic tab bar.
    @ViewBuilder private var tabs: some View {
        if #available(iOS 26.1, *) {
            tabView(inset: false)
                .tabViewBottomAccessory(isEnabled: player.current != nil) { MiniPlayer(style: .accessory) { showNowPlaying = true } }
        } else {
            tabView(inset: true)
        }
    }

    private func tabView(inset: Bool) -> some View {
        TabView(selection: $tab) {
            LibraryView().miniInset(inset ? mini : nil)
                .tabItem { Label("Library", systemImage: "music.note.house") }.tag("library")
            SearchView().miniInset(inset ? mini : nil)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag("search")
            RecapView().miniInset(inset ? mini : nil)
                .tabItem { Label("Recap", systemImage: "chart.bar") }.tag("recap")
            LoopsTabView().miniInset(inset ? mini : nil)
                .tabItem { Label("Loops", systemImage: "infinity") }.tag("loops")
            SettingsView().miniInset(inset ? mini : nil)
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag("settings")
        }
    }

    private var mini: AnyView? {
        player.current == nil ? nil : AnyView(MiniPlayer(style: .floating) { showNowPlaying = true })
    }
}

private extension View {
    @ViewBuilder func miniInset(_ v: AnyView?) -> some View {
        if let v { safeAreaInset(edge: .bottom, spacing: 0) { v } } else { self }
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
                ArtworkImage(trackId: t.id, size: style == .accessory ? 32 : 40, corner: 5)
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
