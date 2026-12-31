import WidgetKit
import SwiftUI

// The widgets only read what the app last wrote. The views are in WidgetShared/WidgetViews.swift, so that the
// app's tests can draw every size in every state (a widget that draws nothing is an empty frame).

/// The app reloads widgets when something changes, and iOS decides when that actually happens. The few dates
/// given here are for changes that need no news from the app: the end of the song, midnight, or another try
/// when the data could not be read (right after a restart, before the iPhone was unlocked).
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: Date(), snapshot: .preview, status: .ready) }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let now = SnapshotEntry.current()
        // the widget gallery shows an example until there is something of the user's own
        completion(context.isPreview && (now.status != .ready || now.snapshot.nowPlaying == nil) ? placeholder(in: context) : now)
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let entry = SnapshotEntry.current()
        WidgetStore.markRead(in: WidgetStore.container)
        completion(Timeline(entries: [entry], policy: .after(entry.nextUpdate())))
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.nowPlaying, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.nowPlaying, entry: $0) }
            .configurationDisplayName("Now Playing")
            .description("The song playing in Seemless, with play, pause and skip.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct RecentlyPlayedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.recentlyPlayed, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.recentlyPlayed, entry: $0) }
            .configurationDisplayName("Recently Played")
            .description("Your latest songs.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct FavoritePlaylistsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.favoritePlaylists, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.favoritePlaylists, entry: $0) }
            .configurationDisplayName("Favourite Playlists")
            .description("Playlists you marked with a heart.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct FavoriteSongsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.favoriteSongs, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.favoriteSongs, entry: $0) }
            .configurationDisplayName("Favourite Songs")
            .description("Your favourite songs, ready to play.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct SmartMixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.smartMix, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.smartMix, entry: $0) }
            .configurationDisplayName("Smart Mix")
            .description("Today's mix, made on your iPhone from your listening.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LoopWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.loop, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.loop, entry: $0) }
            .configurationDisplayName("Loop")
            .description("Turn loop playback on or off for the playing song.")
            .supportedFamilies([.systemSmall])
    }
}

struct LoopStatisticsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.loopStats, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.loopStats, entry: $0) }
            .configurationDisplayName("Loop Statistics")
            .description("How much you looped this week.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct DiscoveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.discovery, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.discovery, entry: $0) }
            .configurationDisplayName("Discovery")
            .description("Songs you identified and artists new to you.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ListeningStatisticsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.listening, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.listening, entry: $0) }
            .configurationDisplayName("Listening Statistics")
            .description("Time listened today and this week.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct IdentifyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKinds.identify, provider: SnapshotProvider()) { SeemlessWidgetView(kind: WidgetKinds.identify, entry: $0) }
            .configurationDisplayName("Identify Song")
            .description("Opens Identify Song in Seemless. Listening starts only when you tap Listen.")
            .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

// MARK: Bundle

@main
struct SeemlessWidgetBundle: WidgetBundle {
    var body: some Widget {
        firstOnes
        others
    }

    // a list of widgets holds ten at most
    @WidgetBundleBuilder private var firstOnes: some Widget {
        NowPlayingWidget()
        ArtworkWidget()
        RecentlyPlayedWidget()
        FavoritePlaylistsWidget()
        FavoriteSongsWidget()
        SmartMixWidget()
    }

    @WidgetBundleBuilder private var others: some Widget {
        LoopWidget()
        LoopStatisticsWidget()
        DiscoveryWidget()
        ListeningStatisticsWidget()
        IdentifyWidget()
        NowPlayingLiveActivity()
        ReceivingLiveActivity()
        if #available(iOS 18.0, *) {
            PlayPauseControl()
            IdentifyControl()
            BatterySaverControl()
        }
    }
}
