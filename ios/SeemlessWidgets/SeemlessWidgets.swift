import WidgetKit
import SwiftUI
import UIKit
import AppIntents

// MARK: Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    /// false when the App Group is missing (the widgets then ask the user to open Seemless).
    let available: Bool
}

/// Every widget reads the snapshot the app last wrote. Timelines never ask to be refreshed on a
/// schedule: the app reloads them when something changes, and iOS decides when that actually happens.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: Date(), snapshot: .preview, available: true) }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }
    private func current() -> SnapshotEntry {
        let dir = WidgetStore.container
        return SnapshotEntry(date: Date(), snapshot: WidgetStore.load(from: dir) ?? .empty, available: dir != nil)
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

struct WidgetArtwork: View {
    let name: String?
    var size: CGFloat
    var corner: CGFloat = 8
    var body: some View {
        Group {
            if let name, let url = WidgetStore.artworkURL(name), let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack { Color.gray.opacity(0.25); Image(systemName: "music.note").foregroundStyle(.secondary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

struct Unavailable: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note.house").font(.title2)
            Text("Open Seemless to set up widgets").font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .widgetURL(URL(string: "seemless://"))
    }
}

struct Empty: View {
    let text: String
    let symbol: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title2)
            Text(text).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
    }
}

extension View {
    func widgetBackground() -> some View { containerBackground(for: .widget) { Color(.systemBackground) } }
}

struct ItemRow: View {
    let item: WidgetItem
    var body: some View {
        Link(destination: URL(string: item.url) ?? URL(string: "seemless://")!) {
            HStack(spacing: 8) {
                WidgetArtwork(name: item.artwork, size: 30, corner: 5)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                    if let s = item.subtitle ?? item.detail { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct ListWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    let title: String
    let symbol: String
    let items: [WidgetItem]
    let emptyText: String
    var body: some View {
        Group {
            if !entry.available { Unavailable() }
            else if items.isEmpty { Empty(text: emptyText, symbol: symbol) }
            else {
                VStack(alignment: .leading, spacing: 6) {
                    Label(title, systemImage: symbol).font(.caption.weight(.bold)).foregroundStyle(.tint)
                    ForEach(items.prefix(family == .systemLarge ? 8 : (family == .systemMedium ? 3 : 2))) { ItemRow(item: $0) }
                    Spacer(minLength: 0)
                }
            }
        }
        .widgetBackground()
    }
}

// MARK: Now Playing

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        Group {
            if !entry.available { Unavailable() }
            else if let np = entry.snapshot.nowPlaying {
                switch family {
                case .accessoryInline:
                    Text("\(np.isPlaying ? "▶︎" : "❙❙") \(np.title)")
                case .accessoryCircular:
                    ZStack {
                        progress(np).progressViewStyle(.circular)
                        Image(systemName: np.looping ? "infinity" : "music.note")
                    }
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 2) {
                        Text(np.title).font(.headline).lineLimit(1)
                        Text(np.artist ?? "").font(.caption).lineLimit(1)
                        progress(np)
                    }
                case .systemSmall:
                    VStack(alignment: .leading, spacing: 6) {
                        WidgetArtwork(name: np.artwork, size: 56)
                        Text(np.title).font(.caption.weight(.semibold)).lineLimit(2)
                        Text(np.artist ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        if #available(iOS 17.0, *) { controls(np, compact: true) }
                    }
                default:
                    HStack(spacing: 12) {
                        WidgetArtwork(name: np.artwork, size: family == .systemLarge ? 140 : 100, corner: 12)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(np.title).font(.headline).lineLimit(2)
                            Text(np.artist ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            if np.looping { Label(np.loopLabel ?? "Looping", systemImage: "infinity").font(.caption2).foregroundStyle(.tint) }
                            progress(np)
                            controls(np, compact: false)
                        }
                    }
                }
            } else {
                Empty(text: "Nothing playing. Tap to open Seemless.", symbol: "play.circle")
            }
        }
        .widgetURL(URL(string: "seemless://nowplaying"))
        .widgetBackground()
    }

    /// Progress drawn by the system from a start time (no refreshes needed); still while paused.
    @ViewBuilder private func progress(_ np: WidgetNowPlaying) -> some View {
        let dur = Double(max(np.durationMs, 1)) / 1000
        if np.isPlaying && !np.looping {
            let start = np.capturedAt.addingTimeInterval(-Double(np.positionMs) / 1000)
            ProgressView(timerInterval: start...start.addingTimeInterval(dur), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
        } else {
            ProgressView(value: min(Double(np.positionMs) / 1000, dur), total: dur)
        }
    }

    @ViewBuilder private func controls(_ np: WidgetNowPlaying, compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 18) {
            if !compact { Button(intent: PreviousTrackIntent()) { Image(systemName: "backward.fill") }.buttonStyle(.plain) }
            Button(intent: PlayPauseIntent()) { Image(systemName: np.isPlaying ? "pause.fill" : "play.fill") }.buttonStyle(.plain)
            Button(intent: NextTrackIntent()) { Image(systemName: "forward.fill") }.buttonStyle(.plain)
        }
        .font(compact ? .body : .title3)
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.nowPlaying, provider: SnapshotProvider()) { NowPlayingWidgetView(entry: $0) }
            .configurationDisplayName("Now Playing")
            .description("The song playing in Seemless, with play, pause and skip.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

// MARK: Lists

struct RecentlyPlayedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.recentlyPlayed, provider: SnapshotProvider()) { e in
            ListWidgetView(entry: e, title: "Recently Played", symbol: "clock", items: e.snapshot.recentlyPlayed, emptyText: "Songs you play appear here.")
        }
        .configurationDisplayName("Recently Played").description("Your latest songs.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct FavoritePlaylistsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.favoritePlaylists, provider: SnapshotProvider()) { e in
            ListWidgetView(entry: e, title: "Favourite Playlists", symbol: "heart.text.square", items: e.snapshot.favoritePlaylists, emptyText: "Heart a playlist to see it here.")
        }
        .configurationDisplayName("Favourite Playlists").description("Playlists you marked with a heart.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct FavoriteSongsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.favoriteSongs, provider: SnapshotProvider()) { e in
            VStack(alignment: .leading, spacing: 6) {
                ListWidgetView(entry: e, title: "Favourite Songs", symbol: "heart.fill", items: e.snapshot.favoriteSongs, emptyText: "Heart a song to see it here.")
                if e.available && !e.snapshot.favoriteSongs.isEmpty {
                    Button(intent: PlayFavoritesIntent()) { Label("Play", systemImage: "play.fill").font(.caption.weight(.semibold)) }
                }
            }
        }
        .configurationDisplayName("Favourite Songs").description("Your favourite songs, ready to play.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

// MARK: Smart Mix

struct SmartMixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.smartMix, provider: SnapshotProvider()) { e in
            Group {
                if !e.available { Unavailable() }
                else if let m = e.snapshot.smartMix {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("For You", systemImage: "sparkles").font(.caption.weight(.bold)).foregroundStyle(.tint)
                        Text(m.title).font(.headline).lineLimit(3)
                        if let s = m.subtitle { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                        Spacer(minLength: 0)
                        Button(intent: PlayMixIntent(mixId: m.id)) { Label("Play", systemImage: "play.fill").font(.caption.weight(.semibold)) }
                    }
                    .widgetURL(URL(string: m.url))
                } else { Empty(text: "Play some music: mixes are made from what you listen to.", symbol: "sparkles") }
            }
            .widgetBackground()
        }
        .configurationDisplayName("Smart Mix").description("Today's mix, made on your iPhone from your listening.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: Loops

struct LoopWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.loop, provider: SnapshotProvider()) { e in
            Group {
                if !e.available { Unavailable() }
                else if !e.snapshot.loopFeaturesEnabled { Empty(text: "Loop features are off in Settings.", symbol: "infinity") }
                else if let np = e.snapshot.nowPlaying {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(np.looping ? "Looping" : "Loop off", systemImage: "infinity").font(.caption.weight(.bold)).foregroundStyle(np.looping ? Color.accentColor : Color.secondary)
                        Text(np.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if let l = np.loopLabel { Text(l).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer(minLength: 0)
                        Button(intent: ToggleLoopIntent()) { Label(np.looping ? "Turn Off" : "Turn On", systemImage: "infinity").font(.caption.weight(.semibold)) }
                    }
                    .widgetURL(URL(string: "seemless://loops"))
                } else { Empty(text: "Play a song to loop it.", symbol: "infinity") }
            }
            .widgetBackground()
        }
        .configurationDisplayName("Loop").description("Turn loop playback on or off for the playing song.")
        .supportedFamilies([.systemSmall])
    }
}

struct LoopStatisticsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.loopStats, provider: SnapshotProvider()) { e in
            Group {
                if !e.available { Unavailable() }
                else {
                    let s = e.snapshot.loopStats
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Loops", systemImage: "infinity").font(.caption.weight(.bold)).foregroundStyle(.tint)
                        Text("\(s.minutesLoopedThisWeek) min").font(.title2.weight(.bold))
                        Text("looped this week · \(s.passesThisWeek) passes").font(.caption2).foregroundStyle(.secondary)
                        Text("\(s.savedLoops) saved loops in \(s.songsWithLoops) songs").font(.caption2).foregroundStyle(.secondary)
                        if let t = s.topLoop { Text("Top: \(t.title)").font(.caption2).lineLimit(1) }
                        Spacer(minLength: 0)
                    }
                    .widgetURL(URL(string: "seemless://loops"))
                }
            }
            .widgetBackground()
        }
        .configurationDisplayName("Loop Statistics").description("How much you looped this week.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: Discovery and listening

struct DiscoveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.discovery, provider: SnapshotProvider()) { e in
            Group {
                if !e.available { Unavailable() }
                else {
                    let d = e.snapshot.discovery
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Discovery", systemImage: "binoculars").font(.caption.weight(.bold)).foregroundStyle(.tint)
                        if let r = d.lastRecognized {
                            Text("Last identified").font(.caption2).foregroundStyle(.secondary)
                            Text(r.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(r.subtitle ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if !d.newArtists.isEmpty {
                            Text("New to you: " + d.newArtists.prefix(3).joined(separator: ", ")).font(.caption2).lineLimit(2)
                        }
                        if d.lastRecognized == nil && d.newArtists.isEmpty { Text("Identify a song or play something new.").font(.caption2).foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                    }
                    .widgetURL(URL(string: "seemless://foryou"))
                }
            }
            .widgetBackground()
        }
        .configurationDisplayName("Discovery").description("Songs you identified and artists new to you.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ListeningStatisticsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.listening, provider: SnapshotProvider()) { e in
            Group {
                if !e.available { Unavailable() }
                else {
                    let l = e.snapshot.listening
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Listening", systemImage: "chart.bar").font(.caption.weight(.bold)).foregroundStyle(.tint)
                        Text("\(l.minutesToday) min today").font(.headline)
                        Text("\(l.minutesThisWeek) min this week").font(.caption2).foregroundStyle(.secondary)
                        if let a = l.topArtistThisWeek { Text("Top artist: \(a)").font(.caption2).lineLimit(1) }
                        HStack(alignment: .bottom, spacing: 3) {
                            let peak = max(l.lastSevenDays.max() ?? 1, 1)
                            ForEach(Array(l.lastSevenDays.enumerated()), id: \.offset) { _, v in
                                RoundedRectangle(cornerRadius: 2).fill(.tint).frame(height: max(2, 30 * CGFloat(v) / CGFloat(peak)))
                            }
                        }
                        .frame(height: 30)
                        .accessibilityLabel("Minutes listened in the last seven days")
                    }
                    .widgetURL(URL(string: "seemless://recap"))
                }
            }
            .widgetBackground()
        }
        .configurationDisplayName("Listening Statistics").description("Time listened today and this week.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// Opens Identify Song. Tapping it never starts the microphone: listening begins only when you tap
/// Listen in the app.
struct IdentifyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.identify, provider: SnapshotProvider()) { _ in
            VStack(spacing: 6) {
                Image(systemName: "shazam.logo.fill").font(.largeTitle).foregroundStyle(.tint)
                Text("Identify Song").font(.caption.weight(.semibold))
            }
            .widgetURL(URL(string: "seemless://identify"))
            .widgetBackground()
        }
        .configurationDisplayName("Identify Song").description("Opens Identify Song in Seemless. Listening starts only when you tap Listen.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

// MARK: Bundle

@main
struct SeemlessWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        RecentlyPlayedWidget()
        FavoritePlaylistsWidget()
        FavoriteSongsWidget()
        SmartMixWidget()
        LoopWidget()
        LoopStatisticsWidget()
        DiscoveryWidget()
        ListeningStatisticsWidget()
        IdentifyWidget()
        NowPlayingLiveActivity()
        if #available(iOS 18.0, *) {
            PlayPauseControl()
            IdentifyControl()
        }
    }
}
