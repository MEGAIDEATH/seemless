import SwiftUI
import SeemlessCore

/// The Now Playing progress bar with its times and loop markers. The only part of the screen that is
/// redrawn as the song moves on (it watches `PlaybackClock`; the rest of the screen does not).
struct PlaybackProgress: View {
    @EnvironmentObject var player: PlayerController
    @ObservedObject var themeObserver = ThemeState.shared
    @ObservedObject var clock: PlaybackClock
    let secondary: Color
    /// The format being decoded, shown between the times.
    var format = ""
    @State private var scrubMs: Double? = nil

    var body: some View {
        let duration = Double(max(player.durationMs, 1))
        let shown = scrubMs ?? Double(clock.positionMs)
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
                if !format.isEmpty { Text(format).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7) }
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
}
