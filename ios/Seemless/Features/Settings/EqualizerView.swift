import SwiftUI
import SeemlessCore

/// Ten-band graphic equalizer (31 Hz – 16 kHz, ±12 dB), presets, preamp and clipping protection —
/// the Android equalizer. It runs in Seemless's own audio chain, so it applies during loops and
/// AutoMix transitions without any seam.
struct EqualizerView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var naming = false
    @State private var name = ""

    private var profile: EqProfile { library.settings.eqProfile }

    var body: some View {
        ThemedForm {
            Section {
                Toggle("Equalizer", isOn: Binding(get: { library.settings.eqEnabled }, set: { library.settings.eqEnabled = $0; player.applySoundSettings() }))
                Menu {
                    ForEach(EqProfile.presets + library.settings.eqCustomPresets, id: \.name) { p in Button(p.name) { set(p) } }
                } label: { LabeledContent("Preset", value: profile.name) }
            }
            Section {
                ResponseCurve(profile: profile).frame(height: 110).listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                ForEach(GraphicEqualizer.bandsHz.indices, id: \.self) { i in
                    HStack {
                        Text(label(GraphicEqualizer.bandsHz[i])).font(.caption.monospacedDigit()).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(get: { profile.gainsDb[i] }, set: { v in var p = profile; p.gainsDb[i] = (v * 2).rounded() / 2; p.name = "Custom"; set(p) }),
                               in: -GraphicEqualizer.maxDb...GraphicEqualizer.maxDb)
                        Text(String(format: "%+.1f", profile.gainsDb[i])).font(.caption.monospacedDigit()).frame(width: 44, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(label(GraphicEqualizer.bandsHz[i])) band")
                }
            } header: { Text("Bands") }
            Section {
                HStack {
                    Text("Preamp")
                    Slider(value: Binding(get: { profile.preampDb }, set: { var p = profile; p.preampDb = ($0 * 2).rounded() / 2; set(p) }), in: -12...12)
                    Text(String(format: "%+.1f", profile.preampDb)).font(.caption.monospacedDigit()).frame(width: 44, alignment: .trailing)
                }
                Toggle("Clipping protection", isOn: Binding(get: { profile.clippingProtection }, set: { var p = profile; p.clippingProtection = $0; set(p) }))
            } footer: { Text("Clipping protection lowers the level by the largest boost, so boosting a band cannot distort.") }
            Section {
                Button("Save as Preset…") { name = ""; naming = true }
                Button("Reset to Flat") { set(.flat) }
                if library.settings.eqCustomPresets.contains(where: { $0.name == profile.name }) {
                    Button("Delete Preset", role: .destructive) { library.settings.eqCustomPresets.removeAll { $0.name == profile.name } }
                }
            }
        }
        .navigationTitle("Equalizer")
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                var p = profile; p.name = name.isEmpty ? "My Preset" : name
                library.settings.eqCustomPresets.removeAll { $0.name == p.name }
                library.settings.eqCustomPresets.append(p)
                set(p)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func set(_ p: EqProfile) { library.settings.eqProfile = p; player.applySoundSettings() }
    private func label(_ hz: Double) -> String { hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))" }
}

/// The equalizer's actual magnitude response (computed from the filters).
struct ResponseCurve: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let profile: EqProfile
    var body: some View {
        Canvas { ctx, size in
            let eq = GraphicEqualizer(sampleRate: 48_000, channels: 1)
            eq.setProfile(profile)
            var p = Path()
            for i in 0...120 {
                let hz = 20 * pow(20_000.0 / 20, Double(i) / 120)
                let db = max(-15, min(15, eq.responseDb(hz)))
                let pt = CGPoint(x: size.width * CGFloat(i) / 120, y: size.height * CGFloat(0.5 - db / 30))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: size.height / 2)); $0.addLine(to: CGPoint(x: size.width, y: size.height / 2)) }, with: .color(.secondary.opacity(0.4)))
            ctx.stroke(p, with: .color(Theme.accent), lineWidth: 2.5)
        }
        .accessibilityHidden(true)
    }
}

/// Songs that look like copies of each other; the best-quality copy is marked. Nothing is deleted
/// unless the user removes a copy.
struct DuplicatesView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @State private var groups: [DuplicateGroup] = []
    @State private var loading = true
    @State private var pendingRemove: Track?

    var body: some View {
        ThemedList(grouped: true) {
            if !loading && groups.isEmpty { Text("No duplicates found.").foregroundStyle(Theme.secondaryText) }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                Section(g.kind.label) {
                    ForEach(g.tracks, id: \.id) { c in
                        if let t = library.track(c.id) {
                            HStack {
                                TrackRow(track: t)
                                if c.id == g.keep { Pill(text: "BEST") }
                            }
                            .swipeActions { Button(role: .destructive) { pendingRemove = t } label: { Label("Remove", systemImage: "trash") } }
                        }
                    }
                }
            }
        }
        .navigationTitle("Duplicates")
        .overlay { if loading { ProgressView("Comparing files…") } }
        .task { await scan() }
        .confirmationDialog("Remove “\(pendingRemove?.title ?? "")” from Seemless?", isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }), titleVisibility: .visible) {
            Button("Remove This Copy", role: .destructive) {
                if let t = pendingRemove { if player.current?.id == t.id { player.stop() }; library.remove([t.id]) }
                pendingRemove = nil
                Task { await scan() }
            }
        }
    }

    @MainActor private func scan() async {
        loading = true
        let tracks = library.tracks
        let urls = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, library.fileURL($0)) })
        let result = await Task.detached(priority: .userInitiated) { () -> [DuplicateGroup] in
            let cands = tracks.map { t in
                DupCandidate(id: t.id, title: t.title, artist: t.artist, durationMs: t.durationMs, sizeBytes: t.fileSize,
                             quickHash: t.contentHash ?? (try? FileIdentity.quickHash(urls[t.id]!)), codec: t.format, sampleRate: t.sampleRate,
                             bitDepth: t.bitDepth, bitrate: t.durationMs > 0 ? Int(t.fileSize * 8000 / t.durationMs) : nil)
            }
            return Duplicates.find(cands)
        }.value
        groups = result
        loading = false
    }
}
