import SwiftUI
import UniformTypeIdentifiers
import SeemlessCore

struct SettingsView: View {
    @EnvironmentObject var mixes: MixService
    @EnvironmentObject var artistInfo: ArtistInfoService
    @EnvironmentObject var fetcher: MetadataFetcherService
    @EnvironmentObject var releases: ReleaseMonitorService
    @EnvironmentObject var appleMusic: AppleMusicAccess
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var collections: PersonalCollections
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var scrobbles: ScrobbleController
    @State private var exportURL: URL?
    @State private var importing = false
    @State private var importPlan: ImportPlan?
    @State private var importURL: URL?
    @State private var message: String?
    @State private var confirmClearHistory = false

    private let crossfades: [Int?] = [nil, 0, 10, 25, 50, 100, 200]

    /// Opened from Account (inside Home's navigation), so it has no navigation stack of its own.
    var body: some View {
            ThemedForm {
                Section("Appearance") {
                    NavigationLink { AppearanceView() } label: {
                        LabeledContent("Theme & Accent", value: "\(library.settings.theme.label) · \(library.settings.accentMode.label)")
                    }
                    .accessibilityIdentifier("settings.appearance")
                }
                Section {
                    Toggle("Enable Loop Features", isOn: binding(\.loopFeaturesEnabled))
                        .accessibilityIdentifier("settings.loopFeatures")
                    if library.settings.loopFeaturesEnabled {
                        Toggle("Loop playback", isOn: binding(\.loopPlayback))
                        Toggle("Use the best detected loop", isOn: binding(\.useDetectedLoopByDefault))
                        Toggle("Find loops when a song plays", isOn: binding(\.analyzeOnPlay))
                        Toggle("Play the intro once", isOn: binding(\.playIntroOnce))
                        Picker("Crossfade at the seam", selection: binding(\.crossfadeOverrideMs)) {
                            ForEach(crossfades, id: \.self) { v in Text(v.map { "\($0) ms" } ?? "Automatic").tag(v) }
                        }
                    }
                } header: { Text("Smart Loop") }
                Section {
                    Toggle("Gapless playback", isOn: binding(\.gapless))
                    NavigationLink { AutoMixSettings() } label: { LabeledContent("AutoMix", value: library.settings.autoMix.enabled ? library.settings.autoMix.style.label : "Off") }
                    NavigationLink { ShuffleSettingsView() } label: { LabeledContent("Shuffle", value: library.settings.shuffleSettings.mode == .smart ? "Smart" : "Standard") }
                } header: { Text("Playback") }
                Section {
                    NavigationLink { EqualizerView() } label: { LabeledContent("Equalizer", value: library.settings.eqEnabled ? library.settings.eqProfile.name : "Off") }
                    Toggle("Volume normalisation", isOn: binding(\.normalizationEnabled))
                    if library.settings.normalizationEnabled {
                        Picker("Level by", selection: binding(\.normalizationMode)) { ForEach(GainMode.allCases, id: \.self) { Text($0.label) } }
                        Picker("Target loudness", selection: binding(\.normalizationTargetLufs)) {
                            ForEach(LoudnessNormalization.targets, id: \.self) { Text(String(format: "%.0f LUFS", $0)) }
                        }
                    }
                } header: { Text("Sound") }
                Section {
                    NavigationLink("Last.fm & ListenBrainz") { ScrobbleSettingsView() }
                    Toggle("Online lyrics (LRCLIB)", isOn: plainBinding(\.onlineLyrics))
                    Toggle("Online artwork (MusicBrainz)", isOn: plainBinding(\.onlineArtwork))
                    if library.settings.onlineArtwork {
                        Button("Find Missing Artwork Now") {
                            library.fetchMissingArtwork(library.tracks.map(\.id)) { n in message = n == 0 ? "No new artwork was found." : "Found artwork for \(n) song\(n == 1 ? "" : "s")." }
                        }
                    }
                } header: { Text("Services") }
                Section {
                    Toggle("Keep listening history", isOn: plainBinding(\.historyEnabled))
                    Toggle("Milestone notices", isOn: plainBinding(\.achievementNotices))
                    Button("Clear Listening History", role: .destructive) { confirmClearHistory = true }
                } header: { Text("History") }
                Section {
                    Button { export() } label: { Label("Export Loops…", systemImage: "square.and.arrow.up") }
                    Button { importing = true } label: { Label("Import Loops…", systemImage: "square.and.arrow.down") }
                    NavigationLink { DuplicatesView() } label: { Label("Find Duplicates", systemImage: "square.on.square") }
                } header: { Text("Library") }
                Section {
                    NavigationLink { MusicFoldersView(service: library.folders) } label: { Label("Music Folders", systemImage: "folder") }
                    NavigationLink { BackupView(service: library.backup) } label: { Label("Backup & Restore", systemImage: "externaldrive") }
                        .accessibilityIdentifier("settings.backup")
                    NavigationLink { FilesExportView() } label: { Label("Export to Files", systemImage: "folder.badge.gearshape") }
                } header: { Text("Your Data") }
                Section {
                    Toggle("Personalised Mixes (For You)", isOn: Binding(get: { mixes.preferences.enabled }, set: { mixes.setEnabled($0) }))
                    Toggle("Online Discovery (New)", isOn: plainBinding(\.onlineDiscovery))
                        .accessibilityIdentifier("settings.onlineDiscovery")
                    Toggle("Online Information", isOn: plainBinding(\.onlineMetadata))
                        .accessibilityIdentifier("settings.onlineMetadata")
                    NavigationLink { ReleaseSettingsView() } label: { LabeledContent("New Releases", value: releases.isOn ? "On" : "Off") }
                        .accessibilityIdentifier("settings.releases")
                    NavigationLink { AppleMusicSettingsView() } label: { LabeledContent("Apple Music", value: appleMusic.ready ? "Connected" : "Public Catalogue") }
                        .accessibilityIdentifier("settings.appleMusic")
                    NavigationLink { ArtistInfoSettingsView() } label: { LabeledContent("Artist Information", value: "\(artistInfo.store.profiles.count) artists") }
                        .accessibilityIdentifier("settings.artistInfo")
                    NavigationLink { MetadataFetcherSettingsView() } label: { LabeledContent("Metadata Fetcher", value: fetcher.hasToken ? "On" : "Not Set Up") }
                        .accessibilityIdentifier("settings.fetcher")
                } header: { Text("Discovery") }
                Section {
                    Toggle("Live Activity", isOn: plainBinding(\.liveActivity))
                        .accessibilityIdentifier("settings.liveActivity")
                    LabeledContent("Widget data", value: WidgetStore.container == nil ? "Not available" : "Shared")
                } header: { Text("Widgets") }
                Section("Library") {
                    LabeledContent("Songs", value: "\(library.tracks.count)")
                    LabeledContent("Saved loops", value: "\(library.loops.count)")
                    LabeledContent("Storage used", value: ByteCountFormatter.string(fromByteCount: library.tracks.reduce(0) { $0 + $1.fileSize }, countStyle: .file))
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("Loop detector", value: "Seemless 1.0 algorithm (v\(loopAlgorithmVersion))")
                    if player.engine.underruns.value > 0 {
                        LabeledContent("Audio dropouts this session", value: "\(player.engine.underruns.value)")
                    }
                }
            }
            .navigationTitle("Settings")
            .settingsHelp(SettingsHelp.main)
            .sheet(item: Binding(get: { exportURL.map(ShareItem.init) }, set: { if $0 == nil { exportURL = nil } })) { ShareSheet(items: [$0.url]) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { r in
                guard case .success(let url) = r else { return }
                do { importURL = url; importPlan = try library.importPlan(url, replaceManual: false) } catch { message = error.localizedDescription }
            }
            .sheet(item: Binding(get: { importPlan.map { PlanItem(plan: $0) } }, set: { if $0 == nil { importPlan = nil } })) { item in
                ImportPlanView(plan: item.plan, url: importURL) { importPlan = nil }
            }
            .alert("Seemless", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} } message: { Text(message ?? "") }
            .confirmationDialog("Clear all listening history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { library.clearHistory(); collections.forgetReplays() }
            } message: { Text("Recaps, Replays and statistics start again. Milestones you reached are kept.") }
    }

    private func export() {
        do { exportURL = try library.exportLoops() } catch { message = "The export failed: \(error.localizedDescription)" }
    }

    /// Settings that change what the engine plays. Appearance and service settings use
    /// `plainBinding` so changing them never touches playback.
    private func binding<T>(_ key: WritableKeyPath<PlayerSettings, T>) -> Binding<T> {
        Binding(get: { library.settings[keyPath: key] }, set: { v in
            library.settings[keyPath: key] = v
            player.applyLoop()
            player.applySoundSettings()
        })
    }

    private func plainBinding<T>(_ key: WritableKeyPath<PlayerSettings, T>) -> Binding<T> {
        Binding(get: { library.settings[keyPath: key] }, set: { library.settings[keyPath: key] = $0 })
    }
}

struct ShareItem: Identifiable { let url: URL; var id: String { url.path } }
struct PlanItem: Identifiable { let plan: ImportPlan; let id = UUID() }

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// What an import will do, before anything changes.
struct ImportPlanView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State var plan: ImportPlan
    let url: URL?
    let done: () -> Void
    @State private var replaceManual = false

    var body: some View {
        NavigationStack {
            ThemedList(grouped: true) {
                Section {
                    LabeledContent("Will be saved", value: "\(plan.count(.apply))")
                    LabeledContent("Already saved", value: "\(plan.count(.alreadyPresent))")
                    LabeledContent("Own manual loop kept", value: "\(plan.count(.conflictManual))")
                    LabeledContent("No matching song", value: "\(plan.count(.unmatched))")
                    LabeledContent("Not valid for the file", value: "\(plan.count(.invalid))")
                    if plan.count(.conflictManual) > 0 || replaceManual {
                        Toggle("Replace my manual loops", isOn: $replaceManual)
                            .onChange(of: replaceManual) { v in if let url, let p = try? library.importPlan(url, replaceManual: v) { plan = p } }
                    }
                }
                Section("Songs") {
                    ForEach(Array(plan.items.enumerated()), id: \.offset) { _, i in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.entry.metadata.title).font(.subheadline)
                            Text(i.note).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
            }
            .navigationTitle("Import Loops")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { library.applyImport(plan); player.applyLoop(); done(); dismiss() }.disabled(plan.count(.apply) == 0)
                }
            }
        }
    }
}

struct AutoMixSettings: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    var body: some View {
        ThemedForm {
            Section {
                Toggle("AutoMix", isOn: b(\.enabled))
                Picker("Transition", selection: b(\.style)) { ForEach(MixStyle.allCases, id: \.self) { Text($0.label) } }
                if library.settings.autoMix.style == .crossfade {
                    Stepper("Crossfade \(Int(library.settings.autoMix.crossfadeSec)) s", value: b(\.crossfadeSec), in: 1...12)
                }
            }
        }
        .navigationTitle("AutoMix")
        .settingsHelp([SettingsHelp.autoMix])
    }
    private func b<T>(_ k: WritableKeyPath<MixPreferences, T>) -> Binding<T> {
        Binding(get: { library.settings.autoMix[keyPath: k] }, set: { library.settings.autoMix[keyPath: k] = $0; player.applySoundSettings() })
    }
}

struct ShuffleSettingsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        ThemedForm {
            Picker("Shuffle", selection: b(\.mode)) { Text("Smart").tag(ShuffleMode.smart); Text("Standard").tag(ShuffleMode.standard) }
            if library.settings.shuffleSettings.mode == .smart {
                Toggle("Move often-skipped songs later", isOn: b(\.skipAware))
                VStack(alignment: .leading) { Text("Skip influence"); Slider(value: b(\.skipBiasStrength), in: 0...1) }
                VStack(alignment: .leading) { Text("Avoid same artist/album back to back"); Slider(value: b(\.diversityStrength), in: 0...1) }
                Toggle("Play recently heard songs later", isOn: b(\.deprioritizeRecent))
            }
        }
        .navigationTitle("Shuffle")
        .settingsHelp([SettingsHelp.shuffle])
    }
    private func b<T>(_ k: WritableKeyPath<ShuffleSettings, T>) -> Binding<T> {
        Binding(get: { library.settings.shuffleSettings[keyPath: k] }, set: { library.settings.shuffleSettings[keyPath: k] = $0 })
    }
}

struct ScrobbleSettingsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var scrobbles: ScrobbleController
    @Environment(\.openURL) private var openURL
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var lbToken = ""

    var body: some View {
        ThemedForm {
            Section {
                if let u = scrobbles.lastFmUser {
                    LabeledContent("Connected", value: u)
                    Toggle("Scrobble to Last.fm", isOn: Binding(get: { library.settings.lastFmEnabled }, set: { library.settings.lastFmEnabled = $0 }))
                    Button("Disconnect", role: .destructive) { scrobbles.disconnectLastFm() }
                } else {
                    if !scrobbles.hasLastFmApp {
                        TextField("API key", text: $apiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Shared secret", text: $apiSecret)
                        Button("Save API Account") { scrobbles.setLastFmApp(key: apiKey, secret: apiSecret); apiKey = ""; apiSecret = "" }
                            .disabled(apiKey.isEmpty || apiSecret.isEmpty)
                    } else if scrobbles.pendingLastFmToken == nil {
                        Button("Connect Last.fm") { scrobbles.beginLastFmAuth { if let u = $0 { openURL(u) } } }
                    } else {
                        Text("Approve Seemless on the Last.fm page, then come back.").font(.footnote)
                        Button("I Approved It") { scrobbles.finishLastFmAuth() }
                    }
                }
            } header: { Text("Last.fm") }
            Section {
                if let u = scrobbles.listenBrainzUser {
                    LabeledContent("Connected", value: u)
                    Toggle("Submit to ListenBrainz", isOn: Binding(get: { library.settings.listenBrainzEnabled }, set: { library.settings.listenBrainzEnabled = $0 }))
                    Button("Disconnect", role: .destructive) { scrobbles.disconnectListenBrainz() }
                } else {
                    SecureField("User token", text: $lbToken)
                    Button("Connect ListenBrainz") { scrobbles.connectListenBrainz(token: lbToken); lbToken = "" }.disabled(lbToken.isEmpty)
                }
            } header: { Text("ListenBrainz") }
            Section {
                LabeledContent("Waiting to be sent", value: "\(library.history.scrobbleQueue.pendingCount)")
                Button("Send Now") { scrobbles.flush() }
                if let s = scrobbles.status { Text(s).font(.footnote).foregroundStyle(Theme.secondaryText) }
            }
        }
        .navigationTitle("Scrobbling")
        .settingsHelp([SettingsHelp.lastFm, SettingsHelp.listenBrainz, SettingsHelp.scrobbleRules])
    }
}
