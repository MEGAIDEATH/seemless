import Foundation

/// All songs of a library as a JSON file people and programs can read: no pictures, no music, no lyrics.
/// It lies in the sync folder. With what it says about a song another iPhone finds the picture on the internet.
public struct SyncSongList: Codable, Equatable, Sendable {
    public struct Song: Codable, Equatable, Sendable {
        public var title: String
        public var artist, album, albumArtist, genre: String?
        public var year, trackNumber, discNumber: Int?
        public var seconds: Int
        public var plays: Int?
        public var favorite: Bool?
        public var appleMusicURL: String?
        /// Only listed: the music is on another iPhone.
        public var withoutMusic: Bool?
    }
    public var device: String
    public var count: Int
    public var songs: [Song]

    public init(device: String, tracks: [Track]) {
        self.device = device
        func none(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
        songs = tracks.map { t in
            Song(title: t.title, artist: none(t.artist), album: none(t.album), albumArtist: none(t.albumArtist), genre: none(t.genre), year: t.year,
                 trackNumber: t.trackNumber, discNumber: t.discNumber, seconds: Int(t.durationMs / 1000), plays: t.playCount > 0 ? t.playCount : nil,
                 favorite: t.favorite ? true : nil, appleMusicURL: AppleMusicLinkList.tidy(t.catalogue?.trackURL), withoutMusic: t.isPlaceholder ? true : nil)
        }
        .sorted { a, b in
            for (x, y) in [(a.albumArtist ?? a.artist ?? "", b.albumArtist ?? b.artist ?? ""), (a.album ?? "", b.album ?? "")] where x != y { return x < y }
            let m = (a.discNumber ?? 0, a.trackNumber ?? 0), n = (b.discNumber ?? 0, b.trackNumber ?? 0)
            return m != n ? m < n : a.title < b.title
        }
        count = songs.count
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }
    public static func fileName(_ device: String) -> String {
        let n = device.map { "/\\:?*\"<>|\n".contains($0) ? "-" : String($0) }.joined().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "Songs on \(n.isEmpty ? "iPhone" : n).json"
    }
}

/// Which songs have no picture, put together so that an album is looked up once.
public struct MissingArtwork: Equatable, Sendable {
    public let key: String
    public var trackIds: [UUID]
    public let title: String
    public let artist: String
    public let album: String?
    public let durationMs: Int64
    /// Apple's number of one of the songs: the surest way to the right picture.
    public var catalogueId: Int?
    /// A song of the same album whose picture is here already.
    public var sibling: UUID?

    /// Songs whose picture the user took away are left alone.
    public static func list(_ tracks: [Track], has: (Track) -> Bool = { $0.hasArtwork }) -> [MissingArtwork] {
        func key(_ t: Track) -> String? {
            guard let a = t.artist ?? t.albumArtist, !a.isEmpty else { return nil }
            if let l = t.album, !l.isEmpty { return "a|" + TextKey.fold(t.albumArtist ?? PrimaryArtist.withoutFeaturing(a)) + "|" + TextKey.fold(l) }
            return "s|" + TextKey.track(a, t.title)
        }
        var out: [String: MissingArtwork] = [:], order: [String] = [], have: [String: UUID] = [:]
        for t in tracks {
            guard let k = key(t) else { continue }
            if has(t) { if t.album?.isEmpty == false, have[k] == nil { have[k] = t.id }; continue }
            guard !t.artworkEdited else { continue }
            if out[k] == nil {
                out[k] = .init(key: k, trackIds: [], title: t.title, artist: t.albumArtist.flatMap { $0.isEmpty ? nil : $0 } ?? t.artist ?? "", album: t.album.flatMap { $0.isEmpty ? nil : $0 }, durationMs: t.durationMs)
                order.append(k)
            }
            out[k]!.trackIds.append(t.id)
            if out[k]!.catalogueId == nil { out[k]!.catalogueId = t.catalogue?.trackId }
        }
        return order.map { var m = out[$0]!; m.sibling = have[$0]; return m }
    }
}
