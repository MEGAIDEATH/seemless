import SwiftUI
import SeemlessCore

/// What Seemless knows about its own problems; nothing leaves the device unless the user shares it here.
struct DiagnosticsView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject private var diagnostics = Diagnostics.shared
    @EnvironmentObject var library: LibraryModel
    @State private var events: [DiagnosticEvent] = []
    @State private var state: DiagnosticState?
    @State private var shared: ReportFiles? = nil
    @State private var confirmClear = false
    @State private var showInfo = false
    @State private var error: String? = nil

    private struct ReportFiles: Identifiable { let id = UUID(); let urls: [URL] }

    var body: some View {
        ThemedList {
            Section("Last Time") {
                if let p = diagnostics.log.previous {
                    LabeledContent("Ended", value: ending(p.ending)).accessibilityIdentifier("diagnostics.previousEnd")
                    if let s = p.state {
                        LabeledContent("Last seen", value: s.at.formatted(date: .abbreviated, time: .standard))
                        LabeledContent("Playing", value: s.playing ? "Yes" : "No")
                        LabeledContent("Memory", value: "\(s.memoryMB) MB")
                        LabeledContent("Temperature", value: s.thermal.capitalized)
                    }
                } else {
                    Text("No earlier run").foregroundStyle(Theme.secondaryText)
                }
            }
            if let s = state {
                Section("Now") {
                    LabeledContent("Audio engine", value: s.engineRunning ? "Running" : "Stopped")
                    LabeledContent("Background work", value: s.backgroundWork ?? "None")
                    LabeledContent("Memory", value: "\(s.memoryMB) MB")
                    LabeledContent("Temperature", value: s.thermal.capitalized)
                    LabeledContent("Audio dropouts", value: "\(s.dropouts)")
                }
            }
            Section("Widgets") {
                LabeledContent("Shared data", value: AppGroup.resolve() == nil ? "Not available" : "Available")
                LabeledContent("Last read by a widget", value: WidgetStore.lastRead().map { $0.formatted(date: .abbreviated, time: .standard) } ?? "Never")
            }
            Section("Reports from iOS") {
                if diagnostics.systemReports.isEmpty { Text("None").foregroundStyle(Theme.secondaryText) }
                ForEach(diagnostics.systemReports) { r in Text(r.summary).font(.footnote).textSelection(.enabled) }
            }
            Section("Recent Events") {
                if events.isEmpty { Text("None").foregroundStyle(Theme.secondaryText) }
                ForEach(Array(events.enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.name).font(.subheadline)
                        Text(line(e)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                Button { share() } label: { Label("Share Report…", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("diagnostics.share")
                Button("Clear Diagnostics", role: .destructive) { confirmClear = true }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { showInfo = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("About diagnostics")
        }
        .onAppear(perform: reload)
        .refreshable { reload() }
        .sheet(item: $shared) { ShareSheet(items: $0.urls) }
        .confirmationDialog("Clear all diagnostic events and reports?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Diagnostics", role: .destructive) { diagnostics.clear(); reload() }
        }
        .alert("About Diagnostics", isPresented: $showInfo) { Button("OK") {} } message: {
            Text("Seemless keeps its last 400 technical events and its latest state on this iPhone. Songs appear only as ids. There are no titles, lyrics, recordings or passwords, and nothing is sent unless you share a report.\n\nAn app cannot record every crash itself. iOS can deliver its own crash reports after a later launch, usually within a day, but does not always do so. “Without notice” can also mean that you closed Seemless in the app switcher.")
        }
        .alert("Seemless", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }

    private func reload() {
        diagnostics.touch()
        state = diagnostics.log.current.state
        events = Array(diagnostics.log.recent.suffix(100).reversed())
    }

    private func line(_ e: DiagnosticEvent) -> String {
        var s = e.at.formatted(date: .omitted, time: .standard) + " · " + e.category.rawValue
        if let t = e.trackId { s += " · " + String(t.uuidString.prefix(8)) }
        if let d = e.detail { s += " · " + d }
        return s
    }

    private func ending(_ e: DiagnosticSession.Ending) -> String {
        switch e {
        case .normal: return "Normally"
        case .inBackground: return "In the background"
        case .unexpected: return "Without notice"
        }
    }

    private func share() {
        do { shared = ReportFiles(urls: try diagnostics.exportFiles(library: library.diagnosticLines)) } catch let e { error = e.localizedDescription }
    }
}

extension LibraryModel {
    /// Sizes and the settings that decide what runs while music plays.
    var diagnosticLines: [String] {
        let s = settings
        let group = AppGroup.resolve()
        let shared = group.map { $0.id == AppGroup.configured ? "shared" : "shared under a renamed group" } ?? "not available"
        let read = WidgetStore.lastRead().map { ISO8601DateFormatter().string(from: $0) } ?? "never"
        return ["Songs: \(tracks.count), loops: \(loops.count), playlists: \(playlists.count), listens: \(history.records.count)",
                "Loop features: \(s.loopFeaturesEnabled), analyse on play: \(s.analyzeOnPlay), loop playback: \(s.loopPlayback)",
                "Gapless: \(s.gapless), AutoMix: \(s.autoMix.enabled), normalisation: \(s.normalizationEnabled), equalizer: \(s.eqEnabled)",
                "Background: \(s.nowPlayingBackground.rawValue), artwork animation: \(s.artworkAnimation.rawValue)",
                "Widget data: \(shared), written: \(WidgetStore.load() != nil), last read by a widget: \(read)"]
    }
}
