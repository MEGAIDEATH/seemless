import SwiftUI
import SeemlessCore

/// The three best detected loops for a song: preview, use, or fine-tune each one.
struct CandidatesView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var editing: LoopCandidate?

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if let a = library.analysis(for: track.id), a.isCurrent {
                    if a.result.candidates.isEmpty {
                        Section { Text(a.result.message ?? LoopAnalyzer.noLoopMessage).foregroundStyle(Theme.secondaryText) }
                    } else {
                        Section {
                            ForEach(Array(a.result.candidates.enumerated()), id: \.offset) { i, c in candidateRow(i, c) }
                        } header: {
                            Text(a.result.tempoBpm.map { "Tempo about \(Int($0.rounded())) BPM" } ?? "No steady tempo")
                        } footer: {
                            Text("Scores combine timbre, harmony, loudness, waveform match at the seam, beat alignment and length. Loops under 8 s or scoring under 55% are not offered.")
                        }
                    }
                }
            }
            .navigationTitle("Loop Candidates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { player.endPreview(); dismiss() } }
            }
            .sheet(item: $editing) { c in
                LoopEditorView(track: track, editing: nil, initial: LoopRegion(startFrame: c.startFrame, endFrame: c.endFrame,
                                                                                crossfadeFrames: c.crossfadeMs * c.sampleRate / 1000, correlation: c.seamCorrelation))
            }
            .onAppear { analysis.analyze(track) }
        }
    }

    @ViewBuilder private var statusSection: some View {
        let status = analysis.status[track.id]
        Section {
            switch status {
            case .queued?:
                Label("Waiting to analyse…", systemImage: "hourglass")
            case .running(let p)?:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Finding loop points… \(Int(p * 100))%")
                    ProgressView(value: Double(p))
                }
                Button("Cancel", role: .destructive) { analysis.cancel(track.id) }
            case .failed(let m)?:
                Label(m, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
                Button("Try Again") { analysis.analyze(track, force: true) }
            case nil:
                if let a = library.analysis(for: track.id) {
                    Text("Analysed in \(String(format: "%.1f", Double(a.result.analysisMillis) / 1000)) s\(a.result.exhaustive ? " (thorough search)" : "")")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    if !a.result.exhaustive {
                        Button { analysis.analyze(track, thorough: true, force: true) } label: { Label("Search Thoroughly (slower)", systemImage: "scope") }
                    }
                    Button { analysis.analyze(track, force: true) } label: { Label("Analyse Again", systemImage: "arrow.clockwise") }
                } else {
                    Button { analysis.analyze(track) } label: { Label("Find Loops", systemImage: "wand.and.stars") }
                }
            }
        }
    }

    private func candidateRow(_ i: Int, _ c: LoopCandidate) -> some View {
        let region = LoopRegion(startFrame: c.startFrame, endFrame: c.endFrame, crossfadeFrames: c.crossfadeMs * c.sampleRate / 1000, correlation: c.seamCorrelation)
        let label = "Candidate \(i + 1)"
        let previewing = player.preview?.label == label && player.current?.id == track.id
        let inUse = player.resolved?.region.startFrame == region.startFrame && player.resolved?.region.endFrame == region.endFrame && player.current?.id == track.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).font(.headline)
                if i == 0 { Pill(text: "BEST") }
                if inUse { Pill(text: "IN USE", color: .green) }
                Spacer()
                Text("\(Int((c.score * 100).rounded()))%").font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(Theme.accent)
            }
            Text("\(formatTime(c.startMs)) → \(formatTime(c.endMs))  ·  \(String(format: "%.1f", Double(c.durationMs) / 1000)) s  ·  \(Int((c.coverage * 100).rounded()))% of the song")
                .font(.subheadline.monospacedDigit())
            Text(c.explanation).font(.caption).foregroundStyle(Theme.secondaryText)
            HStack {
                Button {
                    if previewing { player.endPreview() } else { player.startPreview(region, label: label, for: track) }
                } label: { Label(previewing ? "Stop" : "Preview", systemImage: previewing ? "stop.fill" : "play.fill") }
                    .buttonStyle(.bordered)
                Button {
                    library.saveLoop(SavedLoop(trackId: track.id, startFrame: c.startFrame, endFrame: c.endFrame, sampleRate: c.sampleRate,
                                               crossfadeMs: c.crossfadeMs, correlation: c.seamCorrelation, origin: .detected,
                                               trackTitle: track.title, trackArtist: track.artist))
                    player.endPreview()
                    if player.current?.id == track.id { player.applyLoop() }
                } label: { Label("Use", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent)
                Button { player.endPreview(); editing = c } label: { Label("Adjust", systemImage: "slider.horizontal.3") }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 6)
    }
}

extension LoopCandidate: Identifiable {
    public var id: String { "\(startFrame)-\(endFrame)" }
}
