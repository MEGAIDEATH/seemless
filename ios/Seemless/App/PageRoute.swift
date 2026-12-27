import SwiftUI
import SeemlessCore

/// A page that can be opened from anywhere (Now Playing, menus) on the tab the user is on.
enum PageRoute: Hashable { case artist(ArtistID), album(AlbumID) }

extension View {
    /// Lets a tab's navigation stack show every `PageRoute`.
    func pageDestinations() -> some View {
        navigationDestination(for: PageRoute.self) { page in
            switch page {
            case .artist(let id): ArtistDetailView(artistId: id)
            case .album(let id): AlbumDetailView(albumId: id)
            }
        }
    }
}
