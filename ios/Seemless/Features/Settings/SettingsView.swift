import SwiftUI
import SeemlessCore

struct SettingsView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController

    private let crossfades: [Int?] = [nil, 0, 10, 25, 50, 100, 200]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Loop playback", isOn: binding(\.loopPlayback))
                    Toggle("Use the best detected loop", isOn: binding(\.useDetectedLoopByDefault))
                    Toggle("Find loops when a song plays", isOn: binding(\.analyzeOnPlay))
                    Toggle("Play the intro once", isOn: binding(\.playIntroOnce))
                    Picker("Crossfade at the seam", selection: binding(\.crossfadeOverrideMs)) {
                        ForEach(crossfades, id: \.self) { v in Text(v.map { "\($0) ms" } ?? "Automatic").tag(v) }
                    }
                } header: { Text("Smart Loop") } footer: {
                    Text("Automatic uses the crossfade measured for each loop: short when the waveforms line up at the seam, longer when they do not. 0 ms is a sample-exact cut.")
                }
                Section("Library") {
                    LabeledContent("Songs", value: "\(library.tracks.count)")
                    LabeledContent("Saved loops", value: "\(library.loops.count)")
                    LabeledContent("Storage used", value: ByteCountFormatter.string(fromByteCount: library.tracks.reduce(0) { $0 + $1.fileSize }, countStyle: .file))
                }
                Section {
                    Text("FLAC, WAV, AIFF, CAF, ALAC, AAC/M4A and MP3 are decoded by iOS. Ogg Vorbis is decoded by stb_vorbis (MIT / public domain). Ogg Opus, WMA, APE and DRM-protected Apple Music songs cannot be played.")
                        .font(.footnote)
                } header: { Text("Formats") }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("Loop detector", value: "Seemless 1.0 algorithm (v\(loopAlgorithmVersion))")
                    if player.engine.underruns.value > 0 {
                        LabeledContent("Audio dropouts this session", value: "\(player.engine.underruns.value)")
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func binding<T>(_ key: WritableKeyPath<PlayerSettings, T>) -> Binding<T> {
        Binding(get: { library.settings[keyPath: key] }, set: { v in
            library.settings[keyPath: key] = v
            player.applyLoop()
        })
    }
}
