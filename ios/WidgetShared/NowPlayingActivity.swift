import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Live Activity for the playing song (optional; off by default because iOS already shows playback
/// controls on the Lock Screen). Updated by the app on song, play/pause and loop changes only.
@available(iOS 16.1, *)
struct NowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String?
        var isPlaying: Bool
        /// Playback position expressed as the moment the song (virtually) started, so the system can
        /// draw a running timer without updates. nil while paused.
        var startedAt: Date?
        var positionMs: Int64
        var durationMs: Int64
        var looping: Bool
        var loopLabel: String?
    }
    var trackId: String
}
#endif
