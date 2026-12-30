import SwiftUI
import SeemlessCore

/// An artist who may not be in the library: what is known to find them online.
struct OnlineArtist: Hashable {
    var name: String
    var catalogueId: Int?
    var musicBrainzId: String?
    var key: String { PrimaryArtist.key(name) }
}

/// A page that can be opened from anywhere (Now Playing, menus, New) on the tab the user is on.
///
/// An artist has two pages, and which one opens depends on where the user comes from, never on what happens
/// to be in the library:
/// - `artist`: the **Artist Page**, the user's own songs of that artist. Opened from the library.
/// - `artistsProfile`: the **Artists Profile**, the artist in Apple Music's catalogue. Opened from New,
///   Following, catalogue search and recommendations.
/// Each has a link to the other where the other exists.
enum PageRoute: Hashable {
    case artist(ArtistID), album(AlbumID), playlist(UUID)
    case artistsProfile(OnlineArtist), release(CatalogueItem)

    /// From a catalogue context.
    static func catalogue(_ a: OnlineArtist) -> PageRoute { .artistsProfile(a) }
    /// From the user's own history (Replay): their songs when they still have some, else the catalogue.
    static func listened(_ name: String, in index: LibraryIndex) -> PageRoute {
        let a = OnlineArtist(name: name)
        return index.localArtist(a).map(PageRoute.artist) ?? .artistsProfile(a)
    }
}

extension LibraryIndex {
    /// The library's artist who is this artist of the catalogue, for the link to the Artist Page.
    func localArtist(_ a: OnlineArtist) -> ArtistID? {
        let id = ArtistID(a.key)
        return artists[id]?.trackIds.isEmpty == false ? id : nil
    }
}

struct PageView: View {
    let route: PageRoute
    var body: some View {
        switch route {
        case .artist(let id): ArtistPage(artistId: id)
        case .album(let id): AlbumDetailView(albumId: id)
        case .playlist(let id): PlaylistDetailView(playlistId: id)
        case .artistsProfile(let a): ArtistsProfileView(artist: a)
        case .release(let i): ReleaseView(release: i)
        }
    }
}

extension View {
    /// Lets a tab's navigation stack show every `PageRoute`.
    func pageDestinations() -> some View { navigationDestination(for: PageRoute.self) { PageView(route: $0) } }
}
