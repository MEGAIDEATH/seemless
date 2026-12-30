import Foundation

/// Adding to a playlist: a song, a whole album or everything by an artist, each local song once.
public enum PlaylistAdding {
    /// The songs of `ids` that the playlist does not have yet, in the order given, each once.
    /// (An album comes in disc and track order, an artist album by album, as the library lists them.)
    public static func newTracks(_ ids: [UUID], existing: [UUID]) -> [UUID] {
        var seen = Set(existing), out: [UUID] = []
        for id in ids where seen.insert(id).inserted { out.append(id) }
        return out
    }

    /// Whether every song of `ids` is in the playlist already (an empty group never counts as added).
    public static func allPresent(_ ids: [UUID], in existing: [UUID]) -> Bool {
        guard !ids.isEmpty else { return false }
        let have = Set(existing)
        return ids.allSatisfy(have.contains)
    }

    /// The playlist without the last occurrence of each of `ids` (to undo an add made a moment ago,
    /// without touching an earlier copy of the same song).
    public static func removingLast(_ ids: [UUID], from list: [UUID]) -> [UUID] {
        var list = list
        for id in ids.reversed() { if let i = list.lastIndex(of: id) { list.remove(at: i) } }
        return list
    }
}

/// How the playlists are shown (remembered).
public enum PlaylistLayout: String, Codable, CaseIterable, Sendable { case grid, list }

/// What Library › Favourites shows. A favourite album is not the same as its songs being favourites.
public enum FavoritesKind: String, Codable, CaseIterable, Sendable {
    case songs, albums
    public var label: String { self == .songs ? "Songs" : "Albums" }
}

/// Which playlists are listed: the ones the user made, or the smart ones that keep themselves up to date.
public enum PlaylistKind: String, Codable, CaseIterable, Sendable {
    case playlists, smart
    public var label: String { self == .playlists ? "Playlists" : "Smart Playlists" }
}
