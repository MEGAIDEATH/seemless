import SwiftUI
import SeemlessCore

struct NowPlayingView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @Environment(\.dismiss) private var dismiss
    @State private var showCandidates = false
    @State private var showEditor = false
    @State private var showLyrics = false
    @State private var scrubMs: Double?

    var body: some View {
        NavigationStack {
            if let t = player.current {
                ScrollView {
                    VStack(spacing: 22) {
                        ArtworkView(image: library.artwork(for: t), size: 300, corner: 14)
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                            .scaleEffect(player.isPlaying ? 1 : 0.9)
                            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: player.isPlaying)
                            .padding(.top, 12)
                        VStack(spacing: 4) {
                            Text(t.title).font(.title2.weight(.bold)).multilineTextAlignment(.center).lineLimit(2)
                            Text(t.displayArtist).font(.title3).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        progress
                        transport
                        loopControls(t)
                        if !player.decodedFormat.isEmpty {
                            Text(player.decodedFormat).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 24)
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Close")
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if t.lyrics != nil {
                            Button { showLyrics = true } label: { Image(systemName: "quote.bubble") }.accessibilityLabel("Lyrics")
                        }
                    }
                }
                .sheet(isPresented: $showCandidates) { CandidatesView(track: t) }
                .sheet(isPresented: $showEditor) { LoopEditorView(track: t, editing: editingLoop(t)) }
                .sheet(isPresented: $showLyrics) { LyricsView(track: t) }
            } else {
                Text("Nothing is playing").foregroundStyle(Theme.secondaryText)
            }
        }
    }

    // MARK: progress with loop markers

    private var progress: some View {
        let duration = Double(max(player.durationMs, 1))
        let shown = scrubMs ?? Double(player.positionMs)
        let region = player.preview?.region ?? player.resolved?.region
        let rate = Double(max(player.engine.sampleRate, 1))
        return VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18)).frame(height: 6)
                    if let r = region, player.isLooping {
                        let a = Double(r.startFrame) / rate * 1000 / duration
                        let b = Double(r.endFrame) / rate * 1000 / duration
                        Rectangle().fill(Theme.accent.opacity(0.35)).frame(width: max(2, w * (b - a)), height: 6).offset(x: w * a)
                        marker("A").offset(x: w * a - 7)
                        marker("B").offset(x: w * b - 7)
                    }
                    Capsule().fill(Color.white).frame(width: max(0, w * shown / duration), height: 6)
                    Circle().fill(Color.white).frame(width: scrubMs == nil ? 12 : 20).offset(x: w * shown / duration - (scrubMs == nil ? 6 : 10))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in scrubMs = min(max(Double(v.location.x / w), 0), 1) * duration }
                    .onEnded { _ in if let ms = scrubMs { player.seek(toMs: Int64(ms)) }; scrubMs = nil })
            }
            .frame(height: 30)
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatTime(Int64(shown))) of \(formatTime(player.durationMs))")
            .accessibilityAdjustableAction { dir in
                let step: Int64 = 10_000
                player.seek(toMs: max(0, min(player.durationMs, player.positionMs + (dir == .increment ? step : -step))))
            }
            HStack {
                Text(formatTime(Int64(shown)))
                Spacer()
                Text("-" + formatTime(player.durationMs - Int64(shown)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
        }
    }

    private func marker(_ s: String) -> some View {
        Text(s).font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
            .frame(width: 14, height: 14).background(Theme.accent, in: Circle()).offset(y: -13)
    }

    private var transport: some View {
        HStack(spacing: 44) {
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel("Previous")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 72))
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                .accessibilityLabel("Next")
        }
        .foregroundStyle(.white)
    }

    // MARK: loop

    @ViewBuilder private func loopControls(_ t: Track) -> some View {
        VStack(spacing: 12) {
            if let p = player.preview {
                HStack {
                    Image(systemName: "ear")
                    Text("Previewing \(p.label)").lineLimit(1)
                    Spacer()
                    Button("Stop Preview") { player.endPreview() }
                }
                .font(.subheadline).padding(12).background(Theme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            }
            Button { player.setLoopPlayback(!library.settings.loopPlayback) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "infinity").font(.title3.weight(.bold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.settings.loopPlayback ? "Loop playback on" : "Loop playback off").font(.headline)
                        Text(loopStatus(t)).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                    }
                    Spacer()
                    if player.isLooping { Pill(text: "LOOPING") }
                }
                .padding(14)
                .background(player.isLooping ? Theme.accent.opacity(0.2) : Theme.surface, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Turns repeating the song's loop on or off")
            HStack(spacing: 12) {
                Button { showCandidates = true } label: { Label("Loop Candidates", systemImage: "wand.and.stars").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { showEditor = true } label: { Label("Edit Loop", systemImage: "slider.horizontal.below.square.filled.and.square").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func loopStatus(_ t: Track) -> String {
        if let r = player.resolved {
            let what: String
            switch r.source {
            case .saved(let id): what = library.loops.first { $0.id == id }?.displayName ?? "Saved loop"
            case .detected: what = "Best detected loop"
            }
            return "\(what): \(formatTime(r.startMs)) – \(formatTime(r.endMs))"
        }
        switch analysis.status[t.id] {
        case .queued?, .running?: return "Finding loop points…"
        case .failed(let m)?: return "Analysis failed: \(m)"
        case nil:
            if let a = library.analysis(for: t.id), a.result.candidates.isEmpty { return a.result.message ?? LoopAnalyzer.noLoopMessage }
            return library.settings.useDetectedLoopByDefault ? "No loop yet" : "No saved loop chosen"
        }
    }

    private func editingLoop(_ t: Track) -> SavedLoop? {
        guard case .saved(let id)? = player.resolved?.source else { return nil }
        return library.loops.first { $0.id == id }
    }
}
