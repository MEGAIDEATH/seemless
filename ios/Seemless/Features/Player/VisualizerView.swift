import SwiftUI
import SeemlessCore

/// Draws the audio being heard: the engine's render callback feeds `SpectrumAnalyzer`, and this view
/// analyses the latest 2048 samples up to 30 times a second (less while the device is hot, not at all
/// when it is very hot or once the bars have settled after a pause). Styles as on Android: bars, spectrum,
/// waveform, circular and ambient.
struct VisualizerView: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var player: PlayerController
    @ObservedObject private var motion = MotionEnvironment.shared
    let style: VisualizerStyle
    @State private var levels: [Float] = Array(repeating: 0, count: 24)
    @State private var tick = 0
    @State private var wave: [Float] = Array(repeating: 0, count: 128)
    private let timer = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Canvas { ctx, size in
            let accent = Theme.accent
            switch style {
            case .bars:
                let n = levels.count, gap: CGFloat = 3, w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                for (i, v) in levels.enumerated() {
                    let h = max(2, CGFloat(v) * size.height)
                    ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h), cornerRadius: w / 3), with: .color(accent))
                }
            case .spectrum:
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for (i, v) in levels.enumerated() { p.addLine(to: CGPoint(x: size.width * CGFloat(i) / CGFloat(levels.count - 1), y: size.height * (1 - CGFloat(v)))) }
                p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                ctx.fill(p, with: .linearGradient(Gradient(colors: [accent, accent.opacity(0.1)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            case .waveform:
                var p = Path()
                for (i, v) in wave.enumerated() {
                    let pt = CGPoint(x: size.width * CGFloat(i) / CGFloat(wave.count - 1), y: size.height / 2 * (1 - CGFloat(v)))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                ctx.stroke(p, with: .color(accent), lineWidth: 2)
            case .circular:
                let c = CGPoint(x: size.width / 2, y: size.height / 2), r0 = min(size.width, size.height) * 0.22
                for (i, v) in levels.enumerated() {
                    let a = Double(i) / Double(levels.count) * 2 * .pi
                    let r1 = r0 + CGFloat(v) * r0 * 1.2
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + r0 * CGFloat(cos(a)), y: c.y + r0 * CGFloat(sin(a))))
                    p.addLine(to: CGPoint(x: c.x + r1 * CGFloat(cos(a)), y: c.y + r1 * CGFloat(sin(a))))
                    ctx.stroke(p, with: .color(accent), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
            case .ambient:
                let energy = levels.prefix(8).reduce(0, +) / 8
                let r = min(size.width, size.height) * (0.3 + 0.3 * CGFloat(energy))
                ctx.fill(Path(ellipseIn: CGRect(x: size.width / 2 - r, y: size.height / 2 - r, width: 2 * r, height: 2 * r)),
                         with: .radialGradient(Gradient(colors: [accent.opacity(0.8), .clear]), center: CGPoint(x: size.width / 2, y: size.height / 2), startRadius: 0, endRadius: r))
            }
        }
        .onReceive(timer) { _ in
            guard motion.active, motion.thermal < .critical else { return }
            if !player.isPlaying && levels.allSatisfy({ $0 < 0.01 }) { return }
            tick &+= 1
            if motion.thermal == .serious && tick % 2 == 0 { return }
            guard let sp = AudioEnergy.analyser(player) else { return }
            levels = sp.levels
            wave = sp.waveformPoints()
        }
        .accessibilityHidden(true)
    }
}
