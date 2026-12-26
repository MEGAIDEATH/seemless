import SwiftUI
import SeemlessCore

struct NowPlayingView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @Environment(\.dismiss) private var dismiss
    @State private var showCandidates = false
    @State private var showEditor = false
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showTags = false
    @State private var showInfo = false
    @State private var scrubMs: Double?

    var body: some View {
        NavigationStack {
            if let t = player.current {
                ScrollView {
                    VStack(spacing: 22) {
                        ArtworkImage(trackId: t.id, size: 300, corner: 14, accessibilityTitle: t.title)
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                            .scaleEffect(player.isPlaying ? 1 : 0.9)
                            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: player.isPlaying)
                            .padding(.top, 12)
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(t.title).font(.title2.weight(.bold)).lineLimit(2)
                                Text(t.displayArtist).font(.title3).foregroundStyle(Theme.secondaryText).lineLimit(1)
                            }
                            Spacer()
                            Button { library.toggleFavorite(t.id) } label: {
                                Image(systemName: library.track(t.id)?.favorite == true ? "heart.fill" : "heart").font(.title2).foregroundStyle(Theme.accent)
                            }
                            .accessibilityLabel(library.track(t.id)?.favorite == true ? "Remove from favourites" : "Add to favourites")
                        }
                        if library.settings.visualizer {
                            VisualizerView(style: library.settings.visualizerStyle).frame(height: 70)
                        }
                        progress
                        transport
                        modes
                        if let m = player.upcomingMix, let nt = library.track(m.trackId) {
                            HStack(spacing: 8) {
                                Image(systemName: player.mixing ? "waveform.path" : "arrow.triangle.merge").foregroundStyle(Theme.accent)
                                Text(player.mixing ? "Mixing into “\(nt.title)”" : "AutoMix into “\(nt.title)”: \(m.plan.style.label)").font(.footnote).lineLimit(2)
                                Spacer()
                                Button("Skip") { player.skipUpcomingMix() }.font(.footnote)
                            }
                            .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                        }
                        if library.settings.loopFeaturesEnabled { loopControls(t) }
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
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button { showLyrics = true } label: { Image(systemName: t.effectiveLyrics != nil ? "quote.bubble.fill" : "quote.bubble") }.accessibilityLabel("Lyrics")
                        Button { showQueue = true } label: { Image(systemName: "list.bullet") }.accessibilityLabel("Queue")
                        Menu {
                            TrackMenu(track: t, onEditTags: { showTags = true }, onInfo: { showInfo = true })
                        } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("More")
                    }
                }
                .sheet(isPresented: $showCandidates) { CandidatesView(track: t) }
                .sheet(isPresented: $showEditor) { LoopEditorView(track: t, editing: editingLoop(t)) }
                .sheet(isPresented: $showLyrics) { LyricsView(trackId: t.id) }
                .sheet(isPresented: $showQueue) { QueueView() }
                .sheet(isPresented: $showTags) { TagEditorView(trackId: t.id) }
                .sheet(isPresented: $showInfo) { TrackInfoView(trackId: t.id) }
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
                    Capsule().fill(Theme.surface.opacity(3)).frame(height: 6)
                    if let r = region, player.isLooping {
                        let a = Double(r.startFrame) / rate * 1000 / duration
                        let b = Double(r.endFrame) / rate * 1000 / duration
                        Rectangle().fill(Theme.accent.opacity(0.35)).frame(width: max(2, w * (b - a)), height: 6).offset(x: w * a)
                        marker("A").offset(x: w * a - 7)
                        marker("B").offset(x: w * b - 7)
                    }
                    Capsule().fill(Color.primary).frame(width: max(0, w * shown / duration), height: 6)
                    Circle().fill(Color.primary).frame(width: scrubMs == nil ? 12 : 20).offset(x: w * shown / duration - (scrubMs == nil ? 6 : 10))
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
        .foregroundStyle(.primary)
    }

    private var modes: some View {
        HStack {
            Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").font(.title3).foregroundStyle(player.shuffleOn ? Theme.accent : Theme.secondaryText) }
                .accessibilityLabel(player.shuffleOn ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.title3).foregroundStyle(player.repeatMode == .off ? Theme.secondaryText : Theme.accent)
            }
            .accessibilityLabel(player.repeatMode == .off ? "Repeat off" : player.repeatMode == .all ? "Repeat all" : "Repeat one")
        }
        .padding(.horizontal, 8)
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
        if library.track(t.id)?.unloopable == true { return "Never Loop This Song: plays to its end" }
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
