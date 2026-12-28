import SwiftUI
import UIKit
import SeemlessCore

/// Colours of the active theme (port of the Android themes: Classic, OLED Black, Midnight, Deep
/// Violet, Aurora, Warm Paper, Graphite, Ocean, Dark Emerald, Rose Dusk and Custom).
///
/// Changing the theme or accent never rebuilds the view hierarchy (an earlier version gave the root
/// view a new identity on every change, which reset every tab and navigation stack to its first
/// screen). Instead every view that draws with `Theme` observes this object, so it redraws in place,
/// and the UIKit windows (tab bar, alerts, sheets) get the new tint and appearance directly.
final class ThemeState: ObservableObject {
    static let shared = ThemeState()
    struct Palette: Equatable {
        var dark: Bool
        var background: Color
        var grouped: Color
        var card: Color
        var elevated: Color
        var accent: Color
        /// Text on top of `accent` (buttons filled with the accent).
        var onAccent: Color
        /// A card on a plain page. In the white theme `card` is as white as the page and would not be seen.
        var tile: Color { card == background && !dark ? Color(hex: 0xF2F2F7) : card }
    }
    @Published private(set) var palette = Palette(dark: true, background: .black, grouped: .black, card: Color(hex: 0x1C1C1E), elevated: Color(hex: 0x2C2C2E),
                                                  accent: Color(hex: 0xFA2D48), onAccent: .white)
    /// Representative colour of the playing song's artwork (used in "Artwork of the playing song" mode).
    private(set) var nowPlayingArtworkColor: UIColor?
    private var settings: PlayerSettings?
    /// Cosmic theme on (screens draw its sky instead of a flat colour), and whether its stars drift.
    @Published private(set) var isCosmic = false
    @Published private(set) var cosmicStarfield = true
    private var systemDark = true

    func update(_ s: PlayerSettings, systemDark: Bool) {
        settings = s; self.systemDark = systemDark
        recompute()
    }

    func setNowPlayingArtwork(_ c: UIColor?) {
        nowPlayingArtworkColor = c
        recompute()
    }

    static func defaultAccent(for theme: AppTheme) -> Int {
        let accents: [AppTheme: Int] = [.midnight: 0x6E8BFF, .deepViolet: 0xB388FF, .aurora: 0x3DDBB5, .warmPaper: 0xC2410C, .ocean: 0x38BDF8,
                                        .darkEmerald: 0x34D399, .roseDusk: 0xFB7185, .graphite: 0xF59E0B, .cosmic: 0x9D8CFF]
        return accents[theme] ?? 0xFA2D48
    }

    /// A colour made readable on the current background (artwork colours can be too dark or too pale).
    func readable(_ c: UIColor) -> Color { Color(AccentExtraction.readable(c, on: UIColor(palette.background))) }

    private func recompute() {
        guard let s = settings else { return }
        if isCosmic != (s.theme == .cosmic) { isCosmic = s.theme == .cosmic }
        if cosmicStarfield != s.cosmicStarfield { cosmicStarfield = s.cosmicStarfield }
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
        case .cosmic: v = sf(true, 0x05040F, 0x05040F, 0x13102B, 0x1D1940)
        case .custom:
            let bg = Color(hex: s.customBackground)
            let d = Color.luminance(s.customBackground) < 0.4
            let step: Color = d ? .white : .black
            v = (d, bg, bg, bg.mix(step, 0.06), bg.mix(step, 0.11))
        }
        let bgUI = UIColor(v.1)
        var accentUI: UIColor
        switch s.accentMode {
        case .seemless, .album: accentUI = UIColor(Color(hex: Self.defaultAccent(for: s.theme)))
        case .custom: accentUI = UIColor(Color(hex: s.accentColor))
        case .nowPlaying: accentUI = nowPlayingArtworkColor ?? UIColor(Color(hex: Self.defaultAccent(for: s.theme)))
        }
        if s.accentMode == .custom || s.accentMode == .nowPlaying { accentUI = AccentExtraction.readable(accentUI, on: bgUI) }
        let new = Palette(dark: v.0, background: v.1, grouped: v.2, card: v.3, elevated: v.4, accent: Color(accentUI), onAccent: Color(AccentExtraction.foreground(on: accentUI)))
        guard new != palette else { return }
        palette = new
        applyToWindows()
    }

    /// Tab bar, navigation bars, alerts and sheets are UIKit: they get the tint and style directly.
    func applyToWindows() {
        let tint = UIColor(palette.accent), style: UIUserInterfaceStyle = palette.dark ? .dark : .light
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows { w.tintColor = tint; w.overrideUserInterfaceStyle = style }
        }
    }
}

enum Theme {
    static var accent: Color { ThemeState.shared.palette.accent }
    static var secondaryText: Color { ThemeState.shared.palette.dark ? Color.white.opacity(0.6) : Color.black.opacity(0.55) }
    static var surface: Color { ThemeState.shared.palette.dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05) }
    static var background: Color { ThemeState.shared.palette.background }
    static var card: Color { ThemeState.shared.palette.card }
    static var grouped: Color { ThemeState.shared.palette.grouped }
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

/// Album artwork, or a placeholder with a music note.
struct ArtworkView: View {
    @ObservedObject var themeObserver = ThemeState.shared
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
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    @Environment(\.dynamicTypeSize) private var typeSize
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(trackId: track.id, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(track.title)
                        .font(.body)
                        .foregroundStyle(player.current?.id == track.id ? Theme.accent : .primary)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    if track.favorite { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Theme.accent).accessibilityLabel("Favourite") }
                }
                Text([track.displayArtist, track.album].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatTime(track.durationMs)).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                HStack(spacing: 4) {
                    if track.unloopable { Image(systemName: "arrow.right.to.line").font(.caption2).foregroundStyle(Theme.secondaryText).accessibilityLabel("Never looped") }
                    else if hasLoop { Image(systemName: "infinity").font(.caption2).foregroundStyle(Theme.accent).accessibilityLabel("Has a loop") }
                    if track.isPlaceholder { Text("Not on this iPhone").font(.caption2).foregroundStyle(Theme.secondaryText) }
                    else if !library.isAvailable(track) { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.yellow).accessibilityLabel("File missing") }
                    if !typeSize.isAccessibilitySize { Text(track.format).font(.caption2).foregroundStyle(Theme.secondaryText) }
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

/// The heart of a song row: filled when it is a favourite; a tap changes that.
struct TrackHeart: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    let track: Track
    var accent: Color = Theme.accent
    var body: some View {
        Button { library.toggleFavorite(track.id) } label: {
            Image(systemName: track.favorite ? "heart.fill" : "heart").font(.subheadline)
                .foregroundStyle(track.favorite ? accent : Theme.secondaryText)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(track.favorite ? "Remove \(track.title) from Favourites" : "Add \(track.title) to Favourites")
    }
}

/// The context menu shared by every song list.
struct TrackMenu: View {
    @ObservedObject var themeObserver = ThemeState.shared
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var player: PlayerController
    let track: Track
    var onEditTags: (() -> Void)?
    var onInfo: (() -> Void)?
    /// Where the menu is inside a sheet, that sheet opens the Metadata Fetcher; elsewhere the root view does.
    var onFetch: (() -> Void)?
    /// The same for the download choices.
    var onDownload: (() -> Void)?
    /// The same for sharing.
    var onShare: (() -> Void)?
    @State private var newPlaylist = false

    var body: some View {
        AddToPlaylistMenu(title: "Add to Playlist", systemImage: "music.note.list", newName: track.title) { [track.id] }
        Menu {
            ForEach(0...5, id: \.self) { n in Button(n == 0 ? "No rating" : String(repeating: "★", count: n)) { library.setRating(track.id, n) } }
        } label: { Label("Rate", systemImage: "star") }
        Button { library.update(track.id) { $0.disliked.toggle(); if $0.disliked { $0.favorite = false } } } label: {
            Label(track.disliked ? "Remove Dislike" : "Dislike", systemImage: track.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
        }
        if library.settings.loopFeaturesEnabled {
            Button { library.setUnloopable(track.id, !track.unloopable); player.applyLoop() } label: {
                Label(track.unloopable ? "Allow Looping Again" : "Never Loop This Song", systemImage: track.unloopable ? "infinity" : "arrow.right.to.line")
            }
        }
        if let onEditTags { Button(action: onEditTags) { Label("Edit Song Info…", systemImage: "pencil") } }
        Button { if let onFetch { onFetch() } else { library.pendingFetch = .track(track.id) } } label: { Label("Fetch Metadata…", systemImage: "text.magnifyingglass") }
        Button { if let onDownload { onDownload() } else { library.pendingDownload = DownloadRequest(track: track) } } label: { Label("Download Album or Artist…", systemImage: "arrow.down.circle") }
        Button { if let onShare { onShare() } else { library.pendingShare = .track(track.id) } } label: { Label("Share Song…", systemImage: "square.and.arrow.up") }
        if let onInfo { Button(action: onInfo) { Label("Song Info", systemImage: "info.circle") } }
    }
}

/// A small pill-shaped label.
struct Pill: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let text: String
    var color: Color = Theme.accent
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
    }
}

/// A List in the theme's colours: plain lists on the theme background, grouped lists with the theme's
/// cards. (System lists would otherwise stay black or white whatever the theme.)
struct ThemedList<Content: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let grouped: Bool
    let content: Content
    init(grouped: Bool = false, @ViewBuilder content: () -> Content) { self.grouped = grouped; self.content = content() }
    var body: some View {
        let p = themeObserver.palette
        // On the Cosmic theme plain rows are clear so the sky shows through; grouped rows keep their cards.
        List { Group { content }.listRowBackground(grouped ? p.card : (themeObserver.isCosmic ? Color.clear : p.background)) }
            .tint(p.accent)
            .scrollContentBackground(.hidden)
            .themedBackground(grouped: grouped)
    }
}

/// A Form in the theme's colours.
struct ThemedForm<Content: View>: View {
    @ObservedObject var themeObserver = ThemeState.shared
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        let p = themeObserver.palette
        Form { Group { content }.listRowBackground(p.card) }
            .tint(p.accent)
            .scrollContentBackground(.hidden)
            .themedBackground(grouped: true)
    }
}
