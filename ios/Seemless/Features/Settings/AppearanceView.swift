import SwiftUI
import SeemlessCore

/// Theme and accent. Every change applies at once, in place: the tab, navigation and playback stay as
/// they are (nothing here touches the audio engine), and the choice is saved with the other settings.
struct AppearanceView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController

    private func set<T>(_ key: WritableKeyPath<PlayerSettings, T>) -> Binding<T> {
        Binding(get: { library.settings[keyPath: key] }, set: { library.settings[keyPath: key] = $0 })
    }

    private let swatches: [Int] = [0xFA2D48, 0xFF6B35, 0xF59E0B, 0x34D399, 0x3DDBB5, 0x38BDF8, 0x6E8BFF, 0xB388FF, 0xFB7185, 0xE5E5EA]

    var body: some View {
        ThemedForm {
            Section("Theme") {
                Picker("Theme", selection: set(\.theme)) { ForEach(AppTheme.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .tint(themeObserver.palette.accent)
                    // a menu picker keeps the tint it was created with: give it a new identity when the accent changes
                    .id(themeObserver.palette.accent.hexValue)
                    .accessibilityIdentifier("appearance.theme")
                if library.settings.theme == .classic {
                    Picker("Mode", selection: set(\.themeMode)) {
                        Text("System").tag(ThemeMode.system); Text("Light").tag(ThemeMode.light); Text("Dark").tag(ThemeMode.dark)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("appearance.mode")
                }
                if library.settings.theme == .cosmic {
                    Toggle("Animated starfield", isOn: set(\.cosmicStarfield))
                        .accessibilityIdentifier("appearance.starfield")
                }
                if library.settings.theme == .custom {
                    ColorPicker("Background", selection: Binding(get: { Color(hex: library.settings.customBackground) },
                                                                 set: { library.settings.customBackground = $0.hexValue }), supportsOpacity: false)
                }
            }
            Section {
                Picker("Accent", selection: set(\.accentMode)) { ForEach(AccentMode.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("appearance.accentMode")
                if library.settings.accentMode == .custom {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(swatches, id: \.self) { hex in
                                Button { library.settings.accentColor = hex } label: {
                                    Circle().fill(Color(hex: hex)).frame(width: 34, height: 34)
                                        .overlay(Circle().strokeBorder(Color.primary, lineWidth: library.settings.accentColor == hex ? 3 : 0))
                                }
                                .buttonStyle(.borderless) // several buttons in one form row: each must act alone
                                .accessibilityLabel(String(format: "Colour #%06X", hex))
                                .accessibilityAddTraits(library.settings.accentColor == hex ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    ColorPicker("Any colour", selection: Binding(get: { Color(hex: library.settings.accentColor) },
                                                                 set: { library.settings.accentColor = $0.hexValue }), supportsOpacity: false)
                }
                HStack {
                    Text("Preview")
                    Spacer()
                    Text("Play").font(.subheadline.weight(.semibold)).foregroundStyle(themeObserver.palette.onAccent)
                        .padding(.horizontal, 16).padding(.vertical, 7).background(themeObserver.palette.accent, in: Capsule())
                    Image(systemName: "heart.fill").foregroundStyle(themeObserver.palette.accent)
                }
            } header: { Text("Accent") }
            Section {
                Picker("Background", selection: set(\.nowPlayingBackground)) {
                    ForEach(NowPlayingBackground.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("appearance.nowPlayingBackground")
                Picker("Artwork Animation", selection: set(\.artworkAnimation)) {
                    ForEach(ArtworkAnimation.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("appearance.artworkAnimation")
                Toggle("Visualizer on Now Playing", isOn: set(\.visualizer))
                if library.settings.visualizer {
                    Picker("Visualizer style", selection: set(\.visualizerStyle)) { ForEach(VisualizerStyle.allCases, id: \.self) { Text($0.label) } }
                }
            } header: { Text("Now Playing") }
        }
        .navigationTitle("Theme & Accent")
        .settingsHelp([SettingsHelp.accent, SettingsTopic(title: "Artwork animation", text: ArtworkAnimation.allCases.map { "\($0.label): \($0.explanation)" }.joined(separator: "\n")), SettingsHelp.nowPlayingLook])
    }
}
