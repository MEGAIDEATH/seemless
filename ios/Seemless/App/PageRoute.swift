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
enum PageRoute: Hashable {
    case artist(ArtistID), album(AlbumID)
    /// An artist or a release from the catalogue, whether or not anything of it is in the library.
    case onlineArtist(OnlineArtist), release(CatalogueItem)
}

struct PageView: View {
    let route: PageRoute
    var body: some View {
        switch route {
        case .artist(let id): ArtistDetailView(artistId: id)
        case .album(let id): AlbumDetailView(albumId: id)
        case .onlineArtist(let a): ArtistDetailView(artistId: ArtistID(a.key), online: a)
        case .release(let i): ReleaseView(release: i)
        }
    }
}

extension View {
    /// Lets a tab's navigation stack show every `PageRoute`.
    func pageDestinations() -> some View { navigationDestination(for: PageRoute.self) { PageView(route: $0) } }
}
