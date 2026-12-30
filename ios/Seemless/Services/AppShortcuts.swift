import AppIntents

/// Siri and Shortcuts phrases. Identify Song only opens the screen; listening needs a tap in the app.
@available(iOS 17.0, *)
struct SeemlessShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayIntent(), phrases: ["Play \(.applicationName)", "Resume \(.applicationName)"],
                    shortTitle: "Play", systemImageName: "play.fill")
        AppShortcut(intent: PauseIntent(), phrases: ["Pause \(.applicationName)"],
                    shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(intent: BatterySaverOnIntent(), phrases: ["Turn on Battery Saver in \(.applicationName)"],
                    shortTitle: "Battery Saver On", systemImageName: "leaf.fill")
        AppShortcut(intent: BatterySaverOffIntent(), phrases: ["Turn off Battery Saver in \(.applicationName)"],
                    shortTitle: "Battery Saver Off", systemImageName: "leaf")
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
