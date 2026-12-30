import Foundation
import AppIntents

/// What a widget, control, Shortcut or Siri asked the app to do. The app installs `handler`; the
/// audio intents run in the app's process (AudioPlaybackIntent), so the extension never plays audio.
enum SeemlessCommand: Equatable {
    case playPause, next, previous, toggleLoop, playFavorites, playMix(String), openIdentify, batterySaver(Bool)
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

/// Battery Saver as Control Center sees it: two small files in the folder the app and its extension share.
enum BatterySaverShare {
    static let controlKind = "SeemlessBatterySaverControl"
    private static func file(_ name: String, _ folder: URL?) -> URL? { (folder ?? AppGroup.resolve()?.url)?.appendingPathComponent(name) }
    static func isOn(in folder: URL? = nil) -> Bool { file("battery-saver", folder).flatMap { try? Data(contentsOf: $0) } == Data("1".utf8) }
    static func set(_ on: Bool, in folder: URL? = nil) { if let f = file("battery-saver", folder) { try? Data((on ? "1" : "0").utf8).write(to: f, options: .atomic) } }
    /// The control was used while Seemless could not answer: done at its next start.
    static func ask(_ on: Bool, in folder: URL? = nil) { if let f = file("battery-saver-asked", folder) { try? Data((on ? "1" : "0").utf8).write(to: f, options: .atomic) } }
    static func takeAsked(in folder: URL? = nil) -> Bool? {
        guard let f = file("battery-saver-asked", folder), let d = try? Data(contentsOf: f) else { return nil }
        try? FileManager.default.removeItem(at: f)
        return d == Data("1".utf8)
    }
}

/// The switch in Control Center, on the Lock Screen and in Shortcuts. It runs in the app, as the audio intents do, so
/// Seemless changes at once without being opened.
@available(iOS 18.0, *)
struct SetBatterySaverIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Turn Battery Saver On or Off"
    static var description = IntentDescription("Pauses everything in Seemless that costs battery beyond playing music.")
    @Parameter(title: "Battery Saver") var value: Bool
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        BatterySaverShare.set(value)
        if !SeemlessIntentBridge.send(.batterySaver(value)) { BatterySaverShare.ask(value) }
        return .result()
    }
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
