import SwiftUI
import SeemlessCore

/// Now Playing fills the whole screen, in three views that share the background, the cover, progress bar and
/// controls, so these stay where they are: the artwork (large, with title, artist, album, favourite and More), the
/// lyrics (small artwork and title at the top, the sung line large in the middle) and the queue (pills for
/// Shuffle, Repeat, loop playback and AutoMix, then Continue Playing). Lyrics and Queue are switched from
/// the bottom row; loop controls are in the button beside the heart. Pulling the screen down closes it.
struct NowPlayingView: View {
    enum Pane: String { case artwork, lyrics, queue }
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var motion: MotionArtworkService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pane: Pane = .artwork
    @ObservedObject private var own = OwnArtwork.shared
    private struct FullPicture { let trackId: UUID; let image: UIImage }
    @State private var fullPicture: FullPicture?
    @State private var sheet: NowPlayingSheet?
    @State private var share: ShareSubject?
    /// How far the screen is pulled down.
    @State private var pull: CGFloat = 0
    /// Height of the name and the artist under the cover, at the text size in use.
    @ScaledMetric(relativeTo: .title3) private var nameHeight: CGFloat = 54

    @State private var palette = ArtworkPalette.fallback
    private struct LoadedAnimation { let trackId: UUID; let animation: ArtworkStore.Animation }
    @State private var animation: LoadedAnimation?

    /// Coloured backgrounds are dark (an overlay keeps them dark), so text there is light whatever the theme.
    private var tinted: Bool { library.settings.nowPlayingBackground != .staticColor }
    private var secondary: Color { tinted ? Color.white.opacity(0.65) : Theme.secondaryText }

    var body: some View {
        Group {
            if let t = player.current { screen(t) }
            else {
                VStack(spacing: 16) {
                    Text("Nothing is playing").foregroundStyle(Theme.secondaryText)
                    Button("Close") { dismiss() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).themedBackground()
            }
        }
        .offset(y: pull)
        .preferredColorScheme(tinted && player.current != nil ? .dark : nil)   // the status bar over the dark background
        .clearCoverBackground()
    }

    private func screen(_ t: Track) -> some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                grabber
                if typeSize.isAccessibilitySize { largeText(t, size: geo.size) }
                else {
                    GeometryReader { g in stage(t, place: g.size, screen: geo.size.width) }.frame(maxHeight: .infinity)
                    controls(gap: 14 + spare(geo.size) * 0.2)
                }
                bottomRow(t)
            }
            .padding(.horizontal, Self.edge)
        }
        .background(ZStack {
            // the artwork's colours are partly clear, and so is the cover the player is shown in
            if tinted { Color.black }
            NowPlayingBackdrop(mode: library.settings.nowPlayingBackground, palette: palette)
        }
        .clipShape(RoundedRectangle(cornerRadius: pull > 0 ? 38 : 0, style: .continuous))
        .ignoresSafeArea())
        .environment(\.colorScheme, tinted ? .dark : (Theme.isDark ? .dark : .light))
        .task(id: "\(t.id)#\(library.artworkRevision)#\(library.settings.artworkAnimation.rawValue)") { loadVisuals(t) }
        .task(id: pictureKey(t)) { await loadFull(t) }
        .onReceive(ResourceGovernor.shared.memoryWarning) { animation = nil }
        .sheet(item: $sheet) { s in
            switch s {
            case .candidates: CandidatesView(track: t)
            case .loopEditor: LoopEditorView(track: t, editing: editingLoop)
            case .savedLoops: SavedLoopsView()
            case .fetcher: MetadataFetcherSheet(target: .track(t.id))
            }
        }
        .sheet(item: $share) { ShareSheetView(subject: $0) }
        .accessibilityAction(.escape) { dismiss() }
    }

    // MARK: closing

    private var grabber: some View {
        Capsule().fill(secondary.opacity(0.7)).frame(width: 40, height: 5)
            .frame(maxWidth: .infinity, minHeight: 28)
            .contentShape(Rectangle())
            .gesture(pullDown)
            .onTapGesture { dismiss() }
            .accessibilityElement()
            .accessibilityLabel("Close Now Playing")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dismiss() }
            .accessibilityIdentifier("nowPlaying.close")
    }

    /// From iOS 18 the screen shrinks back into the mini player and follows the finger by itself.
    private static var followsFinger: Bool { if #available(iOS 18, *) { return true } else { return false } }

    /// Before that: follows the finger down and closes past a quarter of a screen or with a quick flick.
    private var pullDown: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                guard !Self.followsFinger, v.translation.height > abs(v.translation.width) || pull > 0 else { return }
                pull = max(0, v.translation.height)
            }
            .onEnded { v in
                guard !Self.followsFinger else { return }
                if pull > 0 && (v.translation.height > 180 || v.predictedEndTranslation.height > 420) { dismiss() }
                else { withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) { pull = 0 } }
            }
    }

    // MARK: panes

    private static let edge: CGFloat = 26, smallSide: CGFloat = 64, controlsHeight: CGFloat = 182

    private func noticesHeight() -> CGFloat { (showsVisualizer ? 60 : 0) + (player.preview != nil ? 52 : 0) }

    /// Nearly the whole width of the screen, or what its height leaves.
    private func coverSide(screen: CGFloat, height: CGFloat) -> CGFloat {
        let wide: CGFloat = screen * 0.94
        let room: CGFloat = height - nameHeight - noticesHeight() - 24
        return max(120, min(wide, room))
    }

    /// Height that a tall screen has left over, shared between the cover, the name and the controls.
    private func spare(_ screen: CGSize) -> CGFloat {
        let stage: CGFloat = screen.height - 28 - 58 - Self.controlsHeight
        let used: CGFloat = coverSide(screen: screen.width, height: stage) + nameHeight + noticesHeight() + 24
        return min(160, max(0, stage - used))
    }

    /// Everything above the controls. The cover is one view in all three: it shrinks into the small one at the top left when the
    /// lyrics or the queue open, and grows back.
    private func stage(_ t: Track, place: CGSize, screen: CGFloat) -> some View {
        let side = coverSide(screen: screen, height: place.height)
        let left: CGFloat = max(0, place.height - side - nameHeight - noticesHeight())
        let top: CGFloat = min(18, left * 0.2)
        let large = pane == .artwork
        let middle = large ? CGPoint(x: place.width / 2, y: top + side / 2) : CGPoint(x: Self.smallSide / 2, y: Self.smallSide / 2)
        return ZStack(alignment: .topLeading) {
            if large {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    notices
                    titleRow(t)
                }
                .padding(.bottom, min(24, left * 0.25))
                .transition(move(-place.height * 0.3, comes: 0.12))
            } else {
                VStack(spacing: 0) {
                    compactHeader(t)
                    Group {
                        if pane == .lyrics { LyricsPanel(trackId: t.id, secondary: secondary) }
                        else { QueuePanel(secondary: secondary) }
                    }
                    .frame(maxHeight: .infinity)
                }
                .transition(move(90, comes: 0.1))
            }
            cover(t, side: side, large: large).position(middle)
        }
        .frame(width: place.width, height: place.height)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.9), value: pane)
    }

    /// Comes from `y` points away, blurred at first; goes the same way, quickly.
    private func move(_ y: CGFloat, comes delay: Double) -> AnyTransition {
        if reduceMotion { return .opacity }
        let soft = AnyTransition.modifier(active: SoftMove(y: y, blur: 8, shown: 0), identity: SoftMove(y: 0, blur: 0, shown: 1))
        return .asymmetric(insertion: soft.animation(.easeOut(duration: 0.26).delay(delay)), removal: soft.animation(.easeOut(duration: 0.16)))
    }

    /// With the accessibility text sizes the parts scroll, and nothing travels.
    @ViewBuilder private func largeText(_ t: Track, size: CGSize) -> some View {
        switch pane {
        case .artwork:
            ScrollView(showsIndicators: false) {
                VStack(spacing: 24) {
                    let side: CGFloat = max(150, size.width * 0.7)
                    cover(t, side: side, large: true).frame(width: side, height: side)
                    titleRow(t)
                    notices
                    controls(gap: 14)
                }
            }
        case .lyrics:
            compactHeader(t, small: true)
            LyricsPanel(trackId: t.id, secondary: secondary).frame(maxHeight: .infinity)
            controls(gap: 14)
        case .queue:
            compactHeader(t, small: true)
            QueuePanel(secondary: secondary).frame(maxHeight: .infinity)
            controls(gap: 14)
        }
    }

    private func titleRow(_ t: Track) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if typeSize.isAccessibilitySize { Text(t.title).font(.title3.weight(.bold)).lineLimit(3) }
                    else { MarqueeText(text: t.title, style: .title3, weight: .bold, color: tinted ? .white : .primary) }
                }
                .accessibilityIdentifier("nowPlaying.title")
                artistMenu(t)
            }
            Spacer(minLength: 4)
            if library.settings.loopFeaturesEnabled { LoopMenu(track: t) { sheet = $0 } }
            favouriteButton(t)
            moreMenu(t)
        }
    }

    /// The artist's name asks where to go: the artist or the album. What the song's tags do not say cannot
    /// be opened and is shown greyed out.
    private func artistMenu(_ t: Track) -> some View {
        let artist = library.index.artist(of: t.id), album = library.index.album(of: t.id)
        return Menu {
            Button { if let artist { go(.artist(artist.id)) } } label: { Label("Go to Artist", systemImage: "music.mic") }
                .disabled(artist == nil)
            Button { if let album { go(.album(album.id)) } } label: { Label("Go to Album", systemImage: "square.stack") }
                .disabled(album?.isUnknownAlbum != false)
        } label: {
            HStack(spacing: 5) {
                MarqueeText(text: t.displayArtist, style: .title3, color: secondary)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).opacity(0.8)
            }
            .foregroundStyle(secondary)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(t.displayArtist)
        .accessibilityHint("Go to the artist or the album")
        .accessibilityIdentifier("nowPlaying.artist")
    }

    /// Closes Now Playing and opens the page on the tab the user came from.
    private func go(_ page: PageRoute) { library.pendingPage = page; dismiss() }

    /// Small artwork, title and artist (tap: back to the artwork), for the lyrics and queue views.
    /// `small`: with a cover of its own; else the one cover of the screen comes to stand there.
    private func compactHeader(_ t: Track, small: Bool = false) -> some View {
        HStack(spacing: 12) {
            Button { pane = .artwork } label: {
                HStack(spacing: 12) {
                    if small { CurrentArtwork(loader: player.artwork, track: t, size: Self.smallSide, corner: 6) }
                    else { Color.clear.frame(width: Self.smallSide, height: Self.smallSide) }
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: t.title, style: .headline, weight: .semibold, color: tinted ? .white : .primary)
                        MarqueeText(text: t.displayArtist, style: .subheadline, color: secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the artwork")
            .simultaneousGesture(pullDown)
            Spacer(minLength: 4)
            if pane == .queue { favouriteButton(t) }
            moreMenu(t)
        }
        .padding(.bottom, 12)
    }

    private func circleLabel(_ symbol: String) -> some View { PlayerCircle(symbol: symbol) }

    private func favouriteButton(_ t: Track) -> some View {
        let fav = library.track(t.id)?.favorite == true
        return Button { library.toggleFavorite(t.id) } label: { circleLabel(fav ? "heart.fill" : "heart") }
            .accessibilityLabel(fav ? "Remove from favourites" : "Add to favourites")
    }

    private func moreMenu(_ t: Track) -> some View {
        Menu {
            TrackMenu(track: library.track(t.id) ?? t, place: .player, onFetch: { sheet = .fetcher }, onShare: { share = .track(t.id) })
        } label: { circleLabel("ellipsis") }
        .menuOrder(.fixed)  // low on the screen iOS would turn the list upside down
        .accessibilityLabel("More")
        .accessibilityIdentifier("nowPlaying.more")
    }

    /// Progress and transport: the same in all three views.
    private func controls(gap: CGFloat) -> some View {
        VStack(spacing: gap) {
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

    private var showsVisualizer: Bool { library.settings.visualizer && !library.settings.batterySaver }

    /// What is only sometimes there: the visualiser and the loop being previewed.
    @ViewBuilder private var notices: some View {
        if showsVisualizer {
            VisualizerView(style: library.settings.visualizerStyle).frame(height: 48).padding(.bottom, 12)
        }
        if let p = player.preview {
            notice("ear", "Previewing \(p.label)", button: "Stop Preview") { player.endPreview() }
        }
    }

    private func notice(_ symbol: String, _ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Theme.accent)
            Text(text).lineLimit(1)
            Spacer(minLength: 4)
            Button(button, action: action).fontWeight(.semibold)
        }
        .font(.footnote).padding(.horizontal, 12).frame(minHeight: 40)
        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 12)
    }

    /// The whole cover, floating: small round corners and a soft shadow. While paused it is smaller, with the same centre.
    /// It is always drawn in its large size and scaled, so that it stays sharp and a clip plays on while it travels.
    private func cover(_ t: Track, side: CGFloat, large: Bool) -> some View {
        let mode = library.settings.artworkAnimation
        let c = motion.cover(of: t)
        let full: UIImage? = fullPicture?.trackId == t.id ? fullPicture?.image : nil
        let shape: CGFloat = max(0.3, min(3, c.aspect ?? full?.shape ?? 1))
        let w: CGFloat = side * min(1, shape), h: CGFloat = side / max(1, shape)
        let rests = large && !player.isPlaying && mode != .off && !reduceMotion
        let scale: CGFloat = !large ? Self.smallSide / side : (rests ? 0.82 : 1)
        let frame = RoundedRectangle(cornerRadius: large ? 10 : 6 / scale, style: .continuous)
        return AnimatedArtwork(mode: mode, beats: large) {
            ZStack {
                CurrentArtwork(loader: player.artwork, track: t, size: max(w, h), corner: 0, onBlack: true).frame(width: w, height: h)
                if let full { Image(uiImage: full).resizable().scaledToFill().frame(width: w, height: h).accessibilityHidden(true) }
                if mode != .off {
                    if let a = animation, a.trackId == t.id { AnimatedFrames(animation: a.animation, playing: player.isPlaying, title: t.title).frame(width: w, height: h) }
                    else { MotionVideo(url: c.clip, playing: player.isPlaying).frame(width: w, height: h) }
                }
            }
            .frame(width: w, height: h).clipShape(frame)
            // the shadow of a plain shape: cheap to draw, also under a moving cover
            .background(frame.fill(Color.black).padding(1).shadow(color: .black.opacity(rests || !large ? 0.22 : 0.42), radius: 20, y: 12))
        }
        .scaleEffect(scale)
        .frame(width: side * scale, height: side * scale)
        .contentShape(Rectangle())
        .animation(player.isPlaying ? .spring(response: 0.34, dampingFraction: 0.72) : .easeOut(duration: 0.38), value: player.isPlaying)
        .gesture(pullDown)
        .onTapGesture { if !large { pane = .artwork } }
    }

    private func pictureKey(_ t: Track) -> String {
        let chosen: String = motion.cover(of: t).picture?.lastPathComponent ?? ""
        return "\(t.id)#\(library.artworkRevision)#" + chosen
    }

    private func loadFull(_ t: Track) async {
        let own = motion.cover(of: t).picture, id = t.id, store = library.artworkStore, has = library.track(id)?.hasArtwork == true
        let i: UIImage?
        if let own { i = await Task.detached(priority: .userInitiated) { ArtworkStore.decode(own, maxPixel: 1400) }.value }
        else if has { i = await withCheckedContinuation { c in store.load(id, maxPixel: 1200) { c.resume(returning: $0) } } }
        else { i = nil }
        if !Task.isCancelled { fullPicture = i.map { FullPicture(trackId: id, image: $0) } }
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
                ZStack {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 54))
                        .id(player.isPlaying)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                }
                .frame(width: 72, height: 72)
                .animation(.easeOut(duration: 0.25), value: player.isPlaying)
            }
            .buttonStyle(FlashButton())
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

    private var editingLoop: SavedLoop? {
        guard case .saved(let id)? = player.resolved?.source else { return nil }
        return library.loops.first { $0.id == id }
    }
}

/// A round button beside the name in the player.
struct PlayerCircle: View {
    let symbol: String
    var on = false
    var body: some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(on ? Color.black : Color.primary)
            .frame(width: 36, height: 36).background(Circle().fill(.white.opacity(on ? 0.9 : 0.18)))
    }
}

extension View {
    /// The screen behind shows while Now Playing is pulled down (iOS 16.4 to 17; iOS 18 does it by itself).
    @ViewBuilder fileprivate func clearCoverBackground() -> some View {
        if #available(iOS 18, *) { self } else if #available(iOS 16.4, *) { presentationBackground(.clear) } else { self }
    }
}

/// A view on its way in or out.
private struct SoftMove: ViewModifier {
    let y: CGFloat, blur: CGFloat, shown: Double
    func body(content: Content) -> some View { content.blur(radius: blur).opacity(shown).offset(y: y) }
}

/// A pale circle lights up behind the sign while it is pressed.
private struct FlashButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(Color.white.opacity(configuration.isPressed ? 0.2 : 0)).scaleEffect(configuration.isPressed ? 1 : 0.8))
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.08 : 0.25), value: configuration.isPressed)
    }
}
