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

    @State private var palette = ArtworkPalette.fallback
    @State private var animation: ArtworkStore.Animation?

    /// Coloured backgrounds are dark (an overlay keeps them dark), so text there is light whatever the theme.
    private var tinted: Bool { library.settings.nowPlayingBackground != .staticColor }
    private var secondary: Color { tinted ? Color.white.opacity(0.7) : Theme.secondaryText }

    /// Order (Part 11): artwork, title, artist, favourite, progress with More / Queue / Lyrics beside it,
    /// then the main controls. Loop controls and AutoMix follow only when they apply.
    var body: some View {
        NavigationStack {
            if let t = player.current {
                ScrollView {
                    VStack(spacing: 22) {
                        artwork(t).padding(.top, 12)
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(t.title).font(.title2.weight(.bold)).lineLimit(2)
                                    .accessibilityIdentifier("nowPlaying.title")
                                Text(t.displayArtist).font(.title3).foregroundStyle(secondary).lineLimit(1)
                            }
                            Spacer()
                            Button { library.toggleFavorite(t.id) } label: {
                                Image(systemName: library.track(t.id)?.favorite == true ? "heart.fill" : "heart").font(.title2).foregroundStyle(Theme.accent)
                            }
                            .accessibilityLabel(library.track(t.id)?.favorite == true ? "Remove from favourites" : "Add to favourites")
                        }
                        VStack(spacing: 10) {
                            progress
                            secondaryRow(t)
                        }
                        transport
                        if library.settings.visualizer {
                            VisualizerView(style: library.settings.visualizerStyle).frame(height: 60)
                        }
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
                            Text(player.decodedFormat).font(.caption).foregroundStyle(secondary)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
                .background(NowPlayingBackdrop(mode: library.settings.nowPlayingBackground, palette: palette))
                .environment(\.colorScheme, tinted ? .dark : (Theme.isDark ? .dark : .light))
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Close")
                    }
                }
                .toolbarBackground(.hidden, for: .navigationBar)
                .task(id: "\(t.id)#\(library.artworkRevision)") { loadVisuals(t) }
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

    @ViewBuilder private func artwork(_ t: Track) -> some View {
        let mode = library.settings.artworkAnimation
        AnimatedArtwork(mode: mode) {
            Group {
                if mode != .off, let a = animation {
                    AnimatedFrames(animation: a, playing: player.isPlaying, title: t.title)
                        .frame(width: 300, height: 300).clipShape(RoundedRectangle(cornerRadius: 14))
                } else {
                    ArtworkImage(trackId: t.id, size: 300, corner: 14, accessibilityTitle: t.title)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
        }
    }

    /// More, Queue and Lyrics: secondary actions, beside the progress bar rather than in the toolbar.
    private func secondaryRow(_ t: Track) -> some View {
        HStack(spacing: 0) {
            Menu {
                TrackMenu(track: t, onEditTags: { showTags = true }, onInfo: { showInfo = true })
            } label: { secondaryLabel("More", "ellipsis") }
            .accessibilityIdentifier("nowPlaying.more")
            Spacer()
            Button { showQueue = true } label: { secondaryLabel("Queue", "list.bullet") }
                .accessibilityIdentifier("nowPlaying.queue")
            Spacer()
            Button { showLyrics = true } label: { secondaryLabel("Lyrics", t.effectiveLyrics != nil ? "quote.bubble.fill" : "quote.bubble") }
                .accessibilityIdentifier("nowPlaying.lyrics")
        }
        .padding(.horizontal, 8)
    }

    private func secondaryLabel(_ title: String, _ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3).foregroundStyle(secondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(title)
    }

    private func loadVisuals(_ t: Track) {
        let store = library.artworkStore
        let key = "\(t.id.uuidString)#\(store.revision(t.id))"
        guard library.track(t.id)?.hasArtwork == true else { palette = .fallback; animation = nil; return }
        if let p = PaletteCache.shared.cached(key) { palette = p }
        let id = t.id
        DispatchQueue.global(qos: .userInitiated).async {
            let thumb = ArtworkStore.decode(store.url(id), maxPixel: 64)
            let p = PaletteCache.shared.palette(for: thumb, key: key)
            let anim = store.animation(id, maxPixel: 600)
            DispatchQueue.main.async {
                guard player.current?.id == id else { return }   // a later song is showing now
                palette = p; animation = anim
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
            .font(.caption.monospacedDigit()).foregroundStyle(secondary)
        }
    }

    private func marker(_ s: String) -> some View {
        Text(s).font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
            .frame(width: 14, height: 14).background(Theme.accent, in: Circle()).offset(y: -13)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").font(.title3).foregroundStyle(player.shuffleOn ? Theme.accent : secondary).frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel(player.shuffleOn ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel("Previous")
            Spacer()
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 72))
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                .accessibilityLabel("Next")
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? secondary : Theme.accent).frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(player.repeatMode == .off ? "Repeat off" : player.repeatMode == .all ? "Repeat all" : "Repeat one")
        }
        .foregroundStyle(.primary)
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
                        Text(loopStatus(t)).font(.caption).foregroundStyle(secondary).lineLimit(2)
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
