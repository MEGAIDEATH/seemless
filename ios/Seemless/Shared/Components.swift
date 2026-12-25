import SwiftUI
import UIKit
import SeemlessCore

/// Colours of the active theme (port of the Android themes: Classic, OLED Black, Midnight, Deep
/// Violet, Aurora, Warm Paper, Graphite, Ocean, Dark Emerald, Rose Dusk and Custom). `ThemeState`
/// holds the palette; views read it through `Theme` and the root view re-renders when it changes.
final class ThemeState: ObservableObject {
    static let shared = ThemeState()
    struct Palette: Equatable {
        var dark: Bool
        var background: Color
        var grouped: Color
        var card: Color
        var elevated: Color
        var accent: Color
    }
    @Published private(set) var palette = Palette(dark: true, background: .black, grouped: .black, card: Color(hex: 0x1C1C1E), elevated: Color(hex: 0x2C2C2E), accent: Color(hex: 0xFA2D48))
    /// Accent taken from the playing song's artwork, when that option is on.
    @Published var artworkAccent: Color?
    private var settings: PlayerSettings?
    private var systemDark = true

    func update(_ s: PlayerSettings, systemDark: Bool) {
        settings = s; self.systemDark = systemDark
        let dark: Bool
        switch s.themeMode { case .system: dark = systemDark; case .dark: dark = true; case .light: dark = false }
        func sf(_ d: Bool, _ bg: Int, _ gr: Int, _ card: Int, _ el: Int) -> (Bool, Color, Color, Color, Color) { (d, Color(hex: bg), Color(hex: gr), Color(hex: card), Color(hex: el)) }
        let v: (Bool, Color, Color, Color, Color)
        switch s.theme {
        case .classic: v = dark ? sf(true, 0x000000, 0x000000, 0x1C1C1E, 0x2C2C2E) : sf(false, 0xFFFFFF, 0xF2F2F7, 0xFFFFFF, 0xE5E5EA)
        case .oled: v = sf(true, 0x000000, 0x000000, 0x0E0E10, 0x18181B)
        case .midnight: v = sf(true, 0x0B1020, 0x0B1020, 0x151C33, 0x1E2744)
        case .deepViolet: v = sf(true, 0x120B1E, 0x120B1E, 0x1F1533, 0x2A1E44)
        case .aurora: v = sf(true, 0x061A1C, 0x061A1C, 0x0E2A2D, 0x15383B)
        case .warmPaper: v = sf(false, 0xFBF6EC, 0xF3EBDC, 0xFFFCF5, 0xEDE3D0)
        case .graphite: v = sf(true, 0x1A1B1E, 0x1A1B1E, 0x26272B, 0x313237)
        case .ocean: v = sf(true, 0x041627, 0x041627, 0x0A2440, 0x103153)
        case .darkEmerald: v = sf(true, 0x07140F, 0x07140F, 0x0F241B, 0x163226)
        case .roseDusk: v = sf(true, 0x1C0F14, 0x1C0F14, 0x2B1820, 0x39212B)
        case .custom:
            let bg = Color(hex: s.customBackground)
            let d = Color.luminance(s.customBackground) < 0.4
            let step: Color = d ? .white : .black
            v = (d, bg, bg, bg.mix(step, 0.06), bg.mix(step, 0.11))
        }
        // a fixed theme brings its own accent while the user keeps the default
        let accents: [AppTheme: Int] = [.midnight: 0x6E8BFF, .deepViolet: 0xB388FF, .aurora: 0x3DDBB5, .warmPaper: 0xC2410C, .ocean: 0x38BDF8,
                                        .darkEmerald: 0x34D399, .roseDusk: 0xFB7185, .graphite: 0xF59E0B]
        let themeAccent = accents[s.theme]
        let accentHex = s.accentColor == 0xFA2D48 ? (themeAccent ?? s.accentColor) : s.accentColor
        let accent = (s.accentFromArtwork ? artworkAccent : nil) ?? Color(hex: accentHex)
        palette = Palette(dark: v.0, background: v.1, grouped: v.2, card: v.3, elevated: v.4, accent: accent)
    }

    func refresh() { if let s = settings { update(s, systemDark: systemDark) } }

    /// Changes that need the whole interface redrawn (an accent taken from artwork is not one of them:
    /// it changes with every song and only tints).
    var structuralKey: String {
        "\(palette.dark)-\(palette.background.hexValue)-\(palette.card.hexValue)-\(settings?.accentFromArtwork == true ? 0 : palette.accent.hexValue)"
    }
}

enum Theme {
    static var accent: Color { ThemeState.shared.palette.accent }
    static var secondaryText: Color { ThemeState.shared.palette.dark ? Color.white.opacity(0.6) : Color.black.opacity(0.55) }
    static var surface: Color { ThemeState.shared.palette.dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05) }
    static var background: Color { ThemeState.shared.palette.background }
    static var card: Color { ThemeState.shared.palette.card }
    static var isDark: Bool { ThemeState.shared.palette.dark }
}

extension Color {
    init(hex: Int) { self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255) }
    static func luminance(_ hex: Int) -> Double {
        func ch(_ v: Int) -> Double { let c = Double(v) / 255; return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(hex >> 16 & 0xFF) + 0.7152 * ch(hex >> 8 & 0xFF) + 0.0722 * ch(hex & 0xFF)
    }
    func mix(_ other: Color, _ t: Double) -> Color {
        let a = UIColor(self).rgba, b = UIColor(other).rgba
        return Color(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t)
    }
    var hexValue: Int { let c = UIColor(self).rgba; return Int(c.0 * 255) << 16 | Int(c.1 * 255) << 8 | Int(c.2 * 255) }
}

extension UIColor {
    var rgba: (Double, Double, Double, Double) { var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; getRed(&r, green: &g, blue: &b, alpha: &a); return (r, g, b, a) }
}

/// Picks a vivid, readable accent from artwork (average of saturated pixels on a small thumbnail).
enum ArtworkAccent {
    static func color(_ image: UIImage) -> Color? {
        let size = 24
        guard let cg = image.cgImage, let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var best: (Double, Double, Double)?, bestScore = 0.0
        var sum = (0.0, 0.0, 0.0, 0.0)
        for i in 0..<(size * size) {
            let r = Double(data[i * 4]) / 255, g = Double(data[i * 4 + 1]) / 255, b = Double(data[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b), sat = mx == 0 ? 0 : (mx - mn) / mx
            let score = sat * (1 - abs(mx - 0.7))
            if score > 0.25 { sum.0 += r * score; sum.1 += g * score; sum.2 += b * score; sum.3 += score }
            if score > bestScore { bestScore = score; best = (r, g, b) }
        }
        if sum.3 > 0 { return Color(red: sum.0 / sum.3, green: sum.1 / sum.3, blue: sum.2 / sum.3) }
        return best.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    }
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
                    LinearGradient(colors: [Theme.surface.opacity(2), Theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.35)).foregroundStyle(Theme.secondaryText)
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
                HStack(spacing: 4) {
                    Text(track.title)
                        .font(.body)
                        .foregroundStyle(player.current?.id == track.id ? Theme.accent : .primary)
                        .lineLimit(1)
                    if track.favorite { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Theme.accent).accessibilityLabel("Favourite") }
                }
                Text([track.displayArtist, track.album].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatTime(track.durationMs)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                HStack(spacing: 4) {
                    if track.unloopable { Image(systemName: "arrow.right.to.line").font(.caption2).foregroundStyle(Theme.secondaryText).accessibilityLabel("Marked unloopable") }
                    else if hasLoop { Image(systemName: "infinity").font(.caption2).foregroundStyle(Theme.accent).accessibilityLabel("Has a loop") }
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

/// The context menu shared by every song list.
struct TrackMenu: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let track: Track
    var onEditTags: (() -> Void)?
    var onInfo: (() -> Void)?
    @State private var newPlaylist = false

    var body: some View {
        Button { player.playNext([track.id]) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue([track.id]) } label: { Label("Add to Queue", systemImage: "text.append") }
        Menu {
            Button { library.createPlaylist(track.title, trackIds: [track.id]) } label: { Label("New Playlist", systemImage: "plus") }
            ForEach(library.playlists) { p in Button(p.name) { library.addToPlaylist(p.id, [track.id]) } }
        } label: { Label("Add to Playlist", systemImage: "music.note.list") }
        Button { library.toggleFavorite(track.id) } label: {
            Label(track.favorite ? "Remove from Favourites" : "Add to Favourites", systemImage: track.favorite ? "heart.slash" : "heart")
        }
        Menu {
            ForEach(0...5, id: \.self) { n in Button(n == 0 ? "No rating" : String(repeating: "★", count: n)) { library.setRating(track.id, n) } }
        } label: { Label("Rate", systemImage: "star") }
        Button { library.update(track.id) { $0.disliked.toggle(); if $0.disliked { $0.favorite = false } } } label: {
            Label(track.disliked ? "Remove Dislike" : "Dislike", systemImage: track.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
        }
        Button { library.setUnloopable(track.id, !track.unloopable); player.applyLoop() } label: {
            Label(track.unloopable ? "Allow Looping" : "Mark as Unloopable", systemImage: track.unloopable ? "infinity" : "arrow.right.to.line")
        }
        if let onEditTags { Button(action: onEditTags) { Label("Edit Tags…", systemImage: "pencil") } }
        if let onInfo { Button(action: onInfo) { Label("Song Info", systemImage: "info.circle") } }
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

/// A brief notice at the top of the screen (achievements, saved changes).
struct Toast: View {
    let icon: String
    let title: String
    let subtitle: String?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}
