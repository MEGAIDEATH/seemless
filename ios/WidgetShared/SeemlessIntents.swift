import Foundation
import AppIntents

/// What a widget, control, Shortcut or Siri asked the app to do. The app installs `handler`; the
/// audio intents run in the app's process (AudioPlaybackIntent), so the extension never plays audio.
enum SeemlessCommand: Equatable {
    case playPause, next, previous, toggleLoop, playFavorites, playMix(String), openIdentify
}

enum SeemlessIntentBridge {
    /// Set once by the app at launch (main thread); read on the main thread by the intents.
    static var handler: ((SeemlessCommand) -> Bool)?
    static func send(_ c: SeemlessCommand) -> Bool { handler?(c) ?? false }
}

@available(iOS 17.0, *)
struct PlayPauseIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Plays or pauses Seemless.")
    init() {}
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.playPause); return .result() }
}

@available(iOS 17.0, *)
struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Song"
    init() {}
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.next); return .result() }
}

@available(iOS 17.0, *)
struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Song"
    init() {}
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.previous); return .result() }
}

@available(iOS 17.0, *)
struct ToggleLoopIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Turn Loop Playback On or Off"
    init() {}
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.toggleLoop); return .result() }
}

@available(iOS 17.0, *)
struct PlayFavoritesIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Favourite Songs"
    init() {}
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.playFavorites); return .result() }
}

@available(iOS 17.0, *)
struct PlayMixIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play a For You Mix"
    @Parameter(title: "Mix") var mixId: String
    init() { mixId = "daily" }
    init(mixId: String) { self.mixId = mixId }
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.playMix(mixId)); return .result() }
}

/// Opens Seemless on Identify Song. It never starts listening by itself: the microphone is used only
/// after the user taps Listen in the app.
@available(iOS 17.0, *)
struct OpenIdentifyIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Identify Song"
    static var description = IntentDescription("Opens Seemless's Identify Song screen. Listening starts only when you tap Listen.")
    static var openAppWhenRun: Bool = true
    init() {}
    @MainActor func perform() async throws -> some IntentResult { _ = SeemlessIntentBridge.send(.openIdentify); return .result() }
}
