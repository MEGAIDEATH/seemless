import Foundation

/// Genre tiles for Search and Library: only genres that songs in the library are tagged with, each
/// pictured by the artwork of one of its own songs. The picture is chosen with a seed that changes
/// once per app session, so it stays put while the screen redraws and can differ next time; two
/// genres avoid showing the same album when another one is available.
public enum GenreTiles {
    public struct Tile: Identifiable, Equatable, Sendable {
        public let key: String
        /// The spelling used by most of its songs.
        public let name: String
        public let trackIds: [UUID]
        /// A song of this genre whose artwork pictures the tile (nil: none of its songs has artwork).
        public let artworkTrackId: UUID?
        public var id: String { key }
    }

    public static func tiles(_ tracks: [Track], seed: UInt64) -> [Tile] {
        var byKey: [String: [Track]] = [:]
        for t in tracks { if let k = TextKey.genre(t.genre) { byKey[k, default: []].append(t) } }
        let ordered = byKey.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
        var usedAlbums = Set<String>()
        var out: [Tile] = []
        for (key, list) in ordered {
            var spellings: [String: Int] = [:]
            for t in list { if let g = t.genre?.trimmingCharacters(in: .whitespaces), !g.isEmpty { spellings[g, default: 0] += 1 } }
            let name = spellings.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? key
            let pictured = list.filter(\.hasArtwork).sorted { order($0, key, seed) < order($1, key, seed) }
            let fresh = pictured.first { !usedAlbums.contains(albumKey($0)) } ?? pictured.first
            if let f = fresh { usedAlbums.insert(albumKey(f)) }
            let ids = list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }.map(\.id)
            out.append(Tile(key: key, name: name, trackIds: ids, artworkTrackId: fresh?.id))
        }
        return out
    }

    private static func albumKey(_ t: Track) -> String { TextKey.album(t.albumArtist ?? t.artist, t.album) ?? t.id.uuidString }
    private static func order(_ t: Track, _ key: String, _ seed: UInt64) -> Double {
        // songs that are played or loved are a little more likely to picture their genre
        let bias = (t.favorite ? 0.15 : 0) + min(Double(t.playCount), 20) * 0.01
        return TopPicks.unit("\(seed)|\(key)|\(t.id.uuidString)") - bias
    }
}
