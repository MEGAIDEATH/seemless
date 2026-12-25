import SwiftUI
import SeemlessCore

enum Theme {
    /// Seemless rose (the Android app's default accent, #FA2D48).
    static let accent = Color(red: 0.980, green: 0.176, blue: 0.282)
    static let secondaryText = Color.white.opacity(0.6)
    static let surface = Color.white.opacity(0.06)
}

/// Album artwork, or a placeholder with a music note.
struct ArtworkView: View {
    let image: UIImage?
    var size: CGFloat
    var corner: CGFloat = 6

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.35)).foregroundStyle(.white.opacity(0.45))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// One song in a list.
struct TrackRow: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(image: library.artwork(for: track), size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body)
                    .foregroundStyle(player.current?.id == track.id ? Theme.accent : .primary)
                    .lineLimit(1)
                Text([track.displayArtist, track.album].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatTime(track.durationMs)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                HStack(spacing: 4) {
                    if hasLoop { Image(systemName: "infinity").font(.caption2).foregroundStyle(Theme.accent).accessibilityLabel("Has a loop") }
                    if !library.isAvailable(track) { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.yellow).accessibilityLabel("File missing") }
                    Text(track.format).font(.caption2).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var hasLoop: Bool {
        track.selectedLoopId != nil || (library.analysis(for: track.id)?.result.candidates.isEmpty == false)
    }
}

/// A small pill-shaped label.
struct Pill: View {
    let text: String
    var color: Color = Theme.accent
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
    }
}
