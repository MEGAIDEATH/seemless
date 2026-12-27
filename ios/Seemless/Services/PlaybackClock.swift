import Foundation

/// The playback position as views show it. Kept apart from `PlayerController` on purpose: the position
/// changes ten times a second, and only a progress bar or synced lyrics need to be redrawn for it, not
/// every screen that knows which song is playing.
final class PlaybackClock: ObservableObject {
    @Published private(set) var positionMs: Int64 = 0

    func show(_ ms: Int64) { if ms != positionMs { positionMs = ms } }
}
