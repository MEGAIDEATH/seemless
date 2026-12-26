import AppIntents

/// Siri and Shortcuts phrases. Identify Song only opens the screen; listening needs a tap in the app.
@available(iOS 17.0, *)
struct SeemlessShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayPauseIntent(), phrases: ["Play or pause \(.applicationName)", "Pause \(.applicationName)"],
                    shortTitle: "Play or Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: PlayFavoritesIntent(), phrases: ["Play my favourites in \(.applicationName)", "Play favorite songs in \(.applicationName)"],
                    shortTitle: "Play Favourites", systemImageName: "heart.fill")
        AppShortcut(intent: PlayMixIntent(), phrases: ["Play my daily mix in \(.applicationName)"],
                    shortTitle: "Play Daily Mix", systemImageName: "sparkles")
        AppShortcut(intent: ToggleLoopIntent(), phrases: ["Toggle loop in \(.applicationName)"],
                    shortTitle: "Loop On or Off", systemImageName: "infinity")
        AppShortcut(intent: OpenIdentifyIntent(), phrases: ["Identify a song with \(.applicationName)"],
                    shortTitle: "Identify Song", systemImageName: "shazam.logo")
    }
}
