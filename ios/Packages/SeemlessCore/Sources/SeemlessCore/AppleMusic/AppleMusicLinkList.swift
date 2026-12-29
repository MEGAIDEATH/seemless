import Foundation

extension CatalogueItem {
    /// The address of the song, release or artist on Apple Music.
    public var appleMusicLink: String? {
        switch kind {
        case .track: return AppleMusicLinkList.tidy(trackURL) ?? trackId.map { AppleMusicLinkList.address("song", $0, country) } ?? AppleMusicLinkList.tidy(albumURL)
        case .album: return AppleMusicLinkList.tidy(albumURL) ?? albumId.map { AppleMusicLinkList.address("album", $0, country) }
        case .artist: return AppleMusicLinkList.tidy(artistURL) ?? artistId.map { AppleMusicLinkList.address("artist", $0, country) }
        }
    }
}

/// Apple Music addresses to copy or to hand to a computer as a table. Only addresses: no music.
public enum AppleMusicLinkList {
    /// How much of a release is in the library.
    public enum Presence: Equatable, Sendable {
        case none, part(Int), whole
        /// `have` songs of a release with `total` songs. A release of unknown size counts as complete.
        public init(have: Int, total: Int?) { self = have == 0 ? .none : have < total ?? 0 ? .part(have) : .whole }
        var text: String { switch self { case .none: return "No"; case .part(let n): return "\(n) songs"; case .whole: return "Yes" } }
    }

    /// Without what the catalogue adds to its addresses ("uo=4"): only the song's number means something.
    public static func tidy(_ s: String?) -> String? {
        guard let s, var c = URLComponents(string: s), c.scheme == "https", c.host != nil else { return nil }
        let song = c.queryItems?.filter { $0.name == "i" } ?? []
        c.queryItems = song.isEmpty ? nil : song
        c.fragment = nil
        return c.string
    }

    public static func address(_ kind: String, _ id: Int, _ country: String?) -> String {
        "https://music.apple.com/\(country.flatMap { $0.count == 2 ? $0.lowercased() : nil } ?? "us")/\(kind)/\(id)"
    }

    /// One address a line, each once.
    public static func text(_ items: [CatalogueItem]) -> String {
        var seen = Set<String>()
        return items.compactMap(\.appleMusicLink).filter { seen.insert($0).inserted }.joined(separator: "\n")
    }

    /// The songs of an artist that are not in the library, each once: the same song on a single, an album and its deluxe
    /// edition is one song (the album's is kept). Songs of others on a shared album are left out.
    public static func missing(_ songs: [CatalogueItem], by artist: String, owned: (CatalogueItem) -> Bool) -> [CatalogueItem] {
        let key = PrimaryArtist.key(artist)
        var place: [String: Int] = [:], out: [CatalogueItem] = []
        for s in songs where s.kind == .track && !owned(s) {
            guard PrimaryArtist.sameLead(s.artist ?? "", artist) || TextKey.fold(s.artist ?? "").contains(key) else { continue }
            let k = TextKey.track(PrimaryArtist.withoutFeaturing(s.artist ?? artist), s.name)
            if let i = place[k] {
                if (out[i].trackCount ?? 1) <= 1, (s.trackCount ?? 1) > 1 { out[i] = s }
            } else { place[k] = out.count; out.append(s) }
        }
        return out
    }

    /// A table for a spreadsheet or another program. Entries without an address are left out.
    public static func csv(_ items: [CatalogueItem], presence: (CatalogueItem) -> Presence) -> Data {
        func cell(_ s: String) -> String { s.contains { ",\"\n\r".contains($0) } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        var rows = [["Type", "Title", "Artist", "Album", "Track Number", "Release Date", "In Library", "Apple Music URL"]]
        var seen = Set<String>()
        for i in items {
            guard let u = i.appleMusicLink, seen.insert(u).inserted else { continue }
            let type = i.kind == .track ? "Song" : i.kind == .artist ? "Artist" : i.releaseFormat
            rows.append([type, i.name, i.artist ?? "", i.kind == .track ? i.album ?? "" : "", i.kind == .track ? i.trackNumber.map(String.init) ?? "" : "",
                         i.releaseDate.map { String($0.prefix(10)) } ?? "", presence(i).text, u])
        }
        // the mark at the start makes spreadsheets read accents
        return Data(("\u{FEFF}" + rows.map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
