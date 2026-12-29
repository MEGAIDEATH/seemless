import SwiftUI
import UIKit
import Combine
import SeemlessCore

extension RGB { var color: Color { Color(red: r, green: g, blue: b) } }

/// Is continuous animation allowed right now? Combines Reduce Motion, Low Power Mode, Battery Saver, the device's
/// temperature and whether the app is in the foreground; views add their own visibility (they stop when
/// they disappear).
final class MotionEnvironment: ObservableObject {
    static let shared = MotionEnvironment()
    @Published private(set) var lowPower = MotionEnvironment.saving
    @Published private(set) var active = true
    @Published private(set) var thermal = ResourceGovernor.shared.thermal
    private var heat: AnyCancellable?, saver: AnyCancellable?
    private static var saving: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled || BatterySaver.isOn }
    private var observers: [NSObjectProtocol] = []

    private init() {
        heat = ResourceGovernor.shared.$thermal.receive(on: DispatchQueue.main).sink { [weak self] t in if self?.thermal != t { self?.thermal = t } }
        saver = ResourceGovernor.shared.$batterySaver.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.lowPower = Self.saving }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.lowPower = Self.saving
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.active = false })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in self?.active = true })
    }

    func policy(reduceMotion: Bool, visible: Bool) -> MotionPolicy {
        MotionPolicy(reduceMotion: reduceMotion, lowPower: lowPower, visible: visible && active, thermal: thermal)
    }
}

/// Artwork palettes, computed once per song (and artwork revision) and kept in memory.
final class PaletteCache {
    static let shared = PaletteCache()
    private let cache = NSCache<NSString, Box>()
    private final class Box { let p: ArtworkPalette; init(_ p: ArtworkPalette) { self.p = p } }

    init() { cache.countLimit = 300 }
    func clear() { cache.removeAllObjects() }
    func cached(_ key: String) -> ArtworkPalette? { cache.object(forKey: key as NSString)?.p }

    func palette(for image: UIImage?, key: String) -> ArtworkPalette {
        if let p = cached(key) { return p }
        let p = image.flatMap(Self.extract) ?? .fallback
        cache.setObject(Box(p), forKey: key as NSString)
        return p
    }

    static func extract(_ image: UIImage) -> ArtworkPalette? {
        let n = 24
        guard let cg = image.cgImage, let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = ctx.data else { return nil }
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: n * n * 4))
        return ArtworkPalette.extract(rgba: bytes)
    }
}

/// Recent loudness of the playing audio, 0…1 (from the same analyser as the visualiser).
enum AudioEnergy {
    private static var last = Date.distantPast, value: Double = 0
    private static var beat = BeatPulse()

    /// The analyser with fresh levels. However many effects are on screen, the spectrum is computed at
    /// most 40 times a second, once for all of them.
    static func analyser(_ player: PlayerController) -> SpectrumAnalyzer? {
        guard let sp = player.engine.spectrum else { return nil }
        let now = Date(), dt = now.timeIntervalSince(last)
        if dt > 1.0 / 40 {
            last = now
            if player.isPlaying { sp.update() } else { sp.decay() }
            let low = sp.levels.prefix(8).reduce(0, +) / 8, all = sp.levels.reduce(0, +) / Float(max(sp.levels.count, 1))
            value = Double(low * 0.7 + all * 0.3)
            beat.step(levels: sp.levels, dt: dt, playing: player.isPlaying)
        }
        return sp
    }

    static func current(_ player: PlayerController) -> Double { analyser(player) == nil ? 0 : value }

    /// The beat pulse (0…1): jumps on each detected beat and falls away between beats.
    static func pulse(_ player: PlayerController) -> Double { analyser(player) == nil ? 0 : beat.value }
}

// MARK: Cosmic theme

/// The Cosmic theme's sky: a deep gradient with a slowly drifting starfield. Still (drawn once) with
/// Reduce Motion, Low Power Mode, in the background, or when the user turned the starfield off.
struct CosmicSky: View {
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var animatedAllowed: Bool
    var tint: Color
    var energy: (() -> Double)? = nil
    @State private var visible = false
    private static let field = Starfield(count: 140, seed: 2026)

    var body: some View {
        let policy = motion.policy(reduceMotion: reduceMotion, visible: visible)
        let animate = animatedAllowed && policy.allowsContinuous
        TimelineView(.animation(minimumInterval: policy.frameInterval(), paused: !animate)) { tl in
            let t = animate ? tl.date.timeIntervalSinceReferenceDate : 0
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                    Gradient(colors: [Color(hex: 0x05040F), Color(hex: 0x0D0A26), Color(hex: 0x05040F)]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width * 0.3, y: size.height)))
                ctx.fill(Path(ellipseIn: CGRect(x: -size.width * 0.3, y: size.height * 0.05, width: size.width * 1.2, height: size.height * 0.5)),
                         with: .radialGradient(Gradient(colors: [tint.opacity(0.18), .clear]), center: CGPoint(x: size.width * 0.3, y: size.height * 0.3),
                                               startRadius: 0, endRadius: size.width * 0.8))
                let boost = 1 + (energy?() ?? 0) * 0.6
                for s in Self.field.stars {
                    let p = Starfield.position(s, time: t)
                    let b = Starfield.brightness(s, time: t, animated: animate) * boost
                    let r = (0.6 + 1.4 * s.depth) * (s.depth > 0.85 ? 1.3 : 1)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x * size.width - r, y: p.y * size.height - r, width: 2 * r, height: 2 * r)),
                             with: .color(.white.opacity(min(1, b))))
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// Background of a screen in the current theme (the Cosmic theme shows its sky).
struct ThemeBackdrop: View {
    @ObservedObject var themeObserver = ThemeState.shared
    var grouped = false
    var body: some View {
        if themeObserver.isCosmic {
            CosmicSky(animatedAllowed: themeObserver.cosmicStarfield, tint: themeObserver.palette.accent)
        } else {
            (grouped ? themeObserver.palette.grouped : themeObserver.palette.background).ignoresSafeArea()
        }
    }
}

extension View {
    func themedBackground(grouped: Bool = false) -> some View { background(ThemeBackdrop(grouped: grouped)) }
}

// MARK: Now Playing background

struct NowPlayingBackdrop: View {
    @EnvironmentObject var player: PlayerController
    @ObservedObject private var motion = MotionEnvironment.shared
    @ObservedObject var themeObserver = ThemeState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: NowPlayingBackground
    let palette: ArtworkPalette
    @State private var visible = false

    var body: some View {
        let policy = motion.policy(reduceMotion: reduceMotion, visible: visible)
        let bg = policy.background(mode)
        let shown = bg.mode, animated = bg.animated
        Group {
            switch shown {
            case .staticColor:
                themeObserver.palette.background
            case .cosmic:
                CosmicSky(animatedAllowed: animated, tint: palette.primary.color, energy: animated ? { AudioEnergy.current(player) } : nil)
            case .artworkGradient:
                LinearGradient(colors: [palette.primary.color.opacity(0.9), palette.secondary.color.opacity(0.55), palette.deep.color],
                               startPoint: .top, endPoint: .bottom)
            case .animatedGradient, .nebula, .audioReactive:
                TimelineView(.animation(minimumInterval: policy.frameInterval(), paused: !animated)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, size in draw(shown, ctx: &ctx, size: size, t: t) }
                }
            case .auroraFlow:
                // slow movement needs few frames: 20 a second (10 when the device is warm)
                TimelineView(.animation(minimumInterval: policy.frameInterval(preferred: 20), paused: !animated)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, size in drawAurora(ctx: &ctx, size: size, t: t, bass: animated && player.isPlaying ? AudioEnergy.current(player) : 0) }
                        .blur(radius: 36, opaque: true)
                }
            }
        }
        .overlay(Color.black.opacity(shown == .staticColor ? 0 : 0.25))
        .animation(.easeInOut(duration: 0.6), value: palette)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }

    /// Aurora Flow: a deep wash of the artwork's darkest colour with soft ribbons of its other colours
    /// drifting across it (positions from `AuroraFlow`), swelling slightly with the bass.
    private func drawAurora(ctx: inout GraphicsContext, size: CGSize, t: Double, bass: Double) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [palette.deep.color, palette.primary.color.opacity(0.35), palette.deep.color]),
                                                                              startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        let colors = [palette.primary, palette.secondary, palette.tertiary]
        for r in AuroraFlow.ribbons(t: t, bass: bass) {
            var path = Path()
            let pts = r.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            guard let first = pts.first else { continue }
            path.move(to: first)
            for i in 1..<pts.count {
                let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
                path.addQuadCurve(to: mid, control: pts[i - 1])
            }
            path.addLine(to: pts[pts.count - 1])
            let c = colors[r.colorIndex % colors.count].color
            ctx.stroke(path, with: .color(c.opacity(r.opacity)), style: StrokeStyle(lineWidth: r.thickness * size.height, lineCap: .round, lineJoin: .round))
        }
    }

    private func draw(_ m: NowPlayingBackground, ctx: inout GraphicsContext, size: CGSize, t: Double) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.deep.color))
        let colors = [palette.primary, palette.secondary, palette.tertiary]
        let energy = m == .audioReactive ? AudioEnergy.current(player) : 0
        let blobs = m == .nebula ? 5 : 3
        for i in 0..<blobs {
            let speed = m == .nebula ? 0.05 : 0.12
            let phase = Double(i) * 2.1
            let cx = size.width * (0.5 + 0.35 * sin(t * speed + phase))
            let cy = size.height * (0.4 + 0.3 * cos(t * speed * 0.8 + phase * 1.3))
            let base = min(size.width, size.height) * (m == .nebula ? 0.55 : 0.75)
            let r = base * (1 + energy * 0.5 + (m == .audioReactive ? 0 : 0.08 * sin(t * 0.3 + phase)))
            let c = colors[i % colors.count].color
            ctx.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)),
                     with: .radialGradient(Gradient(colors: [c.opacity(m == .nebula ? 0.55 : 0.75), .clear]), center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: r))
        }
        if m == .nebula {
            // faint dust: fixed stars, no per-frame randomness
            for s in Starfield(count: 60, seed: 11).stars {
                let p = Starfield.position(s, time: t, speed: 0.002)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x * size.width, y: p.y * size.height, width: 1.5, height: 1.5)), with: .color(.white.opacity(0.5 * s.depth + 0.2)))
            }
        }
    }
}

// MARK: Artwork animation

/// The Now Playing artwork with the chosen animation mode.
struct AnimatedArtwork<Content: View>: View {
    @EnvironmentObject var player: PlayerController
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: ArtworkAnimation
    let content: Content
    @State private var visible = false
    init(mode: ArtworkAnimation, @ViewBuilder content: () -> Content) { self.mode = mode; self.content = content() }

    var body: some View {
        let policy = motion.policy(reduceMotion: reduceMotion, visible: visible)
        let effective = policy.artwork(mode)
        Group {
            switch effective {
            case .off:
                content
            case .subtle:
                content
                    .scaleEffect(player.isPlaying ? 1 : 0.9)
                    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: player.isPlaying)
            case .cinematic:
                TimelineView(.animation(minimumInterval: policy.frameInterval(), paused: !player.isPlaying)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    content
                        .scaleEffect(1.0 + 0.04 * (0.5 + 0.5 * sin(t / 9)))
                        .rotation3DEffect(.degrees(3 * sin(t / 11)), axis: (x: 0.2, y: 1, z: 0), perspective: 0.6)
                        .offset(x: 4 * sin(t / 13), y: 3 * cos(t / 10))
                }
            case .audioReactive:
                // on the beat: a quick kick of up to 6 % that falls back between beats (see `BeatPulse`);
                // 40 frames a second so the attack is seen, 20 when the device is warm
                // paused, the timeline stops: the artwork eases back to its resting size instead of
                // staying wherever the last frame left it
                TimelineView(.animation(minimumInterval: policy.frameInterval(preferred: 40), paused: !player.isPlaying)) { _ in
                    let p = player.isPlaying ? AudioEnergy.pulse(player) : 0
                    content.scaleEffect(1 + 0.06 * p)
                }
                .animation(.easeOut(duration: 0.25), value: player.isPlaying)
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// Plays the frames of an animated artwork file; still on its first frame while paused, with Reduce
/// Motion or with Low Power Mode, and stopped while off screen.
struct AnimatedFrames: UIViewRepresentable {
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: ArtworkStore.Animation
    let playing: Bool
    let title: String

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFill; v.clipsToBounds = true
        v.isAccessibilityElement = true; v.accessibilityIdentifier = "artwork"
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateUIView(_ v: UIImageView, context: Context) {
        v.accessibilityLabel = "Artwork for \(title)"
        if v.animationImages?.first !== animation.frames.first {
            v.stopAnimating()
            v.animationImages = animation.frames; v.animationDuration = animation.duration
            v.image = animation.frames.first
        }
        let move = playing && motion.policy(reduceMotion: reduceMotion, visible: true).allowsContinuous
        if move && !v.isAnimating { v.startAnimating() } else if !move && v.isAnimating { v.stopAnimating() }
    }

    static func dismantleUIView(_ v: UIImageView, coordinator: ()) { v.stopAnimating(); v.animationImages = nil }
}
