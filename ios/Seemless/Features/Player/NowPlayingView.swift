import SwiftUI
import SeemlessCore

/// Now Playing, in three views that share the background, progress bar and controls, so they stay in
/// step: the artwork (large, with title, artist, favourite and More), the lyrics (small artwork and
/// title at the top, the sung line large in the middle) and the queue (pills for Shuffle, Repeat, loop
/// playback and AutoMix, then Continue Playing). Lyrics and Queue are switched from the bottom row.
/// Loop controls, the AutoMix notice, the visualiser and the format follow below the artwork view.
struct NowPlayingView: View {
    enum Pane: String { case artwork, lyrics, queue }
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var analysis: AnalysisService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pane: Pane = .artwork
    @State private var showCandidates = false
    @State private var showEditor = false
    @State private var showTags = false
    @State private var showInfo = false
    @State private var showFetcher = false
    @State private var download: DownloadRequest?

    @State private var palette = ArtworkPalette.fallback
    private struct LoadedAnimation { let trackId: UUID; let animation: ArtworkStore.Animation }
    @State private var animation: LoadedAnimation?

    /// Coloured backgrounds are dark (an overlay keeps them dark), so text there is light whatever the theme.
    private var tinted: Bool { library.settings.nowPlayingBackground != .staticColor }
    private var secondary: Color { tinted ? Color.white.opacity(0.65) : Theme.secondaryText }

    var body: some View {
        NavigationStack {
            if let t = player.current {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Capsule().fill(secondary.opacity(0.6)).frame(width: 40, height: 5).padding(.top, 6).padding(.bottom, 10)
                            .accessibilityHidden(true)
                        switch pane {
                        case .artwork: artworkPane(t, size: geo.size)
                        case .lyrics:
                            compactHeader(t)
                            LyricsPanel(trackId: t.id, secondary: secondary).frame(maxHeight: .infinity)
                            controls(t)
                        case .queue:
                            compactHeader(t)
                            QueuePanel(secondary: secondary).frame(maxHeight: .infinity)
                            controls(t)
                        }
                        bottomRow(t)
                    }
                    .padding(.horizontal, 24)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: pane)
                }
                .background(ZStack {
                    NowPlayingBackdrop(mode: library.settings.nowPlayingBackground, palette: palette)
                    // the design's smooth blurred artwork, over the artwork's colours
                    if library.settings.nowPlayingBackground == .artworkGradient && t.hasArtwork { BlurredArtworkBackground(trackId: t.id) }
                }.ignoresSafeArea())
                .environment(\.colorScheme, tinted ? .dark : (Theme.isDark ? .dark : .light))
                .toolbar(.hidden, for: .navigationBar)
                .task(id: "\(t.id)#\(library.artworkRevision)#\(library.settings.artworkAnimation.rawValue)") { loadVisuals(t) }
                .onReceive(ResourceGovernor.shared.memoryWarning) { animation = nil }
                .sheet(isPresented: $showCandidates) { CandidatesView(track: t) }
                .sheet(isPresented: $showEditor) { LoopEditorView(track: t, editing: editingLoop(t)) }
                .sheet(isPresented: $showTags) { TagEditorView(trackId: t.id) }
                .sheet(isPresented: $showInfo) { TrackInfoView(trackId: t.id) }
                .sheet(isPresented: $showFetcher) { MetadataFetcherSheet(target: .track(t.id)) }
                .sheet(item: $download) { DownloadSheet(request: $0) }
                .accessibilityAction(.escape) { dismiss() }
            } else {
                Text("Nothing is playing").foregroundStyle(Theme.secondaryText)
            }
        }
    }

    // MARK: panes

    /// Artwork, title row, progress and transport fill the screen; the rest is below, by scrolling.
    private func artworkPane(_ t: Track, size: CGSize) -> some View {
        let side = max(160, min(size.width - 48, size.height * 0.46))
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                artwork(t, side: side).padding(.top, 8).padding(.bottom, 26)
                titleRow(t).padding(.bottom, 18)
                controls(t)
                extras(t).padding(.top, 26)
            }
            .padding(.bottom, 16)
        }
    }

    private func titleRow(_ t: Track) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.title3.weight(.bold)).lineLimit(1)
                    .accessibilityIdentifier("nowPlaying.title")
                Text(t.displayArtist).font(.title3).foregroundStyle(secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            favouriteButton(t)
            moreMenu(t)
        }
    }

    /// Small artwork, title and artist (tap: back to the artwork), for the lyrics and queue views.
    private func compactHeader(_ t: Track) -> some View {
        HStack(spacing: 12) {
            Button { pane = .artwork } label: {
                HStack(spacing: 12) {
                    CurrentArtwork(loader: player.artwork, track: t, size: 64, corner: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.headline).lineLimit(1)
                        Text(t.displayArtist).font(.subheadline).foregroundStyle(secondary).lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the artwork")
            Spacer(minLength: 4)
            if pane == .queue { favouriteButton(t) }
            moreMenu(t)
        }
        .padding(.bottom, 12)
    }

    private func circleLabel(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(.primary)
            .frame(width: 36, height: 36).background(Circle().fill(.white.opacity(0.18)))
    }

    private func favouriteButton(_ t: Track) -> some View {
        let fav = library.track(t.id)?.favorite == true
        return Button { library.toggleFavorite(t.id) } label: { circleLabel(fav ? "heart.fill" : "heart") }
            .accessibilityLabel(fav ? "Remove from favourites" : "Add to favourites")
    }

    private func moreMenu(_ t: Track) -> some View {
        Menu {
            TrackMenu(track: t, onEditTags: { showTags = true }, onInfo: { showInfo = true }, onFetch: { showFetcher = true }, onDownload: { download = DownloadRequest(track: t) })
        } label: { circleLabel("ellipsis") }
        .accessibilityLabel("More")
        .accessibilityIdentifier("nowPlaying.more")
    }

    /// Progress and transport: the same in all three views.
    private func controls(_ t: Track) -> some View {
        VStack(spacing: 18) {
            PlaybackProgress(clock: player.clock, secondary: secondary)
            transport
            volume
        }
        .padding(.top, 8)
    }

    /// Lyrics and Queue: switch the middle of the screen (tap again to return to the artwork).
    private func bottomRow(_ t: Track) -> some View {
        HStack {
            paneButton(.lyrics, symbol: t.effectiveLyrics != nil ? "quote.bubble.fill" : "quote.bubble", label: "Lyrics")
                .accessibilityIdentifier("nowPlaying.lyrics")
            Spacer()
            // as in the design: the output button in the middle (the sheet closes with a swipe down,
            // its grabber or VoiceOver's escape gesture)
            OutputPickerButton(tint: UIColor(secondary), active: UIColor(Theme.accent))
                .frame(width: 44, height: 44)
                .accessibilityIdentifier("nowPlaying.output")
            Spacer()
            paneButton(.queue, symbol: "list.bullet", label: "Queue")
                .accessibilityIdentifier("nowPlaying.queue")
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
    }

    private func paneButton(_ p: Pane, symbol: String, label: String) -> some View {
        let on = pane == p
        return Button { pane = on ? .artwork : p } label: {
            Image(systemName: symbol).font(.title3).foregroundStyle(on ? Color.primary : secondary)
                .frame(width: 44, height: 44)
                .background(Circle().fill(on ? Color.white.opacity(0.2) : Color.clear))
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func extras(_ t: Track) -> some View {
        VStack(spacing: 20) {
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
    }

    @ViewBuilder private func artwork(_ t: Track, side: CGFloat) -> some View {
        let mode = library.settings.artworkAnimation
        AnimatedArtwork(mode: mode) {
            Group {
                if mode != .off, let a = animation, a.trackId == t.id {
                    AnimatedFrames(animation: a.animation, playing: player.isPlaying, title: t.title)
                        .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    CurrentArtwork(loader: player.artwork, track: t, size: side, corner: 12)
                }
            }
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
        }
    }

    private func loadVisuals(_ t: Track) {
        let store = library.artworkStore
        let key = "\(t.id.uuidString)#\(store.revision(t.id))"
        guard library.track(t.id)?.hasArtwork == true else { palette = .fallback; animation = nil; return }
        if let p = PaletteCache.shared.cached(key) { palette = p }
        let id = t.id
        // an animated file is only decoded when it will be shown moving
        let animated = library.settings.artworkAnimation != .off
        if !animated || animation?.trackId != id { animation = nil }
        DispatchQueue.global(qos: .userInitiated).async {
            let thumb = ArtworkStore.decode(store.url(id), maxPixel: 64)
            let p = PaletteCache.shared.palette(for: thumb, key: key)
            var anim: LoadedAnimation?
            if animated, let a = store.animation(id, maxPixel: 600) { anim = LoadedAnimation(trackId: id, animation: a) }
            let loaded = anim
            DispatchQueue.main.async {
                guard player.current?.id == id else { return }   // a later song is showing now
                palette = p; animation = loaded
            }
        }
    }

    /// The iPhone's volume, between a quiet and a loud speaker, as in the design.
    private var volume: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.caption).foregroundStyle(secondary).accessibilityHidden(true)
            SystemVolumeSlider(tint: UIColor(secondary)).frame(height: 34)
                .accessibilityIdentifier("nowPlaying.volume")
            Image(systemName: "speaker.wave.3.fill").font(.caption).foregroundStyle(secondary).accessibilityHidden(true)
        }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").font(.body.weight(.semibold)).foregroundStyle(player.shuffleOn ? Color.primary : secondary.opacity(0.8)).frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel(player.shuffleOn ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 34)) }
                .accessibilityLabel("Previous")
            Spacer()
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 54)).frame(width: 72, height: 72)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 34)) }
                .accessibilityLabel("Next")
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.body.weight(.semibold))
                    .foregroundStyle(player.repeatMode == .off ? secondary.opacity(0.8) : Color.primary).frame(minWidth: 44, minHeight: 44)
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

/// The playing song's artwork, enlarged and strongly blurred, darkened so light text stays readable.
/// A small thumbnail is scaled up, so the blur is cheap and drawn once per song (nothing animates).
struct BlurredArtworkBackground: View {
    let trackId: UUID
    var body: some View {
        GeometryReader { g in
            let side = max(g.size.width, g.size.height)
            ArtworkImage(trackId: trackId, size: 64, corner: 0)
                .scaleEffect(side / 64 * 1.3)
                .frame(width: g.size.width, height: g.size.height)
                .blur(radius: 40, opaque: true)
                .overlay(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                .drawingGroup()
        }
        .clipped()
        .transition(.opacity)
        .id(trackId)
        .accessibilityHidden(true)
    }
}
