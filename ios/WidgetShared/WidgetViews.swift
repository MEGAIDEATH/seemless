import WidgetKit
import SwiftUI
import UIKit
import AppIntents

// Everything the widgets draw. Rules that keep a widget from ever being an empty frame:
// every size draws something in every state (`WidgetMessage` when there is no data), an inline widget draws only
// text, and artwork opts out of the tinting that would turn it into a plain block.

struct SnapshotEntry: TimelineEntry {
    enum Status {
        case ready
        /// Shared storage works, but Seemless has not written anything yet (or it cannot be read yet).
        case noData
        /// This installation has no shared storage.
        case noSharedStorage
    }
    let date: Date
    let snapshot: WidgetSnapshot
    let status: Status

    static func current(in dir: URL? = WidgetStore.container, now: Date = Date()) -> SnapshotEntry {
        guard let dir else { return SnapshotEntry(date: now, snapshot: .empty, status: .noSharedStorage) }
        guard let s = WidgetStore.load(from: dir) else { return SnapshotEntry(date: now, snapshot: .empty, status: .noData) }
        return SnapshotEntry(date: now, snapshot: s.asOf(now), status: .ready)
    }

    /// When the picture changes without news from the app.
    func nextUpdate(calendar: Calendar = .current) -> Date {
        guard status == .ready else { return date.addingTimeInterval(15 * 60) }
        let midnight = calendar.nextDate(after: date, matching: DateComponents(hour: 0, minute: 1), matchingPolicy: .nextTime) ?? date.addingTimeInterval(86_400)
        if let np = snapshot.nowPlaying, np.isPlaying, !np.looping { return min(max(np.endsAt, date.addingTimeInterval(60)), midnight) }
        return midnight
    }
}

extension WidgetNowPlaying {
    var startedAt: Date { capturedAt.addingTimeInterval(-Double(positionMs) / 1000) }
    var endsAt: Date { startedAt.addingTimeInterval(Double(max(durationMs, 1)) / 1000) }
}

extension WidgetSnapshot {
    /// What is still true at `now`: minutes listened "today" are over after midnight, and a song that must have
    /// ended without news from the app is no longer shown as playing.
    func asOf(_ now: Date, calendar: Calendar = .current) -> WidgetSnapshot {
        var s = self
        if !calendar.isDate(generatedAt, inSameDayAs: now) { s.listening.minutesToday = 0 }
        if let np = nowPlaying, np.isPlaying, !np.looping, now.timeIntervalSince(np.endsAt) > 60 {
            s.nowPlaying?.isPlaying = false
            s.nowPlaying?.positionMs = 0
        }
        return s
    }
}

extension WidgetSnapshot {
    static var preview: WidgetSnapshot {
        var s = WidgetSnapshot(generatedAt: Date())
        s.nowPlaying = WidgetNowPlaying(trackId: "", title: "Song Title", artist: "Artist", album: "Album", isPlaying: true, positionMs: 60_000,
                                        durationMs: 210_000, capturedAt: Date(), looping: true, loopLabel: "Best loop", artwork: nil, favorite: true)
        let items = (1...4).map { WidgetItem(id: "\($0)", title: "Song \($0)", subtitle: "Artist", detail: nil, url: "seemless://", artwork: nil) }
        s.recentlyPlayed = items; s.favoriteSongs = items
        s.favoritePlaylists = (1...4).map { WidgetItem(id: "\($0)", title: "Playlist \($0)", subtitle: nil, detail: "\($0 * 6) songs", url: "seemless://", artwork: nil) }
        s.smartMix = WidgetItem(id: "daily", title: "Daily Mix · Evening Glow", subtitle: "Mostly electronic", detail: "25 songs", url: "seemless://mix/daily", artwork: nil)
        s.loopStats = WidgetLoopStats(savedLoops: 12, songsWithLoops: 9, passesThisWeek: 140, minutesLoopedThisWeek: 75, topLoop: items[0])
        s.discovery = WidgetDiscovery(lastRecognized: items[1], recognitionsThisWeek: 3, newArtists: ["Artist A", "Artist B"])
        s.listening = WidgetListening(minutesToday: 42, minutesThisWeek: 390, topArtistThisWeek: "Artist", topSongThisWeek: items[0], lastSevenDays: [30, 55, 20, 80, 61, 102, 42])
        return s
    }
}

// MARK: Shared pieces

@available(iOS 17.0, *)
enum WidgetStyle {
    /// Seemless's accent colour (the extension has no asset catalogue).
    static let accent = Color(red: 0.98, green: 0.176, blue: 0.282)
    static func color(_ hex: String?) -> Color? {
        guard let hex, let v = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Says why there is nothing to show, in a form every widget size can draw.
@available(iOS 17.0, *)
struct WidgetMessage: View {
    let family: WidgetFamily
    let text: String
    /// For the narrow Lock Screen sizes.
    let short: String
    let symbol: String
    var body: some View {
        switch family {
        case .accessoryInline:
            Label(short, systemImage: symbol)
        case .accessoryCircular:
            ZStack { AccessoryWidgetBackground(); Image(systemName: symbol).font(.title2) }.accessibilityLabel(short)
        case .accessoryRectangular:
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(short).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
            }
        default:
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title).foregroundStyle(WidgetStyle.accent).widgetAccentable()
                Text(text).font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@available(iOS 17.0, *)
struct WidgetArtwork: View {
    let name: String?
    var size: CGFloat
    var corner: CGFloat = 8
    var body: some View {
        Group {
            if let name, let url = WidgetStore.artworkURL(name), let img = UIImage(contentsOfFile: url.path) {
                picture(Image(uiImage: img)).scaledToFill()
            } else {
                ZStack { Color.gray.opacity(0.3); Image(systemName: "music.note").font(.system(size: size * 0.35)).foregroundStyle(.secondary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }

    /// On a tinted Home Screen iOS paints images in one colour unless they ask to keep their own.
    @ViewBuilder private func picture(_ i: Image) -> some View {
        if #available(iOS 18.0, *) { i.resizable().widgetAccentedRenderingMode(.fullColor) } else { i.resizable() }
    }
}

@available(iOS 17.0, *)
private struct WidgetHeader: View {
    let title: String
    let symbol: String
    var body: some View {
        Label(title, systemImage: symbol).font(.caption.weight(.bold)).foregroundStyle(WidgetStyle.accent).lineLimit(1).widgetAccentable()
    }
}

@available(iOS 17.0, *)
private struct WidgetItemRow: View {
    let item: WidgetItem
    var body: some View {
        Link(destination: URL(string: item.url) ?? URL(string: "seemless://")!) {
            HStack(spacing: 8) {
                WidgetArtwork(name: item.artwork, size: 32, corner: 5)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                    if let s = item.subtitle ?? item.detail { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: The widget

/// One widget of any kind, with its background.
@available(iOS 17.0, *)
struct SeemlessWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let kind: String
    let entry: SnapshotEntry
    var body: some View {
        WidgetContent(kind: kind, entry: entry, family: family)
            .containerBackground(for: .widget) { WidgetBackground(kind: kind, entry: entry) }
    }
}

@available(iOS 17.0, *)
struct WidgetBackground: View {
    let kind: String
    let entry: SnapshotEntry
    var body: some View {
        if kind == WidgetKinds.nowPlaying, let c = WidgetStyle.color(entry.snapshot.nowPlaying?.tint) {
            LinearGradient(colors: [c, c.opacity(0.75)], startPoint: .top, endPoint: .bottom).background(Color.black)
        } else {
            Color(.systemBackground)
        }
    }
}

@available(iOS 17.0, *)
struct WidgetContent: View {
    let kind: String
    let entry: SnapshotEntry
    let family: WidgetFamily

    var body: some View {
        if kind == WidgetKinds.identify {
            identify
        } else {
            switch entry.status {
            case .noSharedStorage:
                WidgetMessage(family: family, text: "Widgets cannot reach Seemless's data in this installation. See Settings in Seemless.", short: "Seemless: no data", symbol: "exclamationmark.triangle")
                    .widgetURL(URL(string: "seemless://"))
            case .noData:
                WidgetMessage(family: family, text: "Open Seemless once to fill this widget.", short: "Open Seemless", symbol: "music.note.house")
                    .widgetURL(URL(string: "seemless://"))
            case .ready:
                ready
            }
        }
    }

    private var snapshot: WidgetSnapshot { entry.snapshot }

    @ViewBuilder private var ready: some View {
        switch kind {
        case WidgetKinds.nowPlaying: NowPlayingContent(playing: snapshot.nowPlaying, family: family)
        case WidgetKinds.recentlyPlayed: list("Recently Played", "clock", snapshot.recentlyPlayed, "Songs you play appear here.")
        case WidgetKinds.favoritePlaylists: list("Favourite Playlists", "heart.text.square", snapshot.favoritePlaylists, "Heart a playlist to see it here.")
        case WidgetKinds.favoriteSongs: list("Favourite Songs", "heart.fill", snapshot.favoriteSongs, "Heart a song to see it here.", play: true)
        case WidgetKinds.smartMix: smartMix
        case WidgetKinds.loop: loop
        case WidgetKinds.loopStats: loopStatistics
        case WidgetKinds.discovery: discovery
        case WidgetKinds.listening: listening
        default: message("Open Seemless", "music.note.house")
        }
    }

    private func message(_ text: String, _ symbol: String) -> some View { WidgetMessage(family: family, text: text, short: text, symbol: symbol) }

    @ViewBuilder private func list(_ title: String, _ symbol: String, _ items: [WidgetItem], _ empty: String, play: Bool = false) -> some View {
        if items.isEmpty {
            message(empty, symbol)
        } else {
            let rows = family == .systemLarge ? 7 : (family == .systemMedium ? 3 : 2)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    WidgetHeader(title: title, symbol: symbol)
                    Spacer(minLength: 0)
                    if play {
                        Button(intent: PlayFavoritesIntent()) { Image(systemName: "play.fill") }
                            .buttonStyle(.plain).foregroundStyle(WidgetStyle.accent).accessibilityLabel("Play favourite songs")
                    }
                }
                ForEach(items.prefix(rows)) { WidgetItemRow(item: $0) }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private var smartMix: some View {
        if let m = snapshot.smartMix {
            HStack(spacing: 12) {
                if family == .systemMedium { WidgetArtwork(name: m.artwork, size: 110, corner: 12) }
                VStack(alignment: .leading, spacing: 5) {
                    WidgetHeader(title: "For You", symbol: "sparkles")
                    Text(m.title).font(.headline).lineLimit(family == .systemMedium ? 2 : 3).minimumScaleFactor(0.8)
                    if let s = m.subtitle { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                    Spacer(minLength: 0)
                    playButton("Play", "play.fill", PlayMixIntent(mixId: m.id))
                }
                if family == .systemMedium { Spacer(minLength: 0) }
            }
            .widgetURL(URL(string: m.url))
        } else {
            message("Mixes are made from what you listen to. Play some music first.", "sparkles")
        }
    }

    private func playButton<I: AppIntent>(_ title: String, _ symbol: String, _ intent: I) -> some View {
        Button(intent: intent) { Label(title, systemImage: symbol).font(.caption.weight(.semibold)) }.tint(WidgetStyle.accent)
    }

    @ViewBuilder private var loop: some View {
        if !snapshot.loopFeaturesEnabled {
            message("Loop features are off in Settings.", "infinity")
        } else if let np = snapshot.nowPlaying {
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeader(title: np.looping ? "Looping" : "Loop off", symbol: "infinity")
                Text(np.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let l = np.loopLabel { Text(l).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 0)
                playButton(np.looping ? "Turn Off" : "Turn On", "infinity", ToggleLoopIntent())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(URL(string: "seemless://loops"))
        } else {
            message("Play a song to loop it.", "infinity")
        }
    }

    private var loopStatistics: some View {
        let s = snapshot.loopStats
        return VStack(alignment: .leading, spacing: 4) {
            WidgetHeader(title: "Loops", symbol: "infinity")
            Text("\(s.minutesLoopedThisWeek) min").font(.title2.weight(.bold))
            Text("looped this week · \(s.passesThisWeek) passes").font(.caption2).foregroundStyle(.secondary)
            Text("\(s.savedLoops) saved loops in \(s.songsWithLoops) songs").font(.caption2).foregroundStyle(.secondary)
            if let t = s.topLoop { Text("Top: \(t.title)").font(.caption2).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(URL(string: "seemless://loops"))
    }

    @ViewBuilder private var discovery: some View {
        let d = snapshot.discovery
        if d.lastRecognized == nil && d.newArtists.isEmpty {
            message("Identify a song or play something new.", "binoculars")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                WidgetHeader(title: "Discovery", symbol: "binoculars")
                if let r = d.lastRecognized {
                    Text("Last identified").font(.caption2).foregroundStyle(.secondary)
                    Text(r.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(r.subtitle ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if !d.newArtists.isEmpty { Text("New to you: " + d.newArtists.prefix(3).joined(separator: ", ")).font(.caption2).lineLimit(2) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(URL(string: "seemless://foryou"))
        }
    }

    private var listening: some View {
        let l = snapshot.listening
        let peak = max(l.lastSevenDays.max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 4) {
            WidgetHeader(title: "Listening", symbol: "chart.bar")
            Text("\(l.minutesToday) min today").font(.headline)
            Text("\(l.minutesThisWeek) min this week").font(.caption2).foregroundStyle(.secondary)
            if let a = l.topArtistThisWeek { Text("Top artist: \(a)").font(.caption2).lineLimit(1) }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(l.lastSevenDays.enumerated()), id: \.offset) { _, v in
                    RoundedRectangle(cornerRadius: 2).fill(WidgetStyle.accent).frame(height: max(2, 30 * CGFloat(v) / CGFloat(peak)))
                }
            }
            .frame(height: 30, alignment: .bottom)
            .widgetAccentable()
            .accessibilityLabel("Minutes listened in the last seven days")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(URL(string: "seemless://recap"))
    }

    /// Opens Identify Song. Tapping it never starts the microphone: listening begins only when you tap Listen
    /// in the app.
    private var identify: some View {
        Group {
            if family == .accessoryCircular {
                ZStack { AccessoryWidgetBackground(); Image(systemName: "shazam.logo.fill").font(.title) }.accessibilityLabel("Identify Song")
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "shazam.logo.fill").font(.largeTitle).foregroundStyle(WidgetStyle.accent).widgetAccentable()
                    Text("Identify Song").font(.caption.weight(.semibold))
                }
            }
        }
        .widgetURL(URL(string: "seemless://identify"))
    }
}

// MARK: Now Playing

@available(iOS 17.0, *)
private struct NowPlayingContent: View {
    let playing: WidgetNowPlaying?
    let family: WidgetFamily

    var body: some View {
        Group {
            if let np = playing { layout(np) }
            else { WidgetMessage(family: family, text: "Nothing playing. Tap to open Seemless.", short: "Nothing playing", symbol: "music.note") }
        }
        .widgetURL(URL(string: "seemless://nowplaying"))
    }

    /// Over the artwork's dark colour text is light, whatever the appearance.
    private func onColor(_ np: WidgetNowPlaying) -> Bool { WidgetStyle.color(np.tint) != nil }

    @ViewBuilder private func layout(_ np: WidgetNowPlaying) -> some View {
        switch family {
        case .accessoryInline:
            // an inline widget is one line of text with at most one symbol; anything else is left out by iOS
            Label(np.title, systemImage: np.isPlaying ? "play.fill" : "pause.fill")
        case .accessoryCircular:
            circular(np)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: np.looping ? "infinity" : (np.isPlaying ? "play.fill" : "pause.fill")).font(.caption2)
                    Text(np.title).font(.headline).lineLimit(1)
                }
                .widgetAccentable()
                Text(np.artist ?? np.album ?? "Seemless").font(.caption).lineLimit(1)
                progress(np)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemSmall:
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top) {
                    WidgetArtwork(name: np.artwork, size: 60)
                    Spacer(minLength: 0)
                    if np.looping { Image(systemName: "infinity").font(.caption.weight(.bold)) }
                }
                Spacer(minLength: 0)
                Text(np.title).font(.caption.weight(.semibold)).lineLimit(1)
                Text(np.artist ?? "").font(.caption2).opacity(0.75).lineLimit(1)
                controls(np, compact: true)
            }
            .colors(onColor(np))
        case .systemLarge:
            VStack(spacing: 12) {
                WidgetArtwork(name: np.artwork, size: 190, corner: 14)
                titles(np, centred: true)
                progress(np)
                controls(np, compact: false)
            }
            .frame(maxWidth: .infinity)
            .colors(onColor(np))
        default:
            HStack(spacing: 14) {
                WidgetArtwork(name: np.artwork, size: 112, corner: 12)
                VStack(alignment: .leading, spacing: 5) {
                    titles(np, centred: false)
                    Spacer(minLength: 0)
                    progress(np)
                    controls(np, compact: false).frame(maxWidth: .infinity)
                }
            }
            .colors(onColor(np))
        }
    }

    private func titles(_ np: WidgetNowPlaying, centred: Bool) -> some View {
        VStack(alignment: centred ? .center : .leading, spacing: 2) {
            Text(np.title).font(.headline).lineLimit(centred ? 1 : 2)
            Text(np.artist ?? "").font(.subheadline).opacity(0.75).lineLimit(1)
            if np.looping { Label(np.loopLabel ?? "Looping", systemImage: "infinity").font(.caption2).lineLimit(1) }
        }
    }

    @ViewBuilder private func circular(_ np: WidgetNowPlaying) -> some View {
        let symbol = Image(systemName: np.looping ? "infinity" : (np.isPlaying ? "music.note" : "pause.fill"))
        if np.isPlaying && !np.looping {
            ProgressView(timerInterval: np.startedAt...np.endsAt, countsDown: false) { EmptyView() } currentValueLabel: { symbol }.progressViewStyle(.circular)
        } else {
            Gauge(value: fraction(np)) { EmptyView() } currentValueLabel: { symbol }.gaugeStyle(.accessoryCircularCapacity)
        }
    }

    private func fraction(_ np: WidgetNowPlaying) -> Double { min(max(Double(np.positionMs) / Double(max(np.durationMs, 1)), 0), 1) }

    /// Progress drawn by the system from a start time (no refreshes needed); still while paused or looping.
    @ViewBuilder private func progress(_ np: WidgetNowPlaying) -> some View {
        if np.isPlaying && !np.looping {
            ProgressView(timerInterval: np.startedAt...np.endsAt, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
        } else {
            ProgressView(value: fraction(np))
        }
    }

    private func controls(_ np: WidgetNowPlaying, compact: Bool) -> some View {
        HStack(spacing: compact ? 16 : 26) {
            if !compact { Button(intent: PreviousTrackIntent()) { Image(systemName: "backward.fill") }.accessibilityLabel("Previous song") }
            Button(intent: PlayPauseIntent()) { Image(systemName: np.isPlaying ? "pause.fill" : "play.fill") }.accessibilityLabel(np.isPlaying ? "Pause" : "Play")
            Button(intent: NextTrackIntent()) { Image(systemName: "forward.fill") }.accessibilityLabel("Next song")
        }
        .buttonStyle(.plain)
        .font(compact ? .body : .title3)
    }
}

@available(iOS 17.0, *)
private extension View {
    @ViewBuilder func colors(_ onColor: Bool) -> some View {
        if onColor { self.foregroundStyle(.white).tint(.white) } else { self.tint(WidgetStyle.accent) }
    }
}
