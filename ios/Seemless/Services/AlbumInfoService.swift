import Foundation
import SeemlessCore

extension ArtistInfoService {
    /// An album's description from Wikipedia, found through the artist's MusicBrainz entry (only when
    /// the artist's information is already downloaded, is not a loose match, and Online Information is
    /// on). Answers are cached by the HTTP cache (30 days) and in memory for the session.
    @MainActor func albumInfo(artistKey: String, album: String) async -> AlbumInfo? {
        guard libraryAllowsOnline, let p = profile(artistKey), !p.uncertain, let mbid = p.musicBrainzId else { return nil }
        let key = mbid + "\u{1}" + album
        if let hit = AlbumInfoMemory.shared.get(key) { return hit.value }
        let s = OnlineSources.shared
        let info = try? await AlbumInfoFetcher(musicBrainz: s.musicBrainz, wikipedia: s.wikipedia).fetch(artistMusicBrainzId: mbid, album: album)
        AlbumInfoMemory.shared.set(key, info)
        return info
    }
}

/// Session memory of album answers, including "nothing found", so a page reopened is not asked again.
final class AlbumInfoMemory: @unchecked Sendable {
    static let shared = AlbumInfoMemory()
    struct Hit { let value: AlbumInfo? }
    private var store: [String: Hit] = [:]
    private let lock = NSLock()
    func get(_ k: String) -> Hit? { lock.lock(); defer { lock.unlock() }; return store[k] }
    func set(_ k: String, _ v: AlbumInfo?) { lock.lock(); store[k] = Hit(value: v); if store.count > 300 { store.removeAll() }; lock.unlock() }
}
