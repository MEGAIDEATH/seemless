import Foundation

/// An album the user made a favourite. It says nothing about its songs, and a favourite song says nothing about its album.
public struct FavoriteAlbum: Codable, Equatable, Sendable, Identifiable {
    /// The album's identifier in the library (`AlbumID.raw`).
    public var key: String
    /// As it was called when it was chosen, for lists without the library.
    public var title: String
    public var artist: String
    public var favoritedAt: Date
    public var id: String { key }
    public init(key: String, title: String, artist: String, favoritedAt: Date = Date()) {
        self.key = key; self.title = title; self.artist = artist
        self.favoritedAt = Date(timeIntervalSince1970: favoritedAt.timeIntervalSince1970.rounded(.down))
    }
}

/// An artist the user made a favourite: like an album, it says nothing about the songs.
public struct FavoriteArtist: Codable, Equatable, Sendable, Identifiable {
    /// The artist's identifier in the library (`ArtistID.raw`).
    public var key: String
    public var name: String
    public var favoritedAt: Date
    public var id: String { key }
    public init(key: String, name: String, favoritedAt: Date = Date()) {
        self.key = key; self.name = name
        self.favoritedAt = Date(timeIntervalSince1970: favoritedAt.timeIntervalSince1970.rounded(.down))
    }
}

public enum FavoriteArtists {
    /// The same for artists as `FavoriteAlbums.following`.
    public static func following(_ list: [FavoriteArtist], from old: LibraryIndex, to new: LibraryIndex) -> [FavoriteArtist] {
        var out: [FavoriteArtist] = [], seen = Set<String>()
        for var f in list {
            if new.artists[ArtistID(f.key)] == nil, let was = old.artists[ArtistID(f.key)] {
                var votes: [ArtistID: Int] = [:]
                for t in was.trackIds { if let a = new.artistOfTrack[t] { votes[a, default: 0] += 1 } }
                if let to = votes.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key.raw > $1.key.raw })?.key, to.raw != "unknown-artist", let a = new.artists[to] {
                    f.key = to.raw; f.name = a.name
                }
            }
            if seen.insert(f.key).inserted { out.append(f) }
        }
        return out
    }
}

public enum FavoriteAlbums {
    /// An album's identifier comes from its name and artist. When its songs were renamed, the favourite goes with them:
    /// to the album most of its songs are on now. An album that is simply gone keeps its place, in case it comes back.
    public static func following(_ list: [FavoriteAlbum], from old: LibraryIndex, to new: LibraryIndex) -> [FavoriteAlbum] {
        var out: [FavoriteAlbum] = [], seen = Set<String>()
        for var f in list {
            if new.albums[AlbumID(f.key)] == nil, let was = old.albums[AlbumID(f.key)] {
                var votes: [AlbumID: Int] = [:]
                for t in was.trackIds { if let a = new.albumOfTrack[t] { votes[a, default: 0] += 1 } }
                if let to = votes.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key.raw > $1.key.raw })?.key, let a = new.albums[to] {
                    f.key = to.raw; f.title = a.title; f.artist = a.artist
                }
            }
            if seen.insert(f.key).inserted { out.append(f) }
        }
        return out
    }
}
