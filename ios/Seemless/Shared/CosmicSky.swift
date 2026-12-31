import SwiftUI
import UIKit
import SeemlessCore

/// The Cosmic theme's sky: a deep gradient with a slowly drifting, twinkling starfield. The stars are small layers that the
/// system moves by itself: once they are set up, the app does nothing for them, on whatever page and however long. (They used
/// to be drawn again 30 times a second on the thread that also scrolls and answers taps.) Still with Reduce Motion, Low
/// Power Mode, in the background, or when the user turned the starfield off.
struct CosmicSky: View {
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var animatedAllowed: Bool
    var tint: Color
    var energy: (() -> Double)? = nil

    var body: some View {
        // whether it is on screen is known to the layers themselves: nothing has to be drawn again for that
        let policy = motion.policy(reduceMotion: reduceMotion, visible: true)
        SkyLayers(moves: animatedAllowed && policy.allowsContinuous && (!UITestSeed.isActive || ProcessInfo.processInfo.arguments.contains("-uiTestMarquee")), tint: UIColor(tint), energy: energy)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

private struct SkyLayers: UIViewRepresentable {
    let moves: Bool
    let tint: UIColor
    let energy: (() -> Double)?
    func makeUIView(context: Context) -> SkyView { SkyView() }
    func updateUIView(_ v: SkyView, context: Context) { v.set(moves: moves, tint: tint, energy: energy) }
    static func dismantleUIView(_ v: SkyView, coordinator: ()) { v.stop() }
}

final class SkyView: UIView {
    private static let field = Starfield(count: 140, seed: 2026)
    /// Stars of about the same distance drift together, each group as one layer.
    private static let groups: [[Starfield.Star]] = {
        let sorted = field.stars.sorted { $0.depth < $1.depth }, size = 28
        return stride(from: 0, to: sorted.count, by: size).map { Array(sorted[$0..<min($0 + size, sorted.count)]) }
    }()
    private static let dot: CGImage? = {
        let side: CGFloat = 24
        let r = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return r.image { c in UIColor.white.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: side - 2, height: side - 2)) }.cgImage
    }()
    /// How bright the stars are without music: the rest is room for the beat.
    private static let calm: Float = 1 / 1.6

    private let base = CAGradientLayer(), glow = CAGradientLayer(), stars = CALayer()
    private var drifts: [CALayer] = []
    private var moves = false, laidOut = CGSize.zero, running = false
    private var tint = UIColor.clear
    private var energy: (() -> Double)?
    private var pulse: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false; clipsToBounds = true
        base.colors = [0x05040F, 0x0D0A26, 0x05040F].map { UIColor(Color(hex: $0)).cgColor }
        base.startPoint = .zero; base.endPoint = CGPoint(x: 0.3, y: 1)
        glow.type = .radial; glow.startPoint = CGPoint(x: 0.5, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(base); layer.addSublayer(glow); layer.addSublayer(stars)
        NotificationCenter.default.addObserver(self, selector: #selector(again), name: UIApplication.willEnterForegroundNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    func set(moves: Bool, tint: UIColor, energy: (() -> Double)?) {
        self.energy = energy
        if tint != self.tint {
            self.tint = tint
            quietly { glow.colors = [tint.withAlphaComponent(0.18).cgColor, tint.withAlphaComponent(0).cgColor] }
        }
        if moves != self.moves { self.moves = moves; run() } else { listen() }
    }
    func stop() { pulse?.invalidate(); pulse = nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = bounds.size
        guard s.width > 0, s.height > 0, s != laidOut else { return }
        laidOut = s
        quietly {
            base.frame = bounds; stars.frame = bounds
            let r = s.width * 0.8
            glow.frame = CGRect(x: s.width * 0.3 - r, y: s.height * 0.3 - r, width: 2 * r, height: 2 * r)
            place(s)
        }
        run()
    }
    /// iOS takes the movement away while the view is not in a window.
    override func didMoveToWindow() { super.didMoveToWindow(); run() }
    @objc private func again() { run() }

    /// Every star twice, one screen apart: when a group has moved by one screen it can begin again unseen.
    private func place(_ size: CGSize) {
        for d in drifts { d.removeFromSuperlayer() }
        drifts = Self.groups.map { group in
            let g = CALayer()
            g.frame = CGRect(origin: .zero, size: size)
            for s in group {
                let near: Double = s.depth > 0.85 ? 1.3 : 1
                let r: Double = (0.6 + 1.4 * s.depth) * near
                let bright = Float(min(1, Starfield.brightness(s, time: 0, animated: false) * 1.6))
                for copy in 0..<2 {
                    let l = CALayer()
                    l.contents = Self.dot
                    let x: CGFloat = (CGFloat(s.x) + CGFloat(copy)) * size.width
                    l.frame = CGRect(x: x - r, y: CGFloat(s.y) * size.height - r, width: 2 * r, height: 2 * r)
                    l.opacity = bright
                    l.setValue(s.depth, forKey: "depth"); l.setValue(s.twinklePhase, forKey: "phase")
                    g.addSublayer(l)
                }
            }
            stars.addSublayer(g)
            return g
        }
        stars.opacity = Self.calm
    }

    private func run() {
        listen()
        for (g, group) in zip(drifts, Self.groups) {
            g.removeAnimation(forKey: "drift")
            for l in g.sublayers ?? [] { l.removeAnimation(forKey: "twinkle") }
            guard moves, window != nil, laidOut.width > 0 else { continue }
            let depth: Double = group.reduce(0) { $0 + $1.depth } / Double(max(1, group.count))
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = 0; drift.toValue = -laidOut.width
            drift.duration = 1 / (0.004 * (0.2 + depth))
            Self.endless(drift)
            g.add(drift, forKey: "drift")
            for l in g.sublayers ?? [] {
                guard let d = l.value(forKey: "depth") as? Double, let phase = l.value(forKey: "phase") as? Double else { continue }
                let twinkle = CABasicAnimation(keyPath: "opacity")
                twinkle.fromValue = l.opacity; twinkle.toValue = l.opacity * 0.5
                twinkle.duration = Double.pi / (0.6 + d)
                twinkle.autoreverses = true
                twinkle.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                twinkle.timeOffset = phase / (0.6 + d)
                Self.endless(twinkle)
                l.add(twinkle, forKey: "twinkle")
            }
        }
    }

    /// Counted from the same moment on every page, so the sky does not jump from one page to the next.
    private static func endless(_ a: CAAnimation) {
        a.beginTime = 1; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
    }

    /// In the player the sky brightens with the music: one value, 15 times a second.
    private func listen() {
        let wanted = energy != nil && moves && window != nil
        if wanted, pulse == nil {
            let l = CADisplayLink(target: Weak(self), selector: #selector(Weak.tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
            l.add(to: .main, forMode: .common)
            pulse = l
        } else if !wanted, pulse != nil {
            stop()
            stars.opacity = Self.calm
        }
    }
    fileprivate func beat() {
        guard let e = energy?() else { return }
        let now = Float(1 + min(1, max(0, e)) * 0.6) * Self.calm
        if abs(stars.opacity - now) > 0.01 { stars.opacity = now }
    }

    private func quietly(_ change: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit()
    }

    /// A display link holds its target: not the view itself.
    private final class Weak: NSObject {
        weak var view: SkyView?
        init(_ v: SkyView) { view = v }
        @objc func tick() { view?.beat() }
    }
}
